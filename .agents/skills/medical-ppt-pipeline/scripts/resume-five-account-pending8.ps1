param([string]$BatchId = '20261114-five-account-100-pending8', [string]$RunRoot = 'F:\医疗\医护资料\runs')

$ErrorActionPreference = 'Stop'
if ([string]::IsNullOrWhiteSpace($env:MEDICAL_PIPELINE_RUNNER_TOKEN)) {
    throw 'UNSUPPORTED_DIRECT_LAUNCH: use start-production-run.ps1 so status, watchdog and recovery remain attached.'
}
$run = Join-Path $RunRoot $BatchId
$raw = Join-Path $run 'backgrounds-raw'
$backgrounds = Join-Path $run 'backgrounds'
# status.json is owned by production-runner.ps1. Keep these calls as no-ops so
# a resume cannot create a second conflicting scheduler state.
function Save-State([string]$Status, [string]$Stage, [string]$Detail = '') { }

try {
    $env:PYTHONUTF8 = '1'
    Save-State 'RUNNING' 'FINALIZE_BACKGROUNDS'
    $ready = $false
    $readyReport = Join-Path $backgrounds 'report.json'
    if (Test-Path -LiteralPath $readyReport -PathType Leaf) {
        try { $ready = ([int]((Get-Content -LiteralPath $readyReport -Raw -Encoding UTF8 | ConvertFrom-Json).selected) -eq 20) } catch { $ready = $false }
    }
    if (-not $ready -and (Test-Path -LiteralPath $backgrounds)) {
        $archive = Join-Path $run ('background-prep-interrupted-' + (Get-Date).ToString('yyyyMMddHHmmss'))
        Move-Item -LiteralPath $backgrounds -Destination $archive
    }
    if (-not $ready) {
        & py (Join-Path $PSScriptRoot 'bg_select.py') $raw --output $backgrounds --count 20 --require-license
        if ($LASTEXITCODE -ne 0) { throw 'BACKGROUND_PREPROCESS_FAILED' }
    }
    $report = Get-Content -LiteralPath (Join-Path $backgrounds 'report.json') -Raw -Encoding UTF8 | ConvertFrom-Json
    if ([int]$report.selected -ne 20) { throw "BACKGROUND_FETCH_INCOMPLETE: selected $($report.selected) of 20." }
    Save-State 'RUNNING' 'HANDOFF_TO_PRODUCTION'
    # A resume is the only permitted cross-date path.  The downstream batch
    # runner still verifies the exact recorded plan and skips completed work.
    & (Join-Path $PSScriptRoot 'start-five-account-pending8.ps1') -BatchId $BatchId -RunRoot $RunRoot -AllowRetry -RetryFailedOnly
    exit $LASTEXITCODE
} catch {
    Save-State 'NEEDS_ATTENTION' 'FAILED' $_.Exception.Message
    throw
}
