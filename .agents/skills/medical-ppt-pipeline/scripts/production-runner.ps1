param(
    [Parameter(Mandatory = $true)][string]$RunDir,
    [string]$CommandPath,
    [string]$CommandSpecPath,
    [string[]]$CommandArgument = @(),
    [int]$HeartbeatSeconds = 15,
    [int]$SuspectAfterSeconds = 1200,
    [int]$MaxAttempts = 2
)

# Sole owner of status.json. It launches exactly one canonical production
# command and may retry that exact command a bounded number of times. It never
# launches ad-hoc account scripts, and it never declares success from a child
# exit code alone.
$ErrorActionPreference = 'Stop'
if ($HeartbeatSeconds -lt 2 -or $SuspectAfterSeconds -lt $HeartbeatSeconds -or $MaxAttempts -lt 1) { throw 'Invalid runner thresholds.' }
New-Item -ItemType Directory -Force -Path $RunDir | Out-Null
$run = (Resolve-Path -LiteralPath $RunDir).Path
$command = $null
$specArguments = @()
if ($CommandSpecPath) {
    $spec = Get-Content -LiteralPath $CommandSpecPath -Raw -Encoding UTF8 | ConvertFrom-Json
    $CommandPath = [string]$spec.command_path
    $specArguments = @($spec.command_argument | ForEach-Object { [string]$_ })
}
if (-not $CommandPath) { throw 'CommandPath or CommandSpecPath is required.' }
$command = (Resolve-Path -LiteralPath $CommandPath).Path
if ($CommandSpecPath) { $CommandArgument = $specArguments }
$statusPath = Join-Path $run 'status.json'
$eventsPath = Join-Path $run 'events.jsonl'
$lockPath = Join-Path $run '.production-runner.lock'
$progressScript = Join-Path $PSScriptRoot 'get-production-progress.ps1'
$summaryWriter = Join-Path $PSScriptRoot 'write-production-summary.ps1'
$exceptionClassifier = Join-Path $PSScriptRoot 'classify-six-account-exceptions.ps1'
$token = [guid]::NewGuid().ToString('N')

function Write-AtomicJson($Value, [string]$Path) {
    $temporary = "$Path.$token.tmp"
    $Value | ConvertTo-Json -Depth 20 | Set-Content -LiteralPath $temporary -Encoding utf8NoBOM
    Move-Item -LiteralPath $temporary -Destination $Path -Force
}
function Add-Event([string]$Kind, [string]$Detail = '') {
    [ordered]@{ at_utc=(Get-Date).ToUniversalTime().ToString('o'); kind=$Kind; detail=$Detail; runner_token=$token } | ConvertTo-Json -Compress | Add-Content -LiteralPath $eventsPath -Encoding utf8NoBOM
}
function Get-Progress { return (& $progressScript -RunDir $run | ConvertFrom-Json) }
function Get-BusinessActivityAt {
    # A project checkpoint is committed only after its full render/QA path.
    # During large decks, files under accounts/ are the earlier deterministic
    # signal that the child is advancing.  Never consider runner/watchdog
    # status or dashboard writes as business activity.
    $latest = $null
    $accountRoot = Join-Path $run 'accounts'
    if (Test-Path -LiteralPath $accountRoot -PathType Container) {
        $file = Get-ChildItem -LiteralPath $accountRoot -File -Recurse -ErrorAction SilentlyContinue |
            Sort-Object LastWriteTimeUtc -Descending | Select-Object -First 1
        if ($file) { $latest = $file.LastWriteTimeUtc }
    }
    foreach ($leaf in @('preflight-local.json','local-production-summary.json','six-account-run.json')) {
        $item = Get-Item -LiteralPath (Join-Path $run $leaf) -ErrorAction SilentlyContinue
        if ($item -and (-not $latest -or $item.LastWriteTimeUtc -gt $latest)) { $latest = $item.LastWriteTimeUtc }
    }
    return $latest
}
function Join-ProcessArguments([object[]]$Values) {
    return (($Values | ForEach-Object { '"' + ([string]$_).Replace('"','\"') + '"' }) -join ' ')
}
function Write-Status([string]$TaskState, [string]$Health, [string]$Stage, $Progress, [int]$Attempt, $ExitCode, [datetime]$LastProgressAt, $Child, [string]$Detail = '') {
    $now=(Get-Date).ToUniversalTime().ToString('o')
    $planPath=Join-Path $run 'batch-plan.json'
    $planHash=if(Test-Path -LiteralPath $planPath){(Get-FileHash -LiteralPath $planPath -Algorithm SHA256).Hash}else{''}
    $status=[ordered]@{
        schema='medical-ppt-production-status-v2'; run_id=(Split-Path $run -Leaf); input_hash=$planHash;
        task_state=$TaskState; health=$Health; stage=$Stage; retry_count=($Attempt-1); max_attempts=$MaxAttempts;
        done=[int]$Progress.technical_ready; total=[int]$Progress.total; progress=$Progress;
        current_page=$null; failed_pages=@(); skipped_pages=@();
        last_heartbeat_at=$now; last_progress_at=$LastProgressAt.ToUniversalTime().ToString('o');
        exit_code=$ExitCode; output_paths=@($run); runner_pid=$PID; runner_token=$token;
        child_pid=if($Child){$Child.Id}else{$null}; detail=$Detail
    }
    Write-AtomicJson $status $statusPath
}
function Test-VerifiedSuccess {
    $summary=Join-Path $run 'six-account-run.json'
    if(-not(Test-Path -LiteralPath $summary -PathType Leaf)){return $false}
    try { $s=Get-Content -LiteralPath $summary -Raw -Encoding UTF8|ConvertFrom-Json; return (@($s.accounts).Count -gt 0 -and @($s.accounts|Where-Object {[string]$_.status -ne 'INSTALLED'}).Count -eq 0) } catch { return $false }
}
function Get-NonRetryableFailureDetail([int]$Attempt) {
    # LINT_INPUT_BLOCKED_NO_RETRY: source exhaustion, invalid input contracts,
    # and registry conflicts are deterministic planning failures. Retrying the
    # same immutable discovery command only re-hashes the same library.
    $attemptError = Join-Path $run ("runner-attempt-{0}.stderr.log" -f $Attempt)
    if (Test-Path -LiteralPath $attemptError -PathType Leaf) {
        $stderr = Get-Content -LiteralPath $attemptError -Raw -ErrorAction SilentlyContinue
        if ($stderr -match 'INPUT_BLOCKED:|MATERIAL_POOL_EXHAUSTED:|DAILY_MATERIAL_DUPLICATE:|REGISTRY_BLOCKED:|BACKGROUND_FETCH_REQUIRED:|BACKGROUND_FETCH_INCOMPLETE:') {
            return 'LINT_INPUT_BLOCKED_NO_RETRY: deterministic source discovery, registry, or background-preflight failure; repair the recorded prerequisite before resuming.'
        }
    }
    # LINT_TERMINAL_COVER_REVIEW_NO_RETRY: a cover layout review is a stable
    # content/layout result. Retrying the same immutable manifest only repeats
    # the work; leave the evidence for the caller to repair instead.
    $summary=Join-Path $run 'six-account-run.json'
    if(-not(Test-Path -LiteralPath $summary -PathType Leaf)){return $null}
    try {
        $s=Get-Content -LiteralPath $summary -Raw -Encoding UTF8|ConvertFrom-Json
        $accounts=@($s.accounts)
        if([string]$s.status -ne 'REVIEW' -or $accounts.Count -eq 0){return $null}
        $errors=@($accounts | ForEach-Object {[string]$_.error})
        if(@($errors | Where-Object {$_ -notmatch 'COVER_BUILD_REVIEW|COVER_ACCOUNT_THEME_INSTALL_REVIEW|PARTIAL_LOCAL_FALLBACK'}).Count -eq 0) {
            return "LINT_TERMINAL_REVIEW_NO_RETRY: $($accounts.Count) account(s) have deterministic cover/install or local-fallback outcomes."
        }
    } catch { return $null }
    return $null
}
function Write-RunSummary {
    $sixSummary=Join-Path $run 'six-account-run.json'
    if(Test-Path -LiteralPath $sixSummary -PathType Leaf){
        try { & $exceptionClassifier -RunDir $run | Out-Null } catch { Add-Event 'EDGE_CASE_CLASSIFICATION_FAILED' $_.Exception.Message }
    }
    & $summaryWriter -RunDir $run | Out-Null
}

$lock=$null; $ownsLock=$false
try {
    try { $lock=[IO.File]::Open($lockPath,[IO.FileMode]::CreateNew,[IO.FileAccess]::Write,[IO.FileShare]::Read) } catch { throw "RUN_ALREADY_ACTIVE_OR_STALE_LOCK: $lockPath" }
    $ownsLock=$true; $bytes=[Text.Encoding]::UTF8.GetBytes("$PID $token"); $lock.Write($bytes,0,$bytes.Length); $lock.Flush()
    $progress=Get-Progress; $lastFingerprint=[string]$progress.fingerprint; $lastProgress=Get-Date
    Write-Status 'running' 'healthy' 'STARTING' $progress 1 $null $lastProgress $null
    Add-Event 'RUNNER_STARTED' $command
    # Canonical child entry points use this inherited marker to reject the
    # unsupported "start a worker directly in the background" path.
    $env:MEDICAL_PIPELINE_RUNNER_TOKEN=$token
    $pwsh=(Get-Command pwsh.exe -ErrorAction Stop).Source
    for($attempt=1; $attempt -le $MaxAttempts; $attempt++) {
        $stdout=Join-Path $run "runner-attempt-$attempt.stdout.log"; $stderr=Join-Path $run "runner-attempt-$attempt.stderr.log"
        $childArgs=Join-ProcessArguments (@('-NoProfile','-ExecutionPolicy','Bypass','-File',$command)+$CommandArgument)
        $child=Start-Process -FilePath $pwsh -ArgumentList $childArgs -WorkingDirectory $run -PassThru -RedirectStandardOutput $stdout -RedirectStandardError $stderr
        Add-Event 'CHILD_STARTED' "attempt=$attempt pid=$($child.Id)"
        while(-not $child.HasExited) {
            Start-Sleep -Seconds $HeartbeatSeconds
            $child.Refresh(); $progress=Get-Progress
            if([string]$progress.fingerprint -ne $lastFingerprint){$lastFingerprint=[string]$progress.fingerprint;$lastProgress=Get-Date;Add-Event 'BUSINESS_PROGRESS' $lastFingerprint}
            $checkpointStale = ((Get-Date)-$lastProgress).TotalSeconds -gt $SuspectAfterSeconds
            $activityAt = Get-BusinessActivityAt
            $activityStale = (-not $activityAt) -or (((Get-Date).ToUniversalTime()-$activityAt.ToUniversalTime()).TotalSeconds -gt $SuspectAfterSeconds)
            # LINT_CHECKPOINT_HEALTH_FALSE_POSITIVE: do not call a large deck
            # suspect merely because it has not yet committed its next project
            # checkpoint while slide/QA files are still being written.
            $health=if($checkpointStale -and $activityStale){'suspect'}else{'healthy'}
            Write-Status 'running' $health 'PRODUCE' $progress $attempt $null $lastProgress $child
        }
        $progress=Get-Progress
        if($child.ExitCode -eq 0 -and (Test-VerifiedSuccess)) {
            Write-Status 'succeeded' 'healthy' 'COMPLETE' $progress $attempt 0 $lastProgress $child
            Add-Event 'RUNNER_SUCCEEDED'; Write-RunSummary; exit 0
        }
        $detail="Child exit=$($child.ExitCode); verified full installation is false."
        $nonRetryable=Get-NonRetryableFailureDetail -Attempt $attempt
        if($nonRetryable) {
            $detail="$detail $nonRetryable"
            Add-Event 'LINT_TERMINAL_NO_RETRY' $nonRetryable
        }
        Add-Event 'CHILD_FAILED' $detail
        if(($attempt -lt $MaxAttempts) -and (-not $nonRetryable)) {
            Write-Status 'running' 'healthy' 'RETRYING' $progress $attempt $child.ExitCode $lastProgress $child $detail
            Add-Event 'RETRY_SCHEDULED' "next_attempt=$($attempt+1)"; continue
        }
        Write-Status 'failed' 'healthy' 'FAILED' $progress $attempt $child.ExitCode $lastProgress $child $detail
        Write-RunSummary
        exit 1
    }
} catch {
    if($ownsLock) { $progress=Get-Progress; Write-Status 'failed' 'healthy' 'FAILED' $progress 1 1 (Get-Date) $null $_.Exception.Message; Add-Event 'RUNNER_ERROR' $_.Exception.Message; Write-RunSummary }
    throw
} finally { if($lock){$lock.Dispose()}; if($ownsLock){Remove-Item -LiteralPath $lockPath -Force -ErrorAction SilentlyContinue} }
