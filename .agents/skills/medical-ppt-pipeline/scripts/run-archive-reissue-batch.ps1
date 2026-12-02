param(
    [Parameter(Mandatory = $true)][string]$RunDir,
    [Parameter(Mandatory = $true)][string]$BatchSubfolder,
    [string]$Account = 'ppt赶稿库',
    [string]$BusinessRoot = 'F:\医疗\医疗拼图',
    [string[]]$SourceRoots = @(
        'F:\医疗\10.14',
        'F:\医疗\内容素材',
        'F:\医疗\医护资料\input',
        'F:\医疗\医护资料\10份样品'
    ),
    [string]$RegistryDb = 'F:\医疗\_pipeline-state\account-material-registry.sqlite3',
    [ValidateRange(1, 3650)][int]$MinArchiveAgeDays = 30,
    [ValidateRange(1, 365)][int]$RecentTopicCooldownDays = 8,
    [ValidateRange(1, 10)][int]$MaxReissuesPerSource = 1,
    [ValidateRange(1, 1000)][int]$TargetProjectCount = 20,
    [ValidateRange(1, 200)][int]$MaxCandidateAttempts = 60,
    [ValidateRange(60, 3600)][int]$PerPptTimeoutSeconds = 600,
    [switch]$Apply
)

$ErrorActionPreference = 'Stop'
if ([string]::IsNullOrWhiteSpace($env:MEDICAL_PIPELINE_RUNNER_TOKEN)) {
    throw 'UNSUPPORTED_DIRECT_LAUNCH: archive reissue batch must run through start-production-run.ps1.'
}
if ($Account -cne 'ppt赶稿库') { throw 'ARCHIVE_REISSUE_BATCH_BLOCKED: only ppt赶稿库 has a validated archive-reissue dual-cover route.' }
if ([string]::IsNullOrWhiteSpace($BatchSubfolder) -or [IO.Path]::GetFileName($BatchSubfolder) -cne $BatchSubfolder) {
    throw 'ARCHIVE_REISSUE_BATCH_BLOCKED: BatchSubfolder must be one leaf directory name.'
}

$scriptRoot = $PSScriptRoot
$worker = Join-Path $scriptRoot 'run-archive-reissue.ps1'
$capacityTester = Join-Path $scriptRoot 'test-archive-reissue-capacity.ps1'
foreach ($requiredFile in @($worker,$capacityTester)) { if (-not (Test-Path -LiteralPath $requiredFile -PathType Leaf)) { throw "ARCHIVE_REISSUE_BATCH_BLOCKED: missing file: $requiredFile" } }
foreach ($required in @($BusinessRoot) + @($SourceRoots)) {
    if (-not (Test-Path -LiteralPath $required -PathType Container)) { throw "ARCHIVE_REISSUE_BATCH_BLOCKED: missing directory: $required" }
}

function Write-JsonFile {
    param([Parameter(Mandatory = $true)]$Value, [Parameter(Mandatory = $true)][string]$Path, [int]$Depth = 18)
    $parent = Split-Path -Parent $Path
    if ($parent) { New-Item -ItemType Directory -Path $parent -Force | Out-Null }
    $temporary = "$Path.tmp-$PID"
    $Value | ConvertTo-Json -Depth $Depth | Set-Content -LiteralPath $temporary -Encoding utf8NoBOM
    Move-Item -LiteralPath $temporary -Destination $Path -Force
}

function Get-BatchInventory {
    param([string]$PendingRoot)
    $projects = @(Get-ChildItem -LiteralPath $PendingRoot -Directory -ErrorAction SilentlyContinue)
    return [pscustomobject]@{
        projects = $projects
        project_count = $projects.Count
        collage_count = @(Get-ChildItem -LiteralPath $PendingRoot -Recurse -File -Filter '拼图_*.png' -ErrorAction SilentlyContinue).Count
        cover_count = @($projects | Where-Object { Test-Path -LiteralPath (Join-Path $_.FullName '成品封面图.png') -PathType Leaf }).Count
        portrait_cover_count = @($projects | Where-Object { Test-Path -LiteralPath (Join-Path $_.FullName '成品竖版封面图.png') -PathType Leaf }).Count
    }
}

$run = [IO.Path]::GetFullPath($RunDir)
New-Item -ItemType Directory -Path $run -Force | Out-Null
$pendingRoot = Join-Path (Join-Path (Join-Path ([IO.Path]::GetFullPath($BusinessRoot)) '待发布') $Account) $BatchSubfolder
if (-not (Test-Path -LiteralPath $pendingRoot -PathType Container)) {
    if (-not $Apply) { throw "ARCHIVE_REISSUE_BATCH_BLOCKED: pending root does not exist in validate-only mode: $pendingRoot" }
    New-Item -ItemType Directory -Path $pendingRoot -Force | Out-Null
}
$initial = Get-BatchInventory $pendingRoot
if ($initial.project_count -gt $TargetProjectCount) {
    throw "ARCHIVE_REISSUE_BATCH_BLOCKED: pending root already has $($initial.project_count) projects, above target $TargetProjectCount."
}
$neededCount = $TargetProjectCount - $initial.project_count
$capacityPath = Join-Path $run 'archive-reissue-capacity.json'
if ($neededCount -gt 0) {
    & $capacityTester -OutputPath $capacityPath -Account $Account -BusinessRoot $BusinessRoot -SourceRoots $SourceRoots -RegistryDb $RegistryDb -MinArchiveAgeDays $MinArchiveAgeDays -RecentTopicCooldownDays $RecentTopicCooldownDays -RequiredCount $neededCount | Out-Null
}

$summaryPath = Join-Path $run 'six-account-run.json'
$batchResultPath = Join-Path $run 'archive-reissue-batch-result.json'
$itemResults = [Collections.Generic.List[object]]::new()
$failedAttempts = [Collections.Generic.List[object]]::new()
$seedSummary = [ordered]@{
    schema='medical-ppt-six-account-run-v1'; status='PROCESSING'; batch_id=(Split-Path -Leaf $run); batch_date=(Get-Date -Format 'yyyy-MM-dd')
    batch_subfolder=$BatchSubfolder; account_count=1; failed_accounts=1; accounts_needing_intervention=0
    project_count=$initial.project_count; planned_project_count=$TargetProjectCount; isolated_project_count=0
    collage_count=$initial.collage_count; cover_count=$initial.cover_count; no_cover_count=($initial.project_count-$initial.cover_count); apply=[bool]$Apply
    accounts=@([ordered]@{ account_id=$Account; status='PROCESSING'; project_count=$initial.project_count; planned_project_count=$TargetProjectCount; failed_project_count=0; collage_count=$initial.collage_count; cover_count=$initial.cover_count; portrait_cover_count=$initial.portrait_cover_count; no_cover_count=($initial.project_count-$initial.cover_count); output_root=$run; error=$null; failed_projects=@() })
    cover_account_theme_status='PROCESSING'; archive_reissues=@(); failed_archive_reissue_attempts=@()
}
Write-JsonFile $seedSummary $summaryPath

$attempt = 0
while ($true) {
    $inventory = Get-BatchInventory $pendingRoot
    if ($inventory.project_count -ge $TargetProjectCount) { break }
    if ($attempt -ge $MaxCandidateAttempts) { break }
    $attempt++
    $nextIssue = $inventory.project_count + 1
    $childRun = Join-Path (Join-Path $run 'items') ('attempt-{0:D2}-issue-{1:D2}' -f $attempt, $nextIssue)
    try {
        $workerOutput = & $worker -ParentRunDir $run -RunDir $childRun -Account $Account -BusinessRoot $BusinessRoot -SourceRoots $SourceRoots -RegistryDb $RegistryDb -MinArchiveAgeDays $MinArchiveAgeDays -RecentTopicCooldownDays $RecentTopicCooldownDays -MaxReissuesPerSource $MaxReissuesPerSource -TargetProjectCount $nextIssue -PerPptTimeoutSeconds $PerPptTimeoutSeconds -Apply:$Apply
        $childResultPath = Join-Path $childRun 'archive-reissue-result.json'
        if (-not (Test-Path -LiteralPath $childResultPath -PathType Leaf)) { throw 'ARCHIVE_REISSUE_BATCH_ITEM_FAILED: child result is missing.' }
        $childResult = Get-Content -LiteralPath $childResultPath -Raw -Encoding UTF8 | ConvertFrom-Json
        if ([string]$childResult.status -notin @('INSTALLED','TECHNICAL_READY')) { throw "ARCHIVE_REISSUE_BATCH_ITEM_FAILED: child status is $($childResult.status)." }
        $itemResults.Add($childResult)
        $after = Get-BatchInventory $pendingRoot
        if ($Apply -and $after.project_count -ne ($inventory.project_count + 1)) {
            throw "ARCHIVE_REISSUE_BATCH_ITEM_FAILED: project count did not advance by one after issue $nextIssue."
        }
    }
    catch {
        $failedAttempts.Add([pscustomobject]@{ attempt=$attempt; issue_no=$nextIssue; run_dir=$childRun; error=$_.Exception.Message; at=(Get-Date).ToUniversalTime().ToString('o') })
    }
    Write-JsonFile ([ordered]@{
        schema='medical-ppt-archive-reissue-batch-progress-v1'; status='PROCESSING'; target=$TargetProjectCount
        current=(Get-BatchInventory $pendingRoot).project_count; attempts=$attempt; completed=@($itemResults); failed_attempts=@($failedAttempts)
    }) $batchResultPath
}

$final = Get-BatchInventory $pendingRoot
if ($final.project_count -ne $TargetProjectCount) {
    $failedSummary = [ordered]@{
        schema='medical-ppt-six-account-run-v1'; status='REVIEW'; batch_id=(Split-Path -Leaf $run); batch_date=(Get-Date -Format 'yyyy-MM-dd')
        batch_subfolder=$BatchSubfolder; account_count=1; failed_accounts=1; accounts_needing_intervention=1
        project_count=$final.project_count; planned_project_count=$TargetProjectCount; isolated_project_count=($TargetProjectCount-$final.project_count)
        collage_count=$final.collage_count; cover_count=$final.cover_count; no_cover_count=($final.project_count-$final.cover_count); apply=[bool]$Apply
        accounts=@([ordered]@{ account_id=$Account; status='PARTIAL_INSTALLED'; project_count=$final.project_count; planned_project_count=$TargetProjectCount; failed_project_count=($TargetProjectCount-$final.project_count); collage_count=$final.collage_count; cover_count=$final.cover_count; portrait_cover_count=$final.portrait_cover_count; no_cover_count=($final.project_count-$final.cover_count); output_root=$run; error='ARCHIVE_REISSUE_BATCH_INCOMPLETE'; failed_projects=@($failedAttempts) })
        cover_account_theme_status='PARTIAL_OR_REVIEW'; archive_reissues=@($itemResults); failed_archive_reissue_attempts=@($failedAttempts)
    }
    Write-JsonFile $failedSummary $summaryPath
    Write-JsonFile ([ordered]@{ schema='medical-ppt-archive-reissue-batch-result-v1'; status='REVIEW'; target=$TargetProjectCount; current=$final.project_count; attempts=$attempt; completed=@($itemResults); failed_attempts=@($failedAttempts) }) $batchResultPath
    throw "ARCHIVE_REISSUE_BATCH_INCOMPLETE: produced $($final.project_count) of $TargetProjectCount projects after $attempt attempts."
}

$finalSummary = [ordered]@{
    schema='medical-ppt-six-account-run-v1'; status=$(if($Apply){'INSTALLED'}else{'TECHNICAL_READY'}); batch_id=(Split-Path -Leaf $run); batch_date=(Get-Date -Format 'yyyy-MM-dd')
    batch_subfolder=$BatchSubfolder; account_count=1; failed_accounts=0; accounts_needing_intervention=0
    project_count=$final.project_count; planned_project_count=$TargetProjectCount; isolated_project_count=0
    collage_count=$final.collage_count; cover_count=$final.cover_count; no_cover_count=($final.project_count-$final.cover_count); apply=[bool]$Apply
    accounts=@([ordered]@{ account_id=$Account; status=$(if($Apply){'INSTALLED'}else{'TECHNICAL_READY'}); project_count=$final.project_count; planned_project_count=$TargetProjectCount; failed_project_count=0; collage_count=$final.collage_count; cover_count=$final.cover_count; portrait_cover_count=$final.portrait_cover_count; no_cover_count=($final.project_count-$final.cover_count); output_root=$run; error=$null; failed_projects=@() })
    cover_account_theme_status='PASS'; archive_reissues=@($itemResults); failed_archive_reissue_attempts=@($failedAttempts)
}
Write-JsonFile $finalSummary $summaryPath
Write-JsonFile ([ordered]@{
    schema='medical-ppt-archive-reissue-batch-result-v1'; status=$finalSummary.status; target=$TargetProjectCount; current=$final.project_count
    attempts=$attempt; completed_count=$itemResults.Count; recovered_attempt_failure_count=$failedAttempts.Count
    completed=@($itemResults); failed_attempts=@($failedAttempts); pending_root=$pendingRoot
}) $batchResultPath

[ordered]@{ status=$finalSummary.status; pending_root=$pendingRoot; project_count=$final.project_count; attempts=$attempt; completed=$itemResults.Count; recovered_failures=$failedAttempts.Count; report=$batchResultPath } | ConvertTo-Json -Compress
