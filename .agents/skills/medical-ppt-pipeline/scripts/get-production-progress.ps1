param([Parameter(Mandatory = $true)][string]$RunDir)

# Read-only projection of the immutable plan plus per-project checkpoints.
# It is deliberately not a second scheduler state: production-runner.ps1 is
# the sole writer of status.json. This script supplies evidence to the runner,
# watchdog and dashboard without guessing that a file's existence means success.
$ErrorActionPreference = 'Stop'
$run = (Resolve-Path -LiteralPath $RunDir).Path
$planPath = Join-Path $run 'batch-plan.json'
if (-not (Test-Path -LiteralPath $planPath -PathType Leaf)) {
    [pscustomobject]@{ schema='medical-ppt-progress-v2'; evidence='PLAN_MISSING'; total=0; technical_ready=0; first_batch_ready=0; local_fallback=0; review=0; not_started=0; observed=0; accounts=@(); fingerprint='PLAN_MISSING' } | ConvertTo-Json -Depth 12
    exit 0
}

$plan = Get-Content -LiteralPath $planPath -Raw -Encoding UTF8 | ConvertFrom-Json
$accountRows = [System.Collections.Generic.List[object]]::new()
$global = [ordered]@{ technical_ready=0; first_batch_ready=0; local_fallback=0; review=0; not_started=0; observed=0; total=0 }

foreach ($account in @($plan.accounts)) {
    $accountId = [string]$account.account_id
    $items = @($account.items)
    $byName = @{}
    foreach ($item in $items) {
        $name = [IO.Path]::GetFileName([string]$item.source_ppt).ToLowerInvariant()
        if ($name) { $byName[$name] = $item }
    }
    $states = @{}
    $accountBase = Join-Path $run (Join-Path 'accounts' $accountId)
    $assignmentsPath = Join-Path $accountBase 'collages\background-assignments.json'
    if (Test-Path -LiteralPath $assignmentsPath -PathType Leaf) {
        try {
            $assignments = Get-Content -LiteralPath $assignmentsPath -Raw -Encoding UTF8 | ConvertFrom-Json
            foreach ($assignment in @($assignments.assignments)) {
                $name = [IO.Path]::GetFileName([string]$assignment.ppt).ToLowerInvariant()
                if ($byName.ContainsKey($name)) { $states[$name] = [string]$assignment.status }
            }
        } catch { }
    }
    Get-ChildItem -LiteralPath $accountBase -Recurse -Filter local-run.json -File -ErrorAction SilentlyContinue | ForEach-Object {
        try {
            $local = Get-Content -LiteralPath $_.FullName -Raw -Encoding UTF8 | ConvertFrom-Json
            $name = [IO.Path]::GetFileName([string]$local.input).ToLowerInvariant()
            if ($byName.ContainsKey($name)) { $states[$name] = [string]$local.status }
        } catch { }
    }
    $counts = [ordered]@{ technical_ready=0; first_batch_ready=0; local_fallback=0; review=0; not_started=0; observed=0; total=$items.Count }
    foreach ($name in $byName.Keys) {
        $state = if ($states.ContainsKey($name)) { [string]$states[$name] } else { 'NOT_STARTED' }
        switch ($state) {
            'TECHNICAL_READY' { $counts.technical_ready++; $counts.observed++ }
            'FIRST_BATCH_READY' { $counts.first_batch_ready++; $counts.observed++ }
            'LOCAL_FALLBACK' { $counts.local_fallback++; $counts.observed++ }
            'NOT_STARTED' { $counts.not_started++ }
            default { $counts.review++; $counts.observed++ }
        }
    }
    foreach ($key in @($global.Keys)) { $global[$key] += [int]$counts[$key] }
    $accountRows.Add([pscustomobject]@{ account_id=$accountId; counts=[pscustomobject]$counts })
}
$fingerprint = ('{0}|{1}|{2}|{3}|{4}|{5}' -f $global.total,$global.technical_ready,$global.first_batch_ready,$global.local_fallback,$global.review,$global.not_started)
[pscustomobject]@{ schema='medical-ppt-progress-v2'; evidence='PLAN_AND_PROJECT_CHECKPOINTS'; total=[int]$global.total; technical_ready=[int]$global.technical_ready; first_batch_ready=[int]$global.first_batch_ready; local_fallback=[int]$global.local_fallback; review=[int]$global.review; not_started=[int]$global.not_started; observed=[int]$global.observed; accounts=@($accountRows); fingerprint=$fingerprint } | ConvertTo-Json -Depth 12
