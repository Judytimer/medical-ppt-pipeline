param(
    [Parameter(Mandatory = $true)][string]$OutputPath,
    [string]$Account = 'ppt赶稿库',
    [string]$BusinessRoot = 'F:\医疗\医疗拼图',
    [string[]]$SourceRoots = @(
        'F:\医疗\10.14',
        'F:\医疗\内容素材',
        'F:\医疗\医护资料\input',
        'F:\医疗\医护资料\10份样品'
    ),
    [string]$RegistryDb = 'F:\医疗\_pipeline-state\account-material-registry.sqlite3',
    [string]$CopyrightExclusionCatalog,
    [ValidateRange(1,3650)][int]$MinArchiveAgeDays = 30,
    [ValidateRange(1,365)][int]$RecentTopicCooldownDays = 8,
    [ValidateRange(1,1000)][int]$RequiredCount = 20
)

$ErrorActionPreference = 'Stop'
$scriptRoot = $PSScriptRoot
$registry = Join-Path $scriptRoot 'account-material-registry.py'
$titlePolicy = Join-Path $scriptRoot 'archive-reissue-title-policy.ps1'
$copyrightHelper = Join-Path $scriptRoot 'copyright-exclusions.ps1'
foreach ($required in @($registry,$titlePolicy,$copyrightHelper)) { if (-not (Test-Path -LiteralPath $required -PathType Leaf)) { throw "ARCHIVE_REISSUE_PREFLIGHT_BLOCKED: missing file $required" } }
foreach ($required in @($BusinessRoot)+@($SourceRoots)) { if (-not (Test-Path -LiteralPath $required -PathType Container)) { throw "ARCHIVE_REISSUE_PREFLIGHT_BLOCKED: missing directory $required" } }
. $titlePolicy
. $copyrightHelper
if (-not $CopyrightExclusionCatalog) { $CopyrightExclusionCatalog = Get-DefaultCopyrightExclusionCatalogPath }
$copyrightCatalog = Import-CopyrightExclusionCatalog -Path $CopyrightExclusionCatalog

function Get-ArchiveProjectLeaves {
    param([string]$Root)
    $result = [Collections.Generic.List[object]]::new()
    foreach ($directory in @(Get-ChildItem -LiteralPath $Root -Directory | Sort-Object FullName)) {
        if (@(Get-ChildItem -LiteralPath $directory.FullName -File -Filter '*.png' -ErrorAction SilentlyContinue).Count -gt 0) { $result.Add($directory); continue }
        foreach ($child in @(Get-ChildItem -LiteralPath $directory.FullName -Directory -ErrorAction SilentlyContinue | Sort-Object FullName)) {
            if (@(Get-ChildItem -LiteralPath $child.FullName -File -Filter '*.png' -ErrorAction SilentlyContinue).Count -gt 0) { $result.Add($child) }
        }
    }
    return @($result)
}

$archiveRoot = Join-Path (Join-Path ([IO.Path]::GetFullPath($BusinessRoot)) '归档') $Account
$accountPendingRoot = Join-Path (Join-Path ([IO.Path]::GetFullPath($BusinessRoot)) '待发布') $Account
if (-not (Test-Path -LiteralPath $archiveRoot -PathType Container)) { throw "ARCHIVE_REISSUE_PREFLIGHT_BLOCKED: archive root missing $archiveRoot" }
$outputParent = Split-Path -Parent ([IO.Path]::GetFullPath($OutputPath))
New-Item -ItemType Directory -Path $outputParent -Force | Out-Null
$contextPath = Join-Path $outputParent 'archive-reissue-preflight-account-context.json'
$reissuePath = Join-Path $outputParent 'archive-reissue-preflight-ledger-context.json'
& py $registry --db $RegistryDb init | Out-Null
if ($LASTEXITCODE -ne 0) { throw 'ARCHIVE_REISSUE_PREFLIGHT_BLOCKED: registry init failed.' }
& py $registry --db $RegistryDb context --account-id $Account --output $contextPath | Out-Null
if ($LASTEXITCODE -ne 0) { throw 'ARCHIVE_REISSUE_PREFLIGHT_BLOCKED: account context failed.' }
& py $registry --db $RegistryDb reissue-context --account-id $Account --output $reissuePath | Out-Null
if ($LASTEXITCODE -ne 0) { throw 'ARCHIVE_REISSUE_PREFLIGHT_BLOCKED: reissue context failed.' }
$accountContext = Get-Content -LiteralPath $contextPath -Raw -Encoding UTF8 | ConvertFrom-Json
$reissueContext = Get-Content -LiteralPath $reissuePath -Raw -Encoding UTF8 | ConvertFrom-Json
$blockedHashes = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
foreach ($row in @($accountContext.assignments | Where-Object { [string]$_.status -in @('CLAIMED','PROCESSING') })) { [void]$blockedHashes.Add([string]$row.source_sha256) }
foreach ($row in @($reissueContext.reissues | Where-Object { [string]$_.status -ne 'RELEASED' })) { [void]$blockedHashes.Add([string]$row.source_sha256) }

$topicCutoff = [DateTimeOffset]::Now.AddDays(-$RecentTopicCooldownDays)
$recentTopics = [Collections.Generic.List[object]]::new()
function Add-RecentTopicRecord {
    param([string]$Title, $UpdatedAt, [string]$RecordType, [string]$RecordId, [string]$Status)
    if ([string]::IsNullOrWhiteSpace($Title) -or $null -eq $UpdatedAt) { return }
    $timestamp = [DateTimeOffset]::MinValue
    if ($UpdatedAt -is [DateTimeOffset]) { $timestamp = [DateTimeOffset]$UpdatedAt }
    elseif ($UpdatedAt -is [DateTime]) { $timestamp = [DateTimeOffset]([DateTime]$UpdatedAt) }
    elseif (-not [DateTimeOffset]::TryParse([string]$UpdatedAt, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::AllowWhiteSpaces, [ref]$timestamp)) { return }
    if ($timestamp -lt $topicCutoff) { return }
    $key = Get-ArchiveReissueTopicKey $Title
    if ([string]::IsNullOrWhiteSpace($key)) { return }
    $recentTopics.Add([pscustomobject]@{ topic_key=$key; title=$Title; updated_at=$timestamp.ToString('o'); record_type=$RecordType; record_id=$RecordId; status=$Status })
}
foreach ($row in @($accountContext.assignments | Where-Object { [string]$_.status -ne 'RELEASED' })) {
    $title = $(if (-not [string]::IsNullOrWhiteSpace([string]$row.normalized_title)) { [string]$row.normalized_title } else { [IO.Path]::GetFileNameWithoutExtension([string]$row.source_name) })
    Add-RecentTopicRecord $title $row.updated_at 'assignment' ([string]$row.assignment_id) ([string]$row.status)
}
foreach ($row in @($reissueContext.reissues | Where-Object { [string]$_.status -ne 'RELEASED' })) {
    Add-RecentTopicRecord ([string]$row.source_project_name) $row.updated_at 'archive_reissue' ([string]$row.reissue_id) ([string]$row.status)
}

$sourceByStem = @{}
foreach ($sourceRootItem in @($SourceRoots | Sort-Object -Unique)) {
    foreach ($file in @(Get-ChildItem -LiteralPath $sourceRootItem -Recurse -File -Filter '*.pptx' | Where-Object {
        $_.FullName -notmatch '\\【已归档-勿重复加工】\\|\\【重复文件备份-20261024】\\|\\runs\\|\\input-snapshot\\|\\\.agents\\|\\assets\\|\\备份\\'
    })) {
        $key = [IO.Path]::GetFileNameWithoutExtension($file.Name).Trim().ToLowerInvariant()
        if (-not $sourceByStem.ContainsKey($key)) { $sourceByStem[$key] = [Collections.Generic.List[string]]::new() }
        if (-not $sourceByStem[$key].Contains($file.FullName)) { $sourceByStem[$key].Add($file.FullName) }
    }
}

$existingNames = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
foreach ($root in @($accountPendingRoot,$archiveRoot)) {
    foreach ($directory in @(Get-ChildItem -LiteralPath $root -Directory -Recurse -ErrorAction SilentlyContinue)) { [void]$existingNames.Add($directory.Name) }
}
$reservedNames = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
$reservedTopics = [Collections.Generic.List[object]]::new()
$cutoff = (Get-Date).AddDays(-$MinArchiveAgeDays)
$eligible = [Collections.Generic.List[object]]::new()
$reasonCounts = @{}
function Add-Reason([string]$Reason) { $reasonCounts[$Reason] = 1 + $(if($reasonCounts.ContainsKey($Reason)){[int]$reasonCounts[$Reason]}else{0}) }
foreach ($archiveProject in @(Get-ArchiveProjectLeaves $archiveRoot | Sort-Object LastWriteTime,FullName)) {
    if ($archiveProject.LastWriteTime -gt $cutoff) { Add-Reason 'TOO_RECENT'; continue }
    if ($archiveProject.Name -match '标题修复前|阈值补丁前|双拼_归档|测试|备份') { Add-Reason 'TECHNICAL_BACKUP'; continue }
    $baseTitle = ($archiveProject.Name -replace '_(双拼_)?归档_\d{8}$','' -replace '_标题修复前_\d{8}$','' -replace '_双拼阈值补丁前_\d{8}$','').Trim()
    if ($null -ne (Find-CopyrightExclusionMatch -Value $baseTitle -Catalog $copyrightCatalog)) { Add-Reason 'COPYRIGHT_EXCLUDED'; continue }
    $topicKey = Get-ArchiveReissueTopicKey $baseTitle
    $recentMatch = @($recentTopics | Where-Object { Test-ArchiveReissueTopicOverlap $topicKey ([string]$_.topic_key) } | Select-Object -First 1)
    if ($recentMatch.Count -gt 0) { Add-Reason 'RECENT_TOPIC_COOLDOWN'; continue }
    $batchMatch = @($reservedTopics | Where-Object { Test-ArchiveReissueTopicOverlap $topicKey ([string]$_.topic_key) } | Select-Object -First 1)
    if ($batchMatch.Count -gt 0) { Add-Reason 'BATCH_TOPIC_COLLISION'; continue }
    $stemKey = $baseTitle.ToLowerInvariant()
    if (-not $sourceByStem.ContainsKey($stemKey) -or $sourceByStem[$stemKey].Count -ne 1) { Add-Reason 'SOURCE_NOT_UNIQUE'; continue }
    $sourcePath = [string]$sourceByStem[$stemKey][0]
    $sourceHash = (Get-FileHash -LiteralPath $sourcePath -Algorithm SHA256).Hash.ToUpperInvariant()
    if ($blockedHashes.Contains($sourceHash)) { Add-Reason 'ALREADY_ACTIVE_OR_REISSUED'; continue }
    $titlePlan = New-ArchiveReissueTitlePlan $baseTitle
    if ($null -eq $titlePlan) { Add-Reason 'TITLE_POLICY_NO_SAFE_VARIANT'; continue }
    $projectName = [string]$titlePlan.display_title
    if ($existingNames.Contains($projectName) -or $reservedNames.Contains($projectName)) { $projectName = "${projectName}新编" }
    if ($existingNames.Contains($projectName) -or $reservedNames.Contains($projectName)) { $projectName = "${projectName}再编" }
    if ($existingNames.Contains($projectName) -or $reservedNames.Contains($projectName)) { Add-Reason 'PROJECT_NAME_COLLISION'; continue }
    [void]$reservedNames.Add($projectName)
    $reservedTopics.Add([pscustomobject]@{ topic_key=$topicKey; title=$baseTitle })
    $eligible.Add([pscustomobject]@{
        source_project_name=$baseTitle; source_archive_path=$archiveProject.FullName; archive_age_days=[math]::Floor(((Get-Date)-$archiveProject.LastWriteTime).TotalDays)
        source_path=$sourcePath; source_sha256=$sourceHash; project_name=$projectName; display_title=[string]$titlePlan.display_title
        cover_short_title=[string]$titlePlan.cover_short_title; title_policy=[string]$titlePlan.policy; short_title_policy=[string]$titlePlan.short_title_policy; topic_key=$topicKey
    })
}
$status = $(if($eligible.Count -ge $RequiredCount){'PASS'}else{'INSUFFICIENT'})
$report = [ordered]@{
    schema='medical-ppt-archive-reissue-capacity-v3'; status=$status; account_id=$Account; min_archive_age_days=$MinArchiveAgeDays
    copyright_exclusion_catalog=[ordered]@{ catalog_id=[string]$copyrightCatalog.catalog_id; source_url=[string]$copyrightCatalog.source_url; title_count=[int]$copyrightCatalog.title_count }
    recent_topic_cooldown_days=$RecentTopicCooldownDays; recent_topic_record_count=$recentTopics.Count
    required_count=$RequiredCount; eligible_count=$eligible.Count; source_roots=@($SourceRoots); reason_counts=$reasonCounts; candidates=@($eligible)
}
$report | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $OutputPath -Encoding utf8NoBOM
if ($status -ne 'PASS') { throw "ARCHIVE_REISSUE_CAPACITY_INSUFFICIENT: required $RequiredCount, found $($eligible.Count)." }
[pscustomobject]@{ status=$status; required=$RequiredCount; eligible=$eligible.Count; report=[IO.Path]::GetFullPath($OutputPath) }
