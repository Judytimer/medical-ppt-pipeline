param(
    [Parameter(Mandatory = $true)] [string]$ParentRunDir,
    [Parameter(Mandatory = $true)] [string]$RunDir,
    [string]$Account = 'ppt赶稿库',
    [string]$BusinessRoot = 'F:\医疗\医疗拼图',
    [Alias('SourceRoot')][string[]]$SourceRoots = @(
        'F:\医疗\10.14',
        'F:\医疗\内容素材',
        'F:\医疗\医护资料\input',
        'F:\医疗\医护资料\10份样品'
    ),
    [string]$RegistryDb = 'F:\医疗\_pipeline-state\account-material-registry.sqlite3',
    [string]$CopyrightExclusionCatalog,
    [ValidateRange(1, 3650)] [int]$MinArchiveAgeDays = 30,
    [ValidateRange(1, 365)] [int]$RecentTopicCooldownDays = 8,
    [ValidateRange(1, 10)] [int]$MaxReissuesPerSource = 1,
    [ValidateRange(1, 1000)] [int]$TargetProjectCount = 20,
    [ValidateRange(60, 3600)] [int]$PerPptTimeoutSeconds = 600,
    [switch]$Apply
)

$ErrorActionPreference = 'Stop'
if ([string]::IsNullOrWhiteSpace($env:MEDICAL_PIPELINE_RUNNER_TOKEN)) {
    throw 'UNSUPPORTED_DIRECT_LAUNCH: archive reissue must run through start-production-run.ps1.'
}

$scriptRoot = $PSScriptRoot
$workspaceRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $scriptRoot)))
$registry = Join-Path $scriptRoot 'account-material-registry.py'
$batchRenderer = Join-Path $scriptRoot 'run-photocraft-batch.ps1'
$finalizer = Join-Path $scriptRoot 'finalize-technical-run.ps1'
$pptGuard = Join-Path $scriptRoot 'assert-no-generated-ppt.ps1'
$fetcher = Join-Path $scriptRoot 'fetch-commons-cc0-backgrounds.ps1'
$backgroundSelector = Join-Path $scriptRoot 'bg_select.py'
$coverInstaller = Join-Path $scriptRoot 'install-cover-batch.ps1'
$landscapeRenderer = Join-Path $workspaceRoot 'scripts\build_avatar_landscape_covers.py'
$portraitRenderer = Join-Path $workspaceRoot 'scripts\build_avatar_covers.py'
$titlePolicy = Join-Path $scriptRoot 'archive-reissue-title-policy.ps1'
$copyrightHelper = Join-Path $scriptRoot 'copyright-exclusions.ps1'
$retainedBackgroundRoot = 'F:\医疗\医护资料\runs\20261111-six-account-120-pending7-plan\backgrounds-extra-raw-v2'
$backgroundHistoryPath = 'F:\医疗\_pipeline-state\background-history.json'

foreach ($required in @($registry, $batchRenderer, $finalizer, $pptGuard, $fetcher, $backgroundSelector, $coverInstaller, $landscapeRenderer, $portraitRenderer, $titlePolicy, $copyrightHelper)) {
    if (-not (Test-Path -LiteralPath $required -PathType Leaf)) { throw "ARCHIVE_REISSUE_BLOCKED: missing file: $required" }
}
foreach ($requiredDir in @($ParentRunDir, $BusinessRoot) + @($SourceRoots)) {
    if (-not (Test-Path -LiteralPath $requiredDir -PathType Container)) { throw "ARCHIVE_REISSUE_BLOCKED: missing directory: $requiredDir" }
}
. $titlePolicy
. $copyrightHelper
if (-not $CopyrightExclusionCatalog) { $CopyrightExclusionCatalog = Get-DefaultCopyrightExclusionCatalogPath }
$copyrightCatalog = Import-CopyrightExclusionCatalog -Path $CopyrightExclusionCatalog

function Write-JsonFile {
    param([Parameter(Mandatory = $true)]$Value, [Parameter(Mandatory = $true)][string]$Path, [int]$Depth = 12)
    $parent = Split-Path -Parent $Path
    if ($parent) { New-Item -ItemType Directory -Path $parent -Force | Out-Null }
    $Value | ConvertTo-Json -Depth $Depth | Set-Content -LiteralPath $Path -Encoding utf8NoBOM
}

function Get-ArchiveProjectLeaves {
    param([string]$Root)
    $result = [Collections.Generic.List[object]]::new()
    foreach ($directory in @(Get-ChildItem -LiteralPath $Root -Directory | Sort-Object FullName)) {
        if (@(Get-ChildItem -LiteralPath $directory.FullName -File -Filter '*.png' -ErrorAction SilentlyContinue).Count -gt 0) {
            $result.Add($directory)
            continue
        }
        foreach ($child in @(Get-ChildItem -LiteralPath $directory.FullName -Directory -ErrorAction SilentlyContinue | Sort-Object FullName)) {
            if (@(Get-ChildItem -LiteralPath $child.FullName -File -Filter '*.png' -ErrorAction SilentlyContinue).Count -gt 0) {
                $result.Add($child)
            }
        }
    }
    return @($result)
}

function Invoke-ReissueStatus {
    param([string]$Status, [string]$BackgroundSha256, [string]$OutputPath, [string]$Executor, [string]$Notes)
    $arguments = @('--db', $RegistryDb, 'set-reissue-status', '--reissue-id', $script:reissueId, '--agent-id', $script:agentId, '--claim-token', $script:claimToken, '--status', $Status)
    if ($BackgroundSha256) { $arguments += @('--background-sha256', $BackgroundSha256) }
    if ($OutputPath) { $arguments += @('--output-path', $OutputPath) }
    if ($Executor) { $arguments += @('--executor', $Executor) }
    if ($Notes) { $arguments += @('--notes', $Notes) }
    $output = @(& py $registry @arguments 2>&1)
    if ($LASTEXITCODE -ne 0) { throw "ARCHIVE_REISSUE_REGISTRY_BLOCKED: $($output -join [Environment]::NewLine)" }
}

$parent = (Resolve-Path -LiteralPath $ParentRunDir).Path
$run = [IO.Path]::GetFullPath($RunDir)
New-Item -ItemType Directory -Path $run -Force | Out-Null
$runId = Split-Path -Leaf $run
$agentId = "local-$runId"
$parentSummarySeedPath = Join-Path $parent 'six-account-run.json'
if (-not (Test-Path -LiteralPath $parentSummarySeedPath -PathType Leaf)) { throw "ARCHIVE_REISSUE_BLOCKED: missing parent summary: $parentSummarySeedPath" }
$parentSummarySeed = Get-Content -LiteralPath $parentSummarySeedPath -Raw -Encoding UTF8 | ConvertFrom-Json
$batchSubfolder = ([string]$parentSummarySeed.batch_subfolder).Trim()
if ([string]::IsNullOrWhiteSpace($batchSubfolder) -or [IO.Path]::GetFileName($batchSubfolder) -cne $batchSubfolder) { throw 'ARCHIVE_REISSUE_BLOCKED: parent batch_subfolder is invalid.' }
$accountPendingRoot = Join-Path (Join-Path ([IO.Path]::GetFullPath($BusinessRoot)) '待发布') $Account
$pendingRoot = Join-Path $accountPendingRoot $batchSubfolder
$archiveRoot = Join-Path (Join-Path ([IO.Path]::GetFullPath($BusinessRoot)) '归档') $Account
if (-not (Test-Path -LiteralPath $pendingRoot -PathType Container)) { throw "ARCHIVE_REISSUE_BLOCKED: pending root not found: $pendingRoot" }
if (-not (Test-Path -LiteralPath $archiveRoot -PathType Container)) { throw "ARCHIVE_REISSUE_BLOCKED: archive root not found: $archiveRoot" }

$currentProjects = @(Get-ChildItem -LiteralPath $pendingRoot -Directory)
if ($currentProjects.Count -ge $TargetProjectCount) {
    $summary = [ordered]@{
        schema = 'medical-ppt-archive-reissue-run-v1'; status = 'INSTALLED'; batch_id = $runId
        account_count = 1; failed_accounts = 0; project_count = 0
        accounts = @([ordered]@{ account_id = $Account; status = 'INSTALLED'; project_count = 0; collage_count = 0; cover_count = 0; no_cover_count = 0; output_root = $run })
        detail = "Pending root already contains $($currentProjects.Count) projects."
    }
    Write-JsonFile $summary (Join-Path $run 'six-account-run.json')
    Write-JsonFile ([ordered]@{ status='ALREADY_COMPLETE'; pending_projects=$currentProjects.Count; target=$TargetProjectCount }) (Join-Path $run 'archive-reissue-result.json')
    [ordered]@{ status='ALREADY_COMPLETE'; pending_projects=$currentProjects.Count; target=$TargetProjectCount } | ConvertTo-Json -Compress
    return
}
if ($currentProjects.Count -ne ($TargetProjectCount - 1)) {
    throw "ARCHIVE_REISSUE_BLOCKED: expected $($TargetProjectCount - 1) existing projects before one-slot reissue, found $($currentProjects.Count)."
}

$accountContextPath = Join-Path $run 'account-context.json'
$reissueContextPath = Join-Path $run 'archive-reissue-context.json'
$initOutput = @(& py $registry --db $RegistryDb init 2>&1)
if ($LASTEXITCODE -ne 0) { throw "ARCHIVE_REISSUE_REGISTRY_BLOCKED: $($initOutput -join [Environment]::NewLine)" }
$contextOutput = @(& py $registry --db $RegistryDb context --account-id $Account --output $accountContextPath 2>&1)
if ($LASTEXITCODE -ne 0) { throw "ARCHIVE_REISSUE_REGISTRY_BLOCKED: $($contextOutput -join [Environment]::NewLine)" }
$reissueContextOutput = @(& py $registry --db $RegistryDb reissue-context --account-id $Account --output $reissueContextPath 2>&1)
if ($LASTEXITCODE -ne 0) { throw "ARCHIVE_REISSUE_REGISTRY_BLOCKED: $($reissueContextOutput -join [Environment]::NewLine)" }
$accountContext = Get-Content -LiteralPath $accountContextPath -Raw -Encoding UTF8 | ConvertFrom-Json
$reissueContext = Get-Content -LiteralPath $reissueContextPath -Raw -Encoding UTF8 | ConvertFrom-Json
$activeHashes = @{}
foreach ($assignment in @($accountContext.assignments | Where-Object { [string]$_.status -in @('CLAIMED','PROCESSING') })) {
    $activeHashes[([string]$assignment.source_sha256).ToUpperInvariant()] = $true
}
$completedReissueCounts = @{}
foreach ($row in @($reissueContext.reissues | Where-Object { [string]$_.status -ne 'RELEASED' })) {
    $key = ([string]$row.source_sha256).ToUpperInvariant()
    $completedReissueCounts[$key] = 1 + $(if ($completedReissueCounts.ContainsKey($key)) { [int]$completedReissueCounts[$key] } else { 0 })
}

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

$existingBusinessNames = @{}
foreach ($stateRoot in @($accountPendingRoot, $archiveRoot)) {
    foreach ($directory in @(Get-ChildItem -LiteralPath $stateRoot -Directory -Recurse -ErrorAction SilentlyContinue)) {
        $existingBusinessNames[$directory.Name.ToLowerInvariant()] = $true
    }
}

$cutoff = (Get-Date).AddDays(-$MinArchiveAgeDays)
$candidateAudit = [Collections.Generic.List[object]]::new()
$selected = $null
foreach ($archiveProject in @(Get-ArchiveProjectLeaves $archiveRoot | Sort-Object LastWriteTime, FullName)) {
    $reason = $null
    if ($archiveProject.LastWriteTime -gt $cutoff) { continue }
    if ($archiveProject.Name -match '标题修复前|阈值补丁前|双拼_归档|测试|备份') {
        $candidateAudit.Add([pscustomobject]@{ archive=$archiveProject.FullName; status='SKIP'; reason='TECHNICAL_BACKUP' })
        continue
    }
    $baseTitle = ($archiveProject.Name -replace '_(双拼_)?归档_\d{8}$','' -replace '_标题修复前_\d{8}$','' -replace '_双拼阈值补丁前_\d{8}$','').Trim()
    $copyrightMatch = Find-CopyrightExclusionMatch -Value $baseTitle -Catalog $copyrightCatalog
    if ($null -ne $copyrightMatch) {
        $candidateAudit.Add([pscustomobject]@{ archive=$archiveProject.FullName; status='SKIP'; reason='COPYRIGHT_EXCLUDED'; matched_titles=@($copyrightMatch.matched_titles); match_type=$copyrightMatch.match_type })
        continue
    }
    $topicKey = Get-ArchiveReissueTopicKey $baseTitle
    $recentMatch = @($recentTopics | Where-Object { Test-ArchiveReissueTopicOverlap $topicKey ([string]$_.topic_key) } | Select-Object -First 1)
    if ($recentMatch.Count -gt 0) {
        $candidateAudit.Add([pscustomobject]@{ archive=$archiveProject.FullName; status='SKIP'; reason='RECENT_TOPIC_COOLDOWN'; topic_key=$topicKey; matched_title=[string]$recentMatch[0].title; matched_record_type=[string]$recentMatch[0].record_type; matched_updated_at=[string]$recentMatch[0].updated_at })
        continue
    }
    $stemKey = $baseTitle.ToLowerInvariant()
    if (-not $sourceByStem.ContainsKey($stemKey) -or $sourceByStem[$stemKey].Count -ne 1) {
        $candidateAudit.Add([pscustomobject]@{ archive=$archiveProject.FullName; status='SKIP'; reason='SOURCE_NOT_UNIQUE'; source_matches=$(if($sourceByStem.ContainsKey($stemKey)){$sourceByStem[$stemKey].Count}else{0}) })
        continue
    }
    $sourcePath = [string]$sourceByStem[$stemKey][0]
    $sourceHash = (Get-FileHash -LiteralPath $sourcePath -Algorithm SHA256).Hash.ToUpperInvariant()
    if ($activeHashes.ContainsKey($sourceHash)) {
        $candidateAudit.Add([pscustomobject]@{ archive=$archiveProject.FullName; status='SKIP'; reason='SOURCE_ACTIVE'; sha256=$sourceHash })
        continue
    }
    if ($completedReissueCounts.ContainsKey($sourceHash) -and [int]$completedReissueCounts[$sourceHash] -ge $MaxReissuesPerSource) {
        $candidateAudit.Add([pscustomobject]@{ archive=$archiveProject.FullName; status='SKIP'; reason='REISSUE_LIMIT'; sha256=$sourceHash })
        continue
    }
    $titlePlan = New-ArchiveReissueTitlePlan $baseTitle
    if ($null -eq $titlePlan) {
        $candidateAudit.Add([pscustomobject]@{ archive=$archiveProject.FullName; status='SKIP'; reason='TITLE_POLICY_NO_SAFE_VARIANT'; sha256=$sourceHash })
        continue
    }
    $creativeTitle = [string]$titlePlan.display_title
    $projectName = $creativeTitle
    if ($existingBusinessNames.ContainsKey($projectName.ToLowerInvariant())) {
        $projectName = "${creativeTitle}新编"
    }
    if ($existingBusinessNames.ContainsKey($projectName.ToLowerInvariant())) {
        $projectName = "${creativeTitle}再编"
    }
    if ($existingBusinessNames.ContainsKey($projectName.ToLowerInvariant()) -or $projectName.IndexOfAny([IO.Path]::GetInvalidFileNameChars()) -ge 0) {
        $candidateAudit.Add([pscustomobject]@{ archive=$archiveProject.FullName; status='SKIP'; reason='PROJECT_NAME_COLLISION'; sha256=$sourceHash })
        continue
    }
    $selected = [pscustomobject]@{
        source_project_name = $baseTitle
        source_archive_path = $archiveProject.FullName
        archive_last_write = $archiveProject.LastWriteTime.ToString('o')
        archive_age_days = [math]::Floor(((Get-Date) - $archiveProject.LastWriteTime).TotalDays)
        source_path = $sourcePath
        source_name = [IO.Path]::GetFileName($sourcePath)
        source_sha256 = $sourceHash
        source_bytes = (Get-Item -LiteralPath $sourcePath).Length
        display_title = $creativeTitle
        cover_short_title = [string]$titlePlan.cover_short_title
        title_policy = [string]$titlePlan.policy
        short_title_policy = [string]$titlePlan.short_title_policy
        topic_key = $topicKey
        project_name = $projectName
        issue_no = $TargetProjectCount
    }
    $candidateAudit.Add([pscustomobject]@{ archive=$archiveProject.FullName; status='SELECTED'; reason='OLDEST_ELIGIBLE'; sha256=$sourceHash; project_name=$projectName })
    break
}
if ($null -eq $selected) {
    Write-JsonFile ([ordered]@{ status='ARCHIVE_REISSUE_POOL_EXHAUSTED'; min_archive_age_days=$MinArchiveAgeDays; recent_topic_cooldown_days=$RecentTopicCooldownDays; candidates=@($candidateAudit) }) (Join-Path $run 'archive-reissue-selection.json')
    throw 'ARCHIVE_REISSUE_POOL_EXHAUSTED: no old archive project passed source, title, activity, reissue-limit, and recent-topic checks.'
}
Write-JsonFile ([ordered]@{ status='SELECTED'; policy='oldest-first-cross-root-expanded-title-v3-topic-cooldown'; min_archive_age_days=$MinArchiveAgeDays; recent_topic_cooldown_days=$RecentTopicCooldownDays; recent_topic_record_count=$recentTopics.Count; source_roots=@($SourceRoots); selected=$selected; candidates=@($candidateAudit) }) (Join-Path $run 'archive-reissue-selection.json')

$claimPath = Join-Path $run 'archive-reissue-claim.json'
$claimOutput = @(& py $registry --db $RegistryDb claim-reissue --account-id $Account --sha256 $selected.source_sha256 --source-path $selected.source_path --source-project-name $selected.source_project_name --source-archive-path $selected.source_archive_path --display-title $selected.display_title --project-name $selected.project_name --agent-id $agentId --run-id $runId --max-reissues $MaxReissuesPerSource --allow-retry --output $claimPath 2>&1)
if ($LASTEXITCODE -ne 0) { throw "ARCHIVE_REISSUE_REGISTRY_BLOCKED: $($claimOutput -join [Environment]::NewLine)" }
$claim = Get-Content -LiteralPath $claimPath -Raw -Encoding UTF8 | ConvertFrom-Json
$reissueId = [string]$claim.reissue.reissue_id
$claimToken = [string]$claim.claim_token

try {
    Invoke-ReissueStatus -Status PROCESSING -Notes "归档满30天后按最老优先策略再制；同账号近${RecentTopicCooldownDays}天同题冷却；原PPT和原归档保持不变。"

    $snapshotDir = Join-Path $run 'input-snapshot'
    New-Item -ItemType Directory -Path $snapshotDir -Force | Out-Null
    $snapshotPath = Join-Path $snapshotDir ($selected.project_name + '.pptx')
    Copy-Item -LiteralPath $selected.source_path -Destination $snapshotPath
    if ((Get-FileHash -LiteralPath $snapshotPath -Algorithm SHA256).Hash -ne $selected.source_sha256) { throw 'ARCHIVE_REISSUE_BLOCKED: snapshot hash mismatch.' }
    [IO.File]::SetAttributes($snapshotPath, [IO.FileAttributes]::ReadOnly)
    $inputManifestPath = Join-Path $run 'input-manifest.json'
    Write-JsonFile ([ordered]@{
        status='INPUT_READY'; mode='archive_reissue'; count=1
        files=@([ordered]@{ name=$selected.source_name; path=$selected.source_path; bytes=$selected.source_bytes; sha256=$selected.source_sha256; snapshot=$snapshotPath; stable_order=1 })
    }) $inputManifestPath

    $rawBackgroundDir = Join-Path $run 'backgrounds-raw'
    $backgroundDir = Join-Path $run 'backgrounds'
    New-Item -ItemType Directory -Path $rawBackgroundDir -Force | Out-Null
    $usedOriginalUrls = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    $usedSourcePages = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    if (Test-Path -LiteralPath $backgroundHistoryPath -PathType Leaf) {
        $history = Get-Content -LiteralPath $backgroundHistoryPath -Raw -Encoding UTF8 | ConvertFrom-Json
        foreach ($task in @($history.tasks)) {
            foreach ($background in @($task.first_background, $task.last_background)) {
                if ($background.original_file_url) { [void]$usedOriginalUrls.Add([string]$background.original_file_url) }
                if ($background.source_page) { [void]$usedSourcePages.Add([string]$background.source_page) }
            }
        }
    }
    foreach ($manifestFile in @(Get-ChildItem -LiteralPath (Join-Path $workspaceRoot 'runs') -Recurse -File -Filter 'background-sources.json' -ErrorAction SilentlyContinue)) {
        try {
            $payload = Get-Content -LiteralPath $manifestFile.FullName -Raw -Encoding UTF8 | ConvertFrom-Json
            foreach ($background in @($payload.backgrounds)) {
                if ($background.original_file_url) { [void]$usedOriginalUrls.Add([string]$background.original_file_url) }
                if ($background.source_page) { [void]$usedSourcePages.Add([string]$background.source_page) }
            }
        } catch { }
    }
    $excludeIndex = 0
    foreach ($url in $usedOriginalUrls) {
        $excludeIndex++
        Write-JsonFile ([ordered]@{ original_file_url=$url }) (Join-Path $rawBackgroundDir ('exclude_{0:D4}.license.json' -f $excludeIndex)) 3
    }
    $fetchOutput = @(& $fetcher -OutputDir $rawBackgroundDir -Count 3 -MaxAttempts 36 2>&1)
    if ($LASTEXITCODE -ne 0) { throw "BACKGROUND_FETCH_INCOMPLETE: $($fetchOutput -join [Environment]::NewLine)" }
    $selectOutput = @(& py $backgroundSelector $rawBackgroundDir --output $backgroundDir --count 1 --require-license 2>&1)
    if ($LASTEXITCODE -ne 0) { throw "BACKGROUND_FETCH_INCOMPLETE: $($selectOutput -join [Environment]::NewLine)" }
    $backgroundManifestPath = Join-Path $backgroundDir 'background-sources.json'
    $backgroundManifest = Get-Content -LiteralPath $backgroundManifestPath -Raw -Encoding UTF8 | ConvertFrom-Json
    $selectedBackground = @($backgroundManifest.backgrounds)[0]
    if ($null -eq $selectedBackground) { throw 'BACKGROUND_FETCH_INCOMPLETE: no selected background.' }
    if ($usedSourcePages.Contains([string]$selectedBackground.source_page) -or $usedOriginalUrls.Contains([string]$selectedBackground.original_file_url)) {
        throw 'BACKGROUND_FETCH_REQUIRED: selected reissue background was already used by an earlier task.'
    }
    $backgroundPath = Join-Path $backgroundDir ([string]$selectedBackground.filename)
    $backgroundSha = (Get-FileHash -LiteralPath $backgroundPath -Algorithm SHA256).Hash

    $titleOverridesPath = Join-Path $run 'title-overrides.json'
    Write-JsonFile ([ordered]@{ schema='medical-ppt-title-overrides-v1'; items=@([ordered]@{ source_sha256=$selected.source_sha256; title=$selected.display_title; provenance='archive_reissue_deterministic_template' }) }) $titleOverridesPath
    $collageRoot = Join-Path $run 'collages'
    $renderOutput = & $batchRenderer -InputDir $snapshotDir -BackgroundDir $backgroundDir -OutputRoot $collageRoot -TaskId "$runId-$Account" -AccountId $Account -TitleOverridesPath $titleOverridesPath -EnvironmentValidated -PerPptTimeoutSeconds $PerPptTimeoutSeconds -CompactOutput
    if ([string]$renderOutput.status -ne 'TECHNICAL_READY') { throw "ARCHIVE_REISSUE_RENDER_FAILED: $($renderOutput | ConvertTo-Json -Depth 8)" }
    $assignmentPath = Join-Path $collageRoot 'background-assignments.json'
    $assignments = Get-Content -LiteralPath $assignmentPath -Raw -Encoding UTF8 | ConvertFrom-Json
    $assignment = @($assignments.assignments)[0]
    if ([string]$assignment.status -ne 'TECHNICAL_READY') { throw "ARCHIVE_REISSUE_RENDER_FAILED: $($assignment.error)" }
    $localRunPath = Join-Path ([string]$assignment.output) 'local-run.json'
    $localRun = Get-Content -LiteralPath $localRunPath -Raw -Encoding UTF8 | ConvertFrom-Json
    if ([string]$localRun.title_base -cne [string]$selected.display_title -or -not [bool]$localRun.title_override_applied) {
        throw 'ARCHIVE_REISSUE_TITLE_QA_FAILED: collage title override was not applied.'
    }
    $expectedCollages = @($localRun.outputs).Count

    $coverRenderManifestPath = Join-Path $run 'cover-render-manifest.json'
    $coverFilename = '{0:D2}_成品封面.png' -f $TargetProjectCount
    $renderItem = [ordered]@{ title=$selected.display_title; short_title=$selected.cover_short_title; issue_no=$TargetProjectCount; template='auto'; filename=$coverFilename }
    Write-JsonFile ([ordered]@{ mode='avatar_cover_rotation_v1'; items=@($renderItem) }) $coverRenderManifestPath
    $landscapeCoverDir = Join-Path $run 'covers'
    $portraitCoverDir = Join-Path $run 'covers-portrait'
    $landscapeOutput = @(& python $landscapeRenderer $coverRenderManifestPath --out-dir $landscapeCoverDir 2>&1)
    if ($LASTEXITCODE -ne 0) { throw "COVER_BUILD_REVIEW: $($landscapeOutput -join [Environment]::NewLine)" }
    $portraitOutput = @(& python $portraitRenderer $coverRenderManifestPath --out-dir $portraitCoverDir 2>&1)
    if ($LASTEXITCODE -ne 0) { throw "COVER_BUILD_REVIEW: $($portraitOutput -join [Environment]::NewLine)" }
    $expectedTemplate = @('guide','case','scene')[($TargetProjectCount - 1) % 3]
    $coverAuditRows = [Collections.Generic.List[object]]::new()
    foreach ($variant in @(
        [pscustomobject]@{name='landscape'; dir=$landscapeCoverDir; width=1200; height=510},
        [pscustomobject]@{name='portrait'; dir=$portraitCoverDir; width=1200; height=1600}
    )) {
        $coverPath = Join-Path $variant.dir $coverFilename
        $layoutPath = [IO.Path]::ChangeExtension($coverPath, '.layout.json')
        if (-not (Test-Path -LiteralPath $coverPath -PathType Leaf) -or -not (Test-Path -LiteralPath $layoutPath -PathType Leaf)) { throw "COVER_BUILD_REVIEW: missing $($variant.name) cover or layout." }
        $layout = Get-Content -LiteralPath $layoutPath -Raw -Encoding UTF8 | ConvertFrom-Json
        Add-Type -AssemblyName System.Drawing
        $image = [Drawing.Image]::FromFile($coverPath)
        try { $dimensionsPass = $image.Width -eq $variant.width -and $image.Height -eq $variant.height } finally { $image.Dispose() }
        if ([string]$layout.status -ne 'PASS' -or [string]$layout.template -cne $expectedTemplate -or [string]$layout.template_selection -cne 'auto_by_issue' -or -not $dimensionsPass) {
            throw "COVER_BUILD_REVIEW: $($variant.name) layout, rotation, or dimensions failed."
        }
        $coverAuditRows.Add([pscustomobject]@{ variant=$variant.name; path=$coverPath; layout=$layoutPath; template=$layout.template; dimensions="$($variant.width)x$($variant.height)"; sha256=(Get-FileHash -LiteralPath $coverPath -Algorithm SHA256).Hash; status='PASS' })
    }
    $coverAuditPath = Join-Path $run 'avatar-cover-rotation-audit.json'
    Write-JsonFile ([ordered]@{ status='PASS'; issue_no=$TargetProjectCount; expected_template=$expectedTemplate; rows=@($coverAuditRows) }) $coverAuditPath

    Invoke-ReissueStatus -Status TECHNICAL_READY -BackgroundSha256 $backgroundSha -OutputPath $run -Executor 'photocraft-local-auto-route-v1' -Notes '归档再制拼图、创新标题和横竖双封面技术检查通过。'
    & $pptGuard -InputManifest $inputManifestPath -RunRoot $run -CompactOutput | Out-Null

    $finalizeArguments = @{
        RunRoot=$run; OutputsRoot=$collageRoot; AssignmentsPath=$assignmentPath
        PendingRoot=$pendingRoot; SourceRoot=$run; MarkerLabel="$runId-$Account"
    }
    if (-not $Apply) { $finalizeArguments.ValidateOnly = $true }
    $finalizeResult = & $finalizer @finalizeArguments
    if ($Apply) {
        $projectDir = Join-Path $pendingRoot $selected.project_name
        if (-not (Test-Path -LiteralPath $projectDir -PathType Container)) { throw 'ARCHIVE_REISSUE_INSTALL_FAILED: project directory was not created.' }
        $landscapeInstallManifest = Join-Path $run 'cover-landscape-install-manifest.json'
        $portraitInstallManifest = Join-Path $run 'cover-portrait-install-manifest.json'
        $installBase = [ordered]@{
            project_name=$selected.project_name; display_title=$selected.display_title; source_ppt=$snapshotPath
            business_state='pending'; expected_collage_count=$expectedCollages
        }
        $landscapeItem = [ordered]@{}; foreach($key in $installBase.Keys){$landscapeItem[$key]=$installBase[$key]}; $landscapeItem.cover_path=(Join-Path $landscapeCoverDir $coverFilename)
        $portraitItem = [ordered]@{}; foreach($key in $installBase.Keys){$portraitItem[$key]=$installBase[$key]}; $portraitItem.cover_path=(Join-Path $portraitCoverDir $coverFilename)
        Write-JsonFile ([ordered]@{ items=@($landscapeItem) }) $landscapeInstallManifest
        Write-JsonFile ([ordered]@{ items=@($portraitItem) }) $portraitInstallManifest
        & $coverInstaller -ManifestPath $landscapeInstallManifest -BusinessRoot $BusinessRoot -Account $Account -PendingRootOverride $pendingRoot -RunDir $run -ReportPath (Join-Path $run 'cover-landscape-install-qa.json') -CoverWidth 1200 -CoverHeight 510 -Apply | Out-Null
        & $coverInstaller -ManifestPath $portraitInstallManifest -BusinessRoot $BusinessRoot -Account $Account -PendingRootOverride $pendingRoot -RunDir $run -ReportPath (Join-Path $run 'cover-portrait-install-qa.json') -OutputName '成品竖版封面图.png' -CoverWidth 1200 -CoverHeight 1600 -Apply | Out-Null
        $landscapeInstalled = Join-Path $projectDir '成品封面图.png'
        $portraitInstalled = Join-Path $projectDir '成品竖版封面图.png'
        if ((Get-FileHash -LiteralPath $landscapeInstalled -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath (Join-Path $landscapeCoverDir $coverFilename) -Algorithm SHA256).Hash) { throw 'COVER_INSTALL_REVIEW: landscape hash mismatch.' }
        if ((Get-FileHash -LiteralPath $portraitInstalled -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath (Join-Path $portraitCoverDir $coverFilename) -Algorithm SHA256).Hash) { throw 'COVER_INSTALL_REVIEW: portrait hash mismatch.' }
        if (@(Get-ChildItem -LiteralPath $projectDir -File -Filter '拼图_*.png').Count -ne $expectedCollages) { throw 'ARCHIVE_REISSUE_INSTALL_FAILED: collage count mismatch.' }
        Invoke-ReissueStatus -Status INSTALLED -BackgroundSha256 $backgroundSha -OutputPath $projectDir -Executor 'photocraft-local-auto-route-v1' -Notes '归档再制项目已入库；原归档未移动，原PPT未修改。'
    }

    $pendingProjects = @(Get-ChildItem -LiteralPath $pendingRoot -Directory)
    if ($Apply -and $pendingProjects.Count -ne $TargetProjectCount) { throw "ARCHIVE_REISSUE_INSTALL_FAILED: expected $TargetProjectCount pending projects, found $($pendingProjects.Count)." }
    $collageCount = @(Get-ChildItem -LiteralPath $pendingRoot -Recurse -File -Filter '拼图_*.png').Count
    $coverProjectCount = @($pendingProjects | Where-Object { Test-Path -LiteralPath (Join-Path $_.FullName '成品封面图.png') -PathType Leaf }).Count
    $portraitCoverProjectCount = @($pendingProjects | Where-Object { Test-Path -LiteralPath (Join-Path $_.FullName '成品竖版封面图.png') -PathType Leaf }).Count
    $noCoverCount = $pendingProjects.Count - $coverProjectCount
    $result = [ordered]@{
        schema='medical-ppt-archive-reissue-result-v1'; status=$(if($Apply){'INSTALLED'}else{'TECHNICAL_READY'})
        reissue_id=$reissueId; account_id=$Account; source_project=$selected.source_project_name; source_archive=$selected.source_archive_path
        source_ppt=$selected.source_path; source_sha256=$selected.source_sha256; archive_age_days=$selected.archive_age_days
        project_name=$selected.project_name; display_title=$selected.display_title; cover_short_title=$selected.cover_short_title; title_policy=$selected.title_policy; short_title_policy=$selected.short_title_policy; background=$backgroundPath; background_sha256=$backgroundSha
        background_source_page=[string]$selectedBackground.source_page; collage_count=$expectedCollages
        landscape_cover=(Join-Path $landscapeCoverDir $coverFilename); portrait_cover=(Join-Path $portraitCoverDir $coverFilename)
        pending_path=$(if($Apply){Join-Path $pendingRoot $selected.project_name}else{$null}); original_archive_unchanged=$true; original_ppt_unchanged=$true
    }
    Write-JsonFile $result (Join-Path $run 'archive-reissue-result.json') 14

    $runSummary = [ordered]@{
        schema='medical-ppt-six-account-run-v1'; status=$result.status; batch_id=$runId; batch_date=(Get-Date -Format 'yyyy-MM-dd')
        account_count=1; failed_accounts=0; accounts_needing_intervention=0; project_count=1; planned_project_count=1; isolated_project_count=0
        collage_count=$expectedCollages; cover_count=1; no_cover_count=0; apply=[bool]$Apply
        accounts=@([ordered]@{ account_id=$Account; status=$result.status; project_count=1; planned_project_count=1; failed_project_count=0; collage_count=$expectedCollages; cover_count=1; portrait_cover_count=1; no_cover_count=0; output_root=$run; error=$null; failed_projects=@() })
        cover_account_theme_status='PASS'; archive_reissue=$result
    }
    Write-JsonFile $runSummary (Join-Path $run 'six-account-run.json') 16

    if ($Apply) {
        $parentSummaryPath = Join-Path $parent 'six-account-run.json'
        $parentSummary = Get-Content -LiteralPath $parentSummaryPath -Raw -Encoding UTF8 | ConvertFrom-Json
        $parentAccount = @($parentSummary.accounts | Where-Object { [string]$_.account_id -eq $Account } | Select-Object -First 1)[0]
        $oldFailures = @($parentAccount.failed_projects)
        $remainingFailures = [Collections.Generic.List[object]]::new()
        $removedOneTimeout = $false
        foreach ($failure in $oldFailures) {
            if (-not $removedOneTimeout -and [string]$failure.error -match 'per-PPT timeout after \d+ seconds') {
                $removedOneTimeout = $true
                continue
            }
            $remainingFailures.Add($failure)
        }
        $parentAccount.project_count=$pendingProjects.Count; $parentAccount.failed_project_count=$remainingFailures.Count
        $parentAccount.collage_count=$collageCount; $parentAccount.cover_count=$coverProjectCount; $parentAccount.no_cover_count=$noCoverCount
        $parentAccount.status=$(if($remainingFailures.Count -eq 0){'INSTALLED'}else{'PARTIAL_INSTALLED'})
        $parentAccount.error=$(if($remainingFailures.Count -eq 0){$null}else{"PARTIAL_LOCAL_FALLBACK: $($remainingFailures.Count) project(s) remain isolated."})
        $parentAccount.failed_projects=@($remainingFailures)
        $parentAccount | Add-Member -NotePropertyName portrait_cover_count -NotePropertyValue $portraitCoverProjectCount -Force
        $parentAccount | Add-Member -NotePropertyName archive_reissue -NotePropertyValue $result -Force
        $parentSummary.project_count=($parentSummary.accounts.project_count | Measure-Object -Sum).Sum
        $parentSummary.isolated_project_count=($parentSummary.accounts.failed_project_count | Measure-Object -Sum).Sum
        $parentSummary.collage_count=($parentSummary.accounts.collage_count | Measure-Object -Sum).Sum
        $parentSummary.cover_count=($parentSummary.accounts.cover_count | Measure-Object -Sum).Sum
        $parentSummary.no_cover_count=($parentSummary.accounts.no_cover_count | Measure-Object -Sum).Sum
        $parentSummary.failed_accounts=@($parentSummary.accounts | Where-Object status -ne 'INSTALLED').Count
        $parentSummary.accounts_needing_intervention=$parentSummary.failed_accounts
        $parentSummary.status=$(if([int]$parentSummary.failed_accounts -eq 0){'INSTALLED'}else{'REVIEW'})
        $parentSummary.cover_account_theme_status=$(if([int]$parentSummary.failed_accounts -eq 0){'PASS'}else{'PARTIAL_OR_REVIEW'})
        $parentSummary | Add-Member -NotePropertyName archive_reissue -NotePropertyValue $result -Force
        $temporaryParentSummary = "$parentSummaryPath.tmp-$PID"
        $parentSummary | ConvertTo-Json -Depth 18 | Set-Content -LiteralPath $temporaryParentSummary -Encoding utf8NoBOM
        Move-Item -LiteralPath $temporaryParentSummary -Destination $parentSummaryPath -Force
    }
    [ordered]@{ status=$result.status; reissue_id=$reissueId; project=$selected.project_name; pending_projects=$pendingProjects.Count; report=(Join-Path $run 'archive-reissue-result.json') } | ConvertTo-Json -Compress
}
catch {
    if ($reissueId -and $claimToken) {
        try { Invoke-ReissueStatus -Status REVIEW -OutputPath $run -Notes "归档再制需要审核：$($_.Exception.Message)" } catch { }
    }
    throw
}
