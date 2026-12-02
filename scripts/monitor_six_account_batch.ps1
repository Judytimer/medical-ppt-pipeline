param(
    [Parameter(Mandatory = $true)]
    [string]$RunDir,

    [string]$BusinessRoot = 'F:\医疗\医疗拼图',

    [ValidateRange(30, 86400)]
    [int]$StallSeconds = 600,

    [switch]$Pretty
)

$ErrorActionPreference = 'Stop'

$runResolved = (Resolve-Path -LiteralPath $RunDir).Path.TrimEnd('\')
$planPath = Join-Path $runResolved 'batch-plan.json'
if (-not (Test-Path -LiteralPath $planPath -PathType Leaf)) {
    throw "MONITOR_BLOCKED: batch-plan.json not found in $runResolved"
}

$plan = Get-Content -LiteralPath $planPath -Raw -Encoding UTF8 | ConvertFrom-Json
$batchId = [string]$plan.batch_id
$batchSubfolder = if ($plan.batch_subfolder) { [string]$plan.batch_subfolder } else { $null }
$accounts = @($plan.accounts | ForEach-Object { [string]$_.account_id })
$now = Get-Date
$latestWrite = $null
$rows = [Collections.Generic.List[object]]::new()

foreach ($account in $accounts) {
    $expectedPerAccount = @($plan.accounts | Where-Object { [string]$_.account_id -eq $account } | Select-Object -First 1).items.Count
    $accountDir = Join-Path (Join-Path $runResolved 'accounts') $account
    $collageRoot = Join-Path $accountDir 'collages'
    $coverRoot = Join-Path $accountDir 'covers'
    $businessAccountRoot = Join-Path (Join-Path $BusinessRoot '待发布') $account
    $businessBatchRoot = if ($batchSubfolder) { Join-Path $businessAccountRoot $batchSubfolder } else { $businessAccountRoot }

    $projectDirs = if (Test-Path -LiteralPath $collageRoot -PathType Container) {
        @(Get-ChildItem -LiteralPath $collageRoot -Directory -ErrorAction SilentlyContinue)
    } else { @() }
    $completeProjects = @($projectDirs | Where-Object {
        Test-Path -LiteralPath (Join-Path $_.FullName 'local-run.json') -PathType Leaf
    }).Count
    $collages = if ($projectDirs.Count) {
        @(Get-ChildItem -LiteralPath $collageRoot -Recurse -File -Filter '拼图_*.png' -ErrorAction SilentlyContinue)
    } else { @() }
    $generatedCovers = if (Test-Path -LiteralPath $coverRoot -PathType Container) {
        @(Get-ChildItem -LiteralPath $coverRoot -File -Filter '*.png' -ErrorAction SilentlyContinue).Count
    } else { 0 }
    $businessProjects = if (Test-Path -LiteralPath $businessBatchRoot -PathType Container) {
        @(Get-ChildItem -LiteralPath $businessBatchRoot -Directory -ErrorAction SilentlyContinue).Count
    } else { 0 }
    $businessCovers = if (Test-Path -LiteralPath $businessBatchRoot -PathType Container) {
        @(Get-ChildItem -LiteralPath $businessBatchRoot -Recurse -File -Filter '成品封面图.png' -ErrorAction SilentlyContinue).Count
    } else { 0 }
    $qaPath = Join-Path $accountDir 'qa-results.json'
    $qaStatus = if (Test-Path -LiteralPath $qaPath -PathType Leaf) {
        try { [string](Get-Content -LiteralPath $qaPath -Raw -Encoding UTF8 | ConvertFrom-Json).status }
        catch { 'UNREADABLE' }
    } else { $null }

    $accountLatest = @(
        $collages | ForEach-Object LastWriteTime
        if (Test-Path -LiteralPath $qaPath -PathType Leaf) { (Get-Item -LiteralPath $qaPath).LastWriteTime }
    ) | Sort-Object -Descending | Select-Object -First 1
    if ($accountLatest -and (-not $latestWrite -or $accountLatest -gt $latestWrite)) { $latestWrite = $accountLatest }

    $rows.Add([pscustomobject]@{
        account = $account
        run_projects_started = $projectDirs.Count
        run_projects_complete = $completeProjects
        expected_projects = $expectedPerAccount
        collage_pngs = $collages.Count
        generated_covers = $generatedCovers
        business_projects = $businessProjects
        business_covers = $businessCovers
        business_no_cover = if ($businessProjects) { $businessProjects - $businessCovers } else { 0 }
        qa_status = $qaStatus
    })
}

$summaryPath = Join-Path $runResolved 'six-account-run.json'
$summary = if (Test-Path -LiteralPath $summaryPath -PathType Leaf) {
    try { Get-Content -LiteralPath $summaryPath -Raw -Encoding UTF8 | ConvertFrom-Json }
    catch { $null }
} else { $null }
$planSourceParent = Split-Path -Parent ([string]$plan.source_manifest)
$processKey = if ($planSourceParent) { Split-Path -Leaf $planSourceParent } else { $batchId }
$processes = @(Get-CimInstance Win32_Process -ErrorAction SilentlyContinue | Where-Object {
    $_.ProcessId -ne $PID -and $_.Name -eq 'pwsh.exe' -and
    $_.CommandLine -like '*run-six-account-batch.ps1*' -and
    ($_.CommandLine -like "*$batchId*" -or $_.CommandLine -like "*$processKey*")
})
$running = $processes.Count -gt 0
$ageSeconds = if ($latestWrite) { [int][math]::Max(0, ($now - $latestWrite).TotalSeconds) } else { $null }
$stalled = [bool]($running -and $null -ne $ageSeconds -and $ageSeconds -ge $StallSeconds)
$completeTotal = @($rows | Measure-Object run_projects_complete -Sum).Sum
$startedTotal = @($rows | Measure-Object run_projects_started -Sum).Sum
$expectedTotal = @($rows | Measure-Object expected_projects -Sum).Sum
$businessTotal = @($rows | Measure-Object business_projects -Sum).Sum
$businessCoversTotal = @($rows | Measure-Object business_covers -Sum).Sum

$result = [ordered]@{
    schema = 'medical-ppt-six-account-monitor-v1'
    checked_at = $now.ToString('o')
    batch_id = $batchId
    batch_subfolder = $batchSubfolder
    running = $running
    process_count = $processes.Count
    stalled = $stalled
    stall_threshold_seconds = $StallSeconds
    seconds_since_last_output = $ageSeconds
    progress = [ordered]@{
        projects_started = [int]$startedTotal
        projects_complete = [int]$completeTotal
        projects_expected = [int]$expectedTotal
        percent_complete = [math]::Round(100 * [double]$completeTotal / [math]::Max(1, [int]$expectedTotal), 1)
        business_projects = [int]$businessTotal
        business_covers = [int]$businessCoversTotal
        business_no_cover = [int]$businessTotal - [int]$businessCoversTotal
    }
    final_status = if ($summary) { [string]$summary.status } else { $null }
    accounts = $rows
}

$depth = 8
if ($Pretty) { $result | ConvertTo-Json -Depth $depth }
else { $result | ConvertTo-Json -Depth $depth -Compress }
