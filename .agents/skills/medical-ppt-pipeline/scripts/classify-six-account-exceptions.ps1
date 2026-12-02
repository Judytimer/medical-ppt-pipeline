param(
    [Parameter(Mandatory = $true)] [string]$RunDir,
    [string]$OutputPath
)

$ErrorActionPreference = 'Stop'
$run = (Resolve-Path -LiteralPath $RunDir).Path.TrimEnd('\')
$summaryPath = Join-Path $run 'six-account-run.json'
if (-not (Test-Path -LiteralPath $summaryPath -PathType Leaf)) { throw "EDGE_CASE_BLOCKED: summary not found: $summaryPath" }
if (-not $OutputPath) { $OutputPath = Join-Path $run 'edge-cases.json' }
$summary = Get-Content -LiteralPath $summaryPath -Raw -Encoding UTF8 | ConvertFrom-Json
$items = [Collections.Generic.List[object]]::new()

foreach ($account in @($summary.accounts)) {
    $accountId = [string]$account.account_id
    $error = [string]$account.error
    if ($error -match 'invalid transition: PROCESSING -> INSTALLED') {
        $items.Add([pscustomobject]@{ account_id = $accountId; code = 'REGISTRY_TRANSITION_BYPASSED'; severity = 'recoverable'; automatic_action = 'verify checkpoint then write PROCESSING -> TECHNICAL_READY -> INSTALLED'; retry_scope = 'checkpoint_only'; model_required = $false; detail = $error })
    }
    $assignmentPath = Join-Path (Join-Path (Join-Path $run 'accounts') $accountId) 'collages\background-assignments.json'
    if (Test-Path -LiteralPath $assignmentPath -PathType Leaf) {
        $assignments = Get-Content -LiteralPath $assignmentPath -Raw -Encoding UTF8 | ConvertFrom-Json
        foreach ($assignment in @($assignments.assignments | Where-Object { [string]$_.status -ne 'TECHNICAL_READY' })) {
            $assignmentError = [string]$assignment.error
            # LINT_UNSUPPORTED_SLIDE_ASPECT_RATIO: the calibrated PhotoCraft
            # templates are 16:9 only.  Do not crop, stretch, or requeue the
            # whole account when a 4:3 / 3:2 source is intentionally isolated.
            if ($assignmentError -match 'slide aspect ratio ([0-9.]+) is outside the calibrated 16:9 range') {
                $ratio = [double]$Matches[1]
                $items.Add([pscustomobject]@{ account_id = $accountId; project_order = [int]$assignment.order; source_ppt = [string]$assignment.ppt; code = 'UNSUPPORTED_SLIDE_ASPECT_RATIO'; lint = 'LINT_UNSUPPORTED_SLIDE_ASPECT_RATIO'; severity = 'isolated'; aspect_ratio = $ratio; automatic_action = 'preserve source and partial artifacts; route this project only to the approved native fallback'; retry_scope = 'single_project_only'; model_required = $false; detail = $assignmentError })
                continue
            }
            $code = if ($assignmentError -match 'timeout') { 'RENDER_TIMEOUT_ISOLATED' } else { 'RENDER_PROJECT_REVIEW' }
            $items.Add([pscustomobject]@{ account_id = $accountId; project_order = [int]$assignment.order; source_ppt = [string]$assignment.ppt; code = $code; severity = if ($code -eq 'RENDER_TIMEOUT_ISOLATED') { 'isolated' } else { 'review' }; automatic_action = if ($code -eq 'RENDER_TIMEOUT_ISOLATED') { 'preserve artifacts; do not retry the whole account' } else { 'preserve artifacts and require targeted review' }; retry_scope = 'single_project_only'; model_required = $false; detail = $assignmentError })
        }
    }
}

$result = [ordered]@{
    schema = 'medical-ppt-edge-cases-v1'
    generated_at = (Get-Date).ToString('o')
    batch_id = [string]$summary.batch_id
    total_cases = $items.Count
    auto_recoverable_cases = @($items | Where-Object severity -eq 'recoverable').Count
    isolated_project_cases = @($items | Where-Object { $_.severity -eq 'isolated' }).Count
    cases = @($items)
    policy = '正常项目继续；异常项目按最小范围隔离；不由模型持续轮询或全量重做。'
}
$result | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $OutputPath -Encoding utf8NoBOM
[pscustomobject]@{ status = 'WRITTEN'; cases = $items.Count; output = $OutputPath } | ConvertTo-Json -Compress
