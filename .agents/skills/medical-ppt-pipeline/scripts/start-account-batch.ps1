param(
    [string]$BatchId = '20261121-ppt救急包-20-pending11',
    [string]$BatchSubfolder = '待发布11',
    [string]$RunRoot = 'F:\医疗\医护资料\runs',
    [string]$BusinessRoot = 'F:\医疗\医疗拼图',
    [string[]]$Accounts = @('ppt赶稿库', '星盏PPT', '莹点PPT', '小贴纸PPT', 'PPT救急包'),
    [ValidateRange(1, 1000)][int]$RequiredCount = 20,
    [switch]$AllowRetry,
    [switch]$RetryFailedOnly,
    [ValidateRange(60, 3600)][int]$PerPptTimeoutSeconds = 600,
    [ValidateRange(1, 10)][int]$MaxTimeoutReplacementAttempts = 3,
    [switch]$DisableTimeoutReplacement
)

# Deterministic, resumable production entry for an arbitrary account subset.
# Same constraints as the six-account path: no model calls, registry-based
# dedupe, plan-driven covers, per-account 5-PPT background grouping.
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
if ($Accounts.Count -eq 0 -or @($Accounts | Sort-Object -Unique).Count -ne $Accounts.Count) {
    throw 'BATCH_ACCOUNTS_BLOCKED: Accounts must be a non-empty unique list.'
}
if ($RequiredCount % $Accounts.Count -ne 0) {
    throw "BATCH_ACCOUNTS_BLOCKED: RequiredCount $RequiredCount must divide evenly across $($Accounts.Count) account(s)."
}
$perAccount = [int]($RequiredCount / $Accounts.Count)
# Background pools are sized by the group rule, not by a fixed 20: one photo
# per 5 PPTs of every account in this batch.
$requiredBackgroundCount = 0
foreach ($account in $Accounts) { $requiredBackgroundCount += [int][Math]::Ceiling($perAccount / 5) }

$scriptRoot = $PSScriptRoot
$run = Join-Path $RunRoot $BatchId
$log = Join-Path $run 'local-production.log'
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
        & (Join-Path $scriptRoot 'discover-batch-inputs.ps1') -RequiredCount $RequiredCount -Accounts $Accounts -OutputManifest $manifest -CompactOutput | Out-File (Join-Path $run 'input-discovery-summary.json') -Encoding utf8NoBOM
    }
    Save-State 'RUNNING' 'BUILD_PLAN'
    if (-not (Test-Path -LiteralPath $plan -PathType Leaf)) {
        & (Join-Path $scriptRoot 'new-batch-plan-from-outline.ps1') -SourceManifest $manifest -BatchId $BatchId -BatchSubfolder $BatchSubfolder -OutputPlan $plan -NoCoverPerAccount 4 -CompactOutput | Out-File (Join-Path $run 'plan-summary.json') -Encoding utf8NoBOM
    }
    if (-not (Test-Path -LiteralPath $plan -PathType Leaf)) { throw 'PLAN_BLOCKED: inspect semantic-review.json for the minimal set requiring review.' }
    $planned = Get-Content -LiteralPath $plan -Raw -Encoding utf8 | ConvertFrom-Json
    if ([string]$planned.schema -ne 'medical-ppt-six-account-plan-v1') { throw 'PLAN_BLOCKED: generated plan has an unsupported schema.' }
    # A timeout is a terminal result for that source. Do not double the limit
    # and retry the same large/problematic PPT; the bounded replacement stage
    # below selects a new registered material instead.
    $effectivePerPptTimeoutSeconds = $PerPptTimeoutSeconds
    Save-State 'RUNNING' 'PREPARE_BACKGROUNDS'
    $backgroundReady = $false
    $backgroundReport = Join-Path $backgrounds 'report.json'
    if (Test-Path -LiteralPath $backgroundReport -PathType Leaf) {
        try { $backgroundReady = ([int]((Get-Content -LiteralPath $backgroundReport -Raw -Encoding UTF8 | ConvertFrom-Json).selected) -eq $requiredBackgroundCount) } catch { $backgroundReady = $false }
    }
    if (-not $backgroundReady -and (Test-Path -LiteralPath $backgrounds -PathType Container)) {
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
        if ($have -lt $requiredBackgroundCount) { & (Join-Path $scriptRoot 'fetch-commons-cc0-backgrounds.ps1') -OutputDir $raw -Count ($requiredBackgroundCount - $have) | Out-File (Join-Path $run 'background-fetch-summary.json') -Encoding utf8NoBOM }
        for ($selectionAttempt = 1; $selectionAttempt -le 2 -and (-not $backgroundReady); $selectionAttempt++) {
            & py (Join-Path $scriptRoot 'bg_select.py') $raw --output $backgrounds --count $requiredBackgroundCount --require-license | Out-File (Join-Path $run 'background-selection-summary.txt') -Encoding utf8NoBOM
            $selected = 0
            try { $selected = [int]((Get-Content -LiteralPath (Join-Path $backgrounds 'report.json') -Raw -Encoding UTF8 | ConvertFrom-Json).selected) } catch { $selected = 0 }
            if ($selected -eq $requiredBackgroundCount) { $backgroundReady = $true; break }
            $need = ($requiredBackgroundCount - $selected) + 2
            & (Join-Path $scriptRoot 'fetch-commons-cc0-backgrounds.ps1') -OutputDir $raw -Count $need -MaxAttempts 36 | Out-File (Join-Path $run 'background-refetch-summary.json') -Encoding utf8NoBOM
            $archive = Join-Path $run ('backgrounds-insufficient-' + $selectionAttempt + '-' + (Get-Date).ToString('yyyyMMddHHmmss'))
            Move-Item -LiteralPath $backgrounds -Destination $archive
        }
        if (-not $backgroundReady) { throw "BACKGROUND_FETCH_INCOMPLETE: selection did not yield $requiredBackgroundCount valid unique backgrounds after bounded replacement fetch." }
    }
    Save-State 'RUNNING' 'PREFLIGHT'
    & (Join-Path $scriptRoot 'run-six-account-batch.ps1') -PlanPath $plan -BackgroundDir $backgrounds -RunRoot $RunRoot -BusinessRoot $BusinessRoot -AgentId "local-$BatchSubfolder-scheduler" -PreflightOnly -AllowRetry -RetryFailedOnly -PerPptTimeoutSeconds $effectivePerPptTimeoutSeconds |
        ConvertTo-Json -Depth 8 | Set-Content -LiteralPath (Join-Path $run 'preflight-local.json') -Encoding utf8NoBOM
    Save-State 'RUNNING' 'PRODUCE'
    $productionOutput = & (Join-Path $scriptRoot 'run-six-account-batch.ps1') -PlanPath $plan -BackgroundDir $backgrounds -RunRoot $RunRoot -BusinessRoot $BusinessRoot -AgentId "local-$BatchSubfolder-scheduler" -Apply -AllowRetry -RetryFailedOnly -PerPptTimeoutSeconds $effectivePerPptTimeoutSeconds
    $productionOutput | ConvertTo-Json -Depth 12 | Set-Content -LiteralPath (Join-Path $run 'local-production-summary.json') -Encoding utf8NoBOM
    $sixSummaryPath = Join-Path $run 'six-account-run.json'
    $sixSummary = Get-Content -LiteralPath $sixSummaryPath -Raw -Encoding UTF8 | ConvertFrom-Json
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
