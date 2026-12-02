param(
    [Parameter(Mandatory = $true)][string]$RunDir,
    [int]$SuspectAfterSeconds=1200,
    [int]$IntervalSeconds=60,
    [switch]$Loop,
    [switch]$RenderDashboard,
    [switch]$DesktopAlert
)

# Read-only watchdog. Runner owns status.json; the watchdog only emits a
# diagnostic event and refreshes the derived HTML. A missing runner is UNKNOWN
# health evidence, never a fabricated failed task state.
$ErrorActionPreference='Stop'
$run=(Resolve-Path -LiteralPath $RunDir).Path
$statusPath=Join-Path $run 'status.json'; $eventsPath=Join-Path $run 'events.jsonl'
$renderer=Join-Path $PSScriptRoot 'render-production-dashboard.ps1'
$interval=[Math]::Max(5,$IntervalSeconds)
function Add-Diagnostic([string]$kind,[string]$detail){[ordered]@{at_utc=(Get-Date).ToUniversalTime().ToString('o');kind=$kind;detail=$detail;source='watchdog'}|ConvertTo-Json -Compress|Add-Content -LiteralPath $eventsPath -Encoding utf8NoBOM}
function Send-DesktopAlert([string]$text) {
    $msg = Join-Path $env:SystemRoot 'System32\msg.exe'
    if (Test-Path -LiteralPath $msg -PathType Leaf) {
        & $msg $env:USERNAME ("PPT 生产报警: " + $text) 2>$null | Out-Null
    }
}
function Get-BusinessActivityAt {
    # Project checkpoints advance only after an entire PPT passes its local QA.
    # During a large deck, newly written slides and account variants are the
    # earlier, deterministic proof of forward progress.  Exclude status/log/
    # dashboard files so the watchdog cannot mark its own writes as work.
    $latest = $null
    $accountRoot = Join-Path $run 'accounts'
    if (Test-Path -LiteralPath $accountRoot -PathType Container) {
        $candidate = Get-ChildItem -LiteralPath $accountRoot -File -Recurse -ErrorAction SilentlyContinue |
            Sort-Object LastWriteTimeUtc -Descending | Select-Object -First 1
        if ($candidate) { $latest = $candidate.LastWriteTimeUtc }
    }
    foreach ($leaf in @('preflight-local.json','local-production-summary.json','six-account-run.json')) {
        $item = Get-Item -LiteralPath (Join-Path $run $leaf) -ErrorAction SilentlyContinue
        if ($item -and (-not $latest -or $item.LastWriteTimeUtc -gt $latest)) { $latest = $item.LastWriteTimeUtc }
    }
    return $latest
}
function Check-Once {
    if(-not(Test-Path -LiteralPath $statusPath -PathType Leaf)){ return [pscustomobject]@{health='unknown';alert='RUNNER_STATUS_MISSING';detail='No authoritative runner status exists.'} }
    $s=Get-Content -LiteralPath $statusPath -Raw -Encoding UTF8|ConvertFrom-Json
    if([string]$s.task_state -ne 'running'){ return [pscustomobject]@{health=[string]$s.health;alert=if([string]$s.task_state -eq 'succeeded'){''}else{'TASK_NOT_RUNNING'};task_state=$s.task_state;detail=[string]$s.detail} }
    $runner=Get-Process -Id ([int]$s.runner_pid) -ErrorAction SilentlyContinue
    $age=((Get-Date).ToUniversalTime()-[datetime]$s.last_heartbeat_at).TotalSeconds
    if(-not $runner){ return [pscustomobject]@{health='unknown';alert='RUNNER_PROCESS_MISSING';task_state='running';detail='status.json is running but its runner PID is absent.'} }
    if($age -gt $SuspectAfterSeconds){ return [pscustomobject]@{health='suspect';alert='RUNNER_HEARTBEAT_STALE';task_state='running';detail=("heartbeat_age_seconds={0:N0}" -f $age)} }
    # Lints are diagnostics, not task-state writers.  A child can exit between
    # runner heartbeats; expose that gap immediately instead of falsely calling
    # the batch healthy until the runner notices it.
    if($s.child_pid -and -not (Get-Process -Id ([int]$s.child_pid) -ErrorAction SilentlyContinue)){
        return [pscustomobject]@{health='suspect';alert='LINT_CHILD_PROCESS_MISSING';task_state='running';detail=("child_pid={0} is absent while runner_pid={1} is alive" -f $s.child_pid,$s.runner_pid)}
    }
    # Checkpoint progress alone is too coarse for large PPTs.  Require both it
    # and real account-output activity to be stale before diagnosing a live
    # child as stuck.
    $progressAge=((Get-Date).ToUniversalTime()-[datetime]$s.last_progress_at).TotalSeconds
    $activityAt = Get-BusinessActivityAt
    $activityAge = if($activityAt){((Get-Date).ToUniversalTime()-$activityAt.ToUniversalTime()).TotalSeconds}else{[double]::PositiveInfinity}
    if($s.child_pid -and $progressAge -gt $SuspectAfterSeconds -and $activityAge -gt $SuspectAfterSeconds){
        return [pscustomobject]@{health='suspect';alert='LINT_BUSINESS_ACTIVITY_STALLED';task_state='running';detail=("checkpoint_age_seconds={0:N0}; activity_age_seconds={1:N0}; threshold_seconds={2}" -f $progressAge,$activityAge,$SuspectAfterSeconds)}
    }
    return [pscustomobject]@{health='healthy';alert='';task_state='running';detail=''}
}
$lastAlert=''
do {
    $result=Check-Once
    if($result.alert -and $result.alert -ne $lastAlert){
        Add-Diagnostic $result.alert ("health="+$result.health+"; "+$result.detail)
        if($DesktopAlert){Send-DesktopAlert $result.alert}
        $lastAlert=$result.alert
    } elseif(-not $result.alert) {$lastAlert=''}
    if($RenderDashboard){ & $renderer -RunDir $run -RefreshSeconds $interval | Out-Null }
    $result|ConvertTo-Json -Compress
    if($Loop -and $result.task_state -in @('succeeded','failed')){break}
    if($Loop){Start-Sleep -Seconds $interval}
} while($Loop)
