param(
    [Parameter(Mandatory = $true)] [string]$PlanPath,
    [Parameter(Mandatory = $true)] [string]$BackgroundDir,
    [string]$RunRoot = 'F:\医疗\医护资料\runs',
    [string]$BusinessRoot = 'F:\医疗\医疗拼图',
    [ValidateRange(1, 3)] [int]$MaxAttempts = 2,
    [switch]$Apply
)

$ErrorActionPreference = 'Continue'
$workspace = Split-Path -Parent $PSScriptRoot
$pipeline = Join-Path $workspace '.agents\skills\medical-ppt-pipeline\scripts\run-six-account-batch.ps1'
$reporter = Join-Path $PSScriptRoot 'write-six-account-report.ps1'
foreach ($required in @($pipeline, $reporter, $PlanPath, $BackgroundDir, $RunRoot, $BusinessRoot)) {
    if (-not (Test-Path -LiteralPath $required)) { throw "AUTOPILOT_BLOCKED: missing $required" }
}

$plan = Get-Content -LiteralPath $PlanPath -Raw -Encoding UTF8 | ConvertFrom-Json
$batchId = [string]$plan.batch_id
$runDir = Join-Path (Resolve-Path -LiteralPath $RunRoot).Path $batchId
New-Item -ItemType Directory -Force -Path $runDir | Out-Null
$statePath = Join-Path $runDir 'autopilot-state.json'
$logPath = Join-Path $runDir 'autopilot.log'
$attempts = [Collections.Generic.List[object]]::new()

function Write-State([string]$State, [string]$Message) {
    [ordered]@{ schema = 'medical-ppt-local-autopilot-v1'; batch_id = $batchId; state = $State; updated_at = (Get-Date).ToString('o'); attempts = @($attempts); message = $Message; codex_required_for_normal_production = $false } |
        ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $statePath -Encoding utf8NoBOM
}

function Has-PartialFailure {
    $summary = Join-Path $runDir 'six-account-run.json'
    if (-not (Test-Path -LiteralPath $summary -PathType Leaf)) { return $false }
    try {
        $value = Get-Content -LiteralPath $summary -Raw -Encoding UTF8 | ConvertFrom-Json
        return @($value.accounts | Where-Object { [string]$_.status -like 'PARTIAL*' -or [int]$_.failed_project_count -gt 0 }).Count -gt 0
    } catch { return $true }
}

for ($attempt = 1; $attempt -le $MaxAttempts; $attempt++) {
    if ($attempt -gt 1 -and (Has-PartialFailure)) {
        $attempts.Add([pscustomobject]@{ attempt = $attempt; started_at = (Get-Date).ToString('o'); status = 'SKIPPED'; reason = 'PARTIAL_PROJECT_FAILURES_REQUIRE_TARGETED_INTERVENTION' })
        break
    }
    $arguments = @{ PlanPath = $PlanPath; BackgroundDir = $BackgroundDir; RunRoot = $RunRoot; BusinessRoot = $BusinessRoot; AgentId = 'local-autopilot' }
    if ($Apply) { $arguments.Apply = $true }
    if ($attempt -gt 1 -or (Test-Path -LiteralPath (Join-Path $runDir 'six-account-run.json') -PathType Leaf)) { $arguments.AllowRetry = $true; $arguments.RetryFailedOnly = $true }
    $started = Get-Date
    Write-State -State 'RUNNING' -Message "local attempt $attempt started"
    try {
        $output = @(& $pipeline @arguments 2>&1)
        $exit = $LASTEXITCODE
        $output | Out-File -LiteralPath $logPath -Append -Encoding utf8
        $attempts.Add([pscustomobject]@{ attempt = $attempt; started_at = $started.ToString('o'); completed_at = (Get-Date).ToString('o'); exit_code = $exit; status = if ($exit -eq 0) { 'COMPLETED' } else { 'REVIEW' } })
        if ($exit -eq 0) { break }
    } catch {
        $_ | Out-String | Out-File -LiteralPath $logPath -Append -Encoding utf8
        $attempts.Add([pscustomobject]@{ attempt = $attempt; started_at = $started.ToString('o'); completed_at = (Get-Date).ToString('o'); exit_code = $null; status = 'REVIEW'; reason = $_.Exception.Message })
    }
    if (Has-PartialFailure) { break }
}

$reportOutput = & $reporter -RunDir $runDir -BusinessRoot $BusinessRoot
$finalState = if (Has-PartialFailure) { 'NEEDS_TARGETED_INTERVENTION' } else { 'COMPLETED_OR_REVIEW_REPORTED' }
Write-State -State $finalState -Message 'Local job ended. Read summary.json, exceptions.json, and qa-dashboard.html; no Codex polling is required.'
$reportOutput
