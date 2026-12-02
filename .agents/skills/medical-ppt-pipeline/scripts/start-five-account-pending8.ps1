param(
    [string]$BatchId = '20261114-five-account-100-pending8',
    [string]$BatchSubfolder = '待发布8',
    [string]$RunRoot = 'F:\医疗\医护资料\runs',
    [string]$BusinessRoot = 'F:\医疗\医疗拼图',
    [switch]$AllowRetry,
    [switch]$RetryFailedOnly,
    [ValidateRange(60, 3600)][int]$PerPptTimeoutSeconds = 600,
    [ValidateRange(1, 10)][int]$MaxTimeoutReplacementAttempts = 3,
    [switch]$DisableTimeoutReplacement
)

# Autonomous, resumable job for the five-account low-budget acceptance batch.
# It never calls an AI model: semantic outlines, covers, rendering and QA use
# the deterministic tools already included in the medical-ppt-pipeline skill.
$ErrorActionPreference = 'Stop'
if ([string]::IsNullOrWhiteSpace($BatchSubfolder) -or [IO.Path]::GetFileName($BatchSubfolder) -cne $BatchSubfolder -or $BatchSubfolder -in @('.', '..')) {
    throw "BATCH_SUBFOLDER_BLOCKED: invalid batch subfolder: $BatchSubfolder"
}
if ([string]::IsNullOrWhiteSpace($env:MEDICAL_PIPELINE_RUNNER_TOKEN)) {
    throw 'UNSUPPORTED_DIRECT_LAUNCH: use start-production-run.ps1 so status, watchdog and recovery remain attached.'
}
if ($RetryFailedOnly -and -not $AllowRetry) {
    throw 'INVALID_RETRY_OPTIONS: -RetryFailedOnly requires -AllowRetry.'
}
$scriptRoot = $PSScriptRoot
$run = Join-Path $RunRoot $BatchId
$log = Join-Path $run 'local-production.log'
$accounts = @('ppt赶稿库', '星盏PPT', '莹点PPT', '小贴纸PPT', 'PPT救急包')
# status.json is owned by production-runner.ps1. Keep stage calls below as
# compatibility no-ops so this entry point cannot create a competing state.
function Save-State([string]$Status, [string]$Stage, [string]$Detail = '') { }

New-Item -ItemType Directory -Force -Path $run | Out-Null
Start-Transcript -LiteralPath $log -Append | Out-Null
try {
    $env:PYTHONUTF8 = '1'
    $manifest = Join-Path $run 'input-manifest.json'
    $plan = Join-Path $run 'batch-plan.json'
    $raw = Join-Path $run 'backgrounds-raw'
    $backgrounds = Join-Path $run 'backgrounds'
    Save-State 'RUNNING' 'DISCOVER_INPUTS'
    if (-not (Test-Path -LiteralPath $manifest -PathType Leaf)) {
        & (Join-Path $scriptRoot 'discover-batch-inputs.ps1') -RequiredCount 100 -Accounts $accounts -OutputManifest $manifest -CompactOutput | Out-File (Join-Path $run 'input-discovery-summary.json') -Encoding utf8NoBOM
    }
    Save-State 'RUNNING' 'BUILD_PLAN'
    if (-not (Test-Path -LiteralPath $plan -PathType Leaf)) {
        & (Join-Path $scriptRoot 'new-batch-plan-from-outline.ps1') -SourceManifest $manifest -BatchId $BatchId -BatchSubfolder $BatchSubfolder -OutputPlan $plan -NoCoverPerAccount 4 -CompactOutput | Out-File (Join-Path $run 'plan-summary.json') -Encoding utf8NoBOM
    }
    if (-not (Test-Path -LiteralPath $plan -PathType Leaf)) { throw 'PLAN_BLOCKED: inspect semantic-review.json for the minimal set requiring review.' }
    $planned = Get-Content -LiteralPath $plan -Raw -Encoding utf8 | ConvertFrom-Json
    if ([string]$planned.schema -ne 'medical-ppt-six-account-plan-v1') { throw 'PLAN_BLOCKED: generated plan has an unsupported schema.' }
    # A timed-out source is replaced; never double the limit and retry it.
    $effectivePerPptTimeoutSeconds = $PerPptTimeoutSeconds
    Save-State 'RUNNING' 'PREPARE_BACKGROUNDS'
    $backgroundReady = $false
    $backgroundReport = Join-Path $backgrounds 'report.json'
    if (Test-Path -LiteralPath $backgroundReport -PathType Leaf) {
        try { $backgroundReady = ([int]((Get-Content -LiteralPath $backgroundReport -Raw -Encoding UTF8 | ConvertFrom-Json).selected) -eq 20) } catch { $backgroundReady = $false }
    }
    if (-not $backgroundReady -and (Test-Path -LiteralPath $backgrounds -PathType Container)) {
        # LINT_BACKGROUND_SELECTED_COUNT: a directory or successful selector
        # exit is not proof that the required number survived validation.
        # Preserve the incomplete evidence instead of treating it as ready.
        $archive = Join-Path $run ('backgrounds-incomplete-' + (Get-Date).ToString('yyyyMMddHHmmss'))
        Move-Item -LiteralPath $backgrounds -Destination $archive
    }
    if (-not $backgroundReady) {
        New-Item -ItemType Directory -Force -Path $raw | Out-Null
        $retained = 'F:\医疗\医护资料\runs\20261111-six-account-120-pending7-plan\backgrounds-extra-raw-v2'
        if (@(Get-ChildItem -LiteralPath $raw -File -ErrorAction SilentlyContinue | Where-Object Extension -match '^\.(jpg|jpeg|png)$').Count -eq 0) {
            Get-ChildItem -LiteralPath $retained -File | Where-Object { $_.Extension -match '^\.(jpg|jpeg|png)$' } | ForEach-Object {
                Copy-Item -LiteralPath $_.FullName -Destination (Join-Path $raw $_.Name) -Force
                $sidecar = $_.FullName + '.license.json'
                if (Test-Path -LiteralPath $sidecar) { Copy-Item -LiteralPath $sidecar -Destination ((Join-Path $raw $_.Name) + '.license.json') -Force }
            }
        }
        $have = @(Get-ChildItem -LiteralPath $raw -File | Where-Object Extension -match '^\.(jpg|jpeg|png)$').Count
        if ($have -lt 20) { & (Join-Path $scriptRoot 'fetch-commons-cc0-backgrounds.ps1') -OutputDir $raw -Count (20 - $have) | Out-File (Join-Path $run 'background-fetch-summary.json') -Encoding utf8NoBOM }
        for ($selectionAttempt = 1; $selectionAttempt -le 2 -and (-not $backgroundReady); $selectionAttempt++) {
            & py (Join-Path $scriptRoot 'bg_select.py') $raw --output $backgrounds --count 20 --require-license | Out-File (Join-Path $run 'background-selection-summary.txt') -Encoding utf8NoBOM
            $selected = 0
            try { $selected = [int]((Get-Content -LiteralPath (Join-Path $backgrounds 'report.json') -Raw -Encoding UTF8 | ConvertFrom-Json).selected) } catch { $selected = 0 }
            if ($selected -eq 20) { $backgroundReady = $true; break }
            # The fetcher validates source dimensions, while bg_select also
            # validates crop viability. Fetch a small surplus and reselect.
            $need = (20 - $selected) + 4
            & (Join-Path $scriptRoot 'fetch-commons-cc0-backgrounds.ps1') -OutputDir $raw -Count $need -MaxAttempts 36 | Out-File (Join-Path $run 'background-refetch-summary.json') -Encoding utf8NoBOM
            $archive = Join-Path $run ('backgrounds-insufficient-' + $selectionAttempt + '-' + (Get-Date).ToString('yyyyMMddHHmmss'))
            Move-Item -LiteralPath $backgrounds -Destination $archive
        }
        if (-not $backgroundReady) { throw 'BACKGROUND_FETCH_INCOMPLETE: selection did not yield 20 valid unique backgrounds after bounded replacement fetch.' }
    }
    Save-State 'RUNNING' 'PREFLIGHT'
    # The production entry has always been a checkpoint-only continuation.
    # Pass its two fixed recovery switches explicitly to preflight too: a
    # recorded plan made before midnight must be admitted before we can verify
    # and skip its completed projects.
    & (Join-Path $scriptRoot 'run-six-account-batch.ps1') -PlanPath $plan -BackgroundDir $backgrounds -RunRoot $RunRoot -BusinessRoot $BusinessRoot -AgentId "local-$BatchSubfolder-scheduler" -PreflightOnly -AllowRetry -RetryFailedOnly -PerPptTimeoutSeconds $effectivePerPptTimeoutSeconds |
        ConvertTo-Json -Depth 8 | Set-Content -LiteralPath (Join-Path $run 'preflight-local.json') -Encoding utf8NoBOM
    Save-State 'RUNNING' 'PRODUCE'
    # Preflight intentionally creates the batch checkpoint.  Continue from it
    # and preserve any per-account checkpoints if a later resume is needed.
    $productionOutput = & (Join-Path $scriptRoot 'run-six-account-batch.ps1') -PlanPath $plan -BackgroundDir $backgrounds -RunRoot $RunRoot -BusinessRoot $BusinessRoot -AgentId "local-$BatchSubfolder-scheduler" -Apply -AllowRetry -RetryFailedOnly -PerPptTimeoutSeconds $effectivePerPptTimeoutSeconds
    $productionOutput | ConvertTo-Json -Depth 12 | Set-Content -LiteralPath (Join-Path $run 'local-production-summary.json') -Encoding utf8NoBOM
    $sixSummary = Get-Content -LiteralPath (Join-Path $run 'six-account-run.json') -Raw -Encoding UTF8 | ConvertFrom-Json
    $timeoutCount = @($sixSummary.accounts | ForEach-Object { @($_.failed_projects) } | Where-Object { [string]$_.error -match 'per-PPT timeout after \d+ seconds' }).Count
    if ($timeoutCount -gt 0 -and -not $DisableTimeoutReplacement) {
        Save-State 'RUNNING' 'REPLACE_TIMED_OUT_MATERIALS' "$timeoutCount timed-out source(s)"
        & (Join-Path $scriptRoot 'replace-timed-out-materials.ps1') -ParentRunDir $run -BusinessRoot $BusinessRoot -PerPptTimeoutSeconds $effectivePerPptTimeoutSeconds -MaxReplacementAttempts $MaxTimeoutReplacementAttempts -Apply |
            Set-Content -LiteralPath (Join-Path $run 'timeout-replacement-compact.json') -Encoding utf8NoBOM
    }
    Save-State 'COMPLETE' 'COMPLETE' 'Read local-production-summary.json and summary.html.'
} catch {
    Save-State 'NEEDS_ATTENTION' 'FAILED' $_.Exception.Message
    throw
} finally { Stop-Transcript | Out-Null }
