param(
    [Parameter(Mandatory = $true)] [string]$PlanPath,
    [Parameter(Mandatory = $true)] [string]$BackgroundDir,
    [string]$RunRoot = 'F:\医疗\医护资料\runs',
    [string]$BusinessRoot = 'F:\医疗\医疗拼图',
    [string]$AgentId = 'codex-root',
    [string]$RegistryDb = 'F:\医疗\_pipeline-state\account-material-registry.sqlite3',
    [string]$BackgroundHistoryPath = 'F:\医疗\_pipeline-state\background-history.json',
    [string]$CopyrightExclusionCatalog,
    [switch]$PreflightOnly,
    [switch]$Apply,
    [switch]$AllowRetry,
    [switch]$RetryFailedOnly,
    [switch]$EnvironmentValidated = $true,
    [string]$PhotoCraftCli,
    # The standard bound protects the batch from a hung Office COM call.
    # A caller may use the bounded recovery value only with -RetryFailedOnly
    # after a recorded isolated timeout; verified projects remain skipped.
    [ValidateRange(60, 3600)] [int]$PerPptTimeoutSeconds = 600
)

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Drawing

$scriptRoot = Split-Path -Parent $MyInvocation.MyCommand.Path
$skillRoot = Split-Path -Parent $scriptRoot
$workspaceRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $skillRoot))
$profilesPath = Join-Path $skillRoot 'assets\account-profiles\six-accounts-v1.json'
$registryScript = Join-Path $scriptRoot 'account-material-registry.py'
$batchRunner = Join-Path $scriptRoot 'run-photocraft-batch.ps1'
$coverBuilder = Join-Path $scriptRoot 'build_medical_covers.py'
$medicalLandscapeCoverBuilder = Join-Path $scriptRoot 'build_medical_landscape_covers.py'
$avatarCoverBuilder = Join-Path $workspaceRoot 'scripts\build_avatar_covers.py'
$avatarLandscapeCoverBuilder = Join-Path $workspaceRoot 'scripts\build_avatar_landscape_covers.py'
$dramaticCoverBuilder = Join-Path $workspaceRoot 'scripts\build_dramatic_story_covers.py'
$finalizer = Join-Path $scriptRoot 'finalize-technical-run.ps1'
$coverInstaller = Join-Path $scriptRoot 'install-cover-batch.ps1'
$reconciler = Join-Path $scriptRoot 'reconcile-pending-archive.ps1'
$pptGuard = Join-Path $scriptRoot 'assert-no-generated-ppt.ps1'
$coverAccountThemeAuditor = Join-Path $scriptRoot 'audit-cover-account-theme.py'
$copyrightHelper = Join-Path $scriptRoot 'copyright-exclusions.ps1'

function Write-JsonFile {
    param([Parameter(Mandatory = $true)]$Value, [Parameter(Mandatory = $true)][string]$Path, [int]$Depth = 12)
    $parent = Split-Path -Parent $Path
    if ($parent) { New-Item -ItemType Directory -Force -Path $parent | Out-Null }
    $Value | ConvertTo-Json -Depth $Depth | Set-Content -LiteralPath $Path -Encoding utf8NoBOM
}

function Resolve-RelativePath {
    param([Parameter(Mandatory = $true)][string]$Value, [Parameter(Mandatory = $true)][string]$Base)
    if ([IO.Path]::IsPathRooted($Value)) { return [IO.Path]::GetFullPath($Value) }
    return [IO.Path]::GetFullPath((Join-Path $Base $Value))
}

function Assert-SafeLeaf {
    param([Parameter(Mandatory = $true)][string]$Value, [Parameter(Mandatory = $true)][string]$Label)
    if ([string]::IsNullOrWhiteSpace($Value) -or [IO.Path]::GetFileName($Value) -cne $Value -or $Value -in @('.', '..')) {
        throw "SIX_ACCOUNT_PLAN_BLOCKED: invalid $Label leaf value: $Value"
    }
}

function Get-LocalDateKey {
    param([Parameter(Mandatory = $true)]$Value)
    if ($Value -is [datetime]) {
        return ([datetime]$Value).ToLocalTime().ToString('yyyy-MM-dd')
    }
    if ($Value -is [datetimeoffset]) {
        return ([datetimeoffset]$Value).ToLocalTime().ToString('yyyy-MM-dd')
    }
    $parsed = [datetimeoffset]::MinValue
    if (-not [datetimeoffset]::TryParse([string]$Value, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::RoundtripKind, [ref]$parsed)) {
        throw "REGISTRY_BLOCKED: invalid claimed_at timestamp: $Value"
    }
    return $parsed.ToLocalTime().ToString('yyyy-MM-dd')
}

function Invoke-RegistryCommand {
    param([Parameter(Mandatory = $true)][string[]]$Arguments)
    # Registry context can be very large.  A file handoff prevents console
    # encoding/banner noise from corrupting JSON in unattended pwsh sessions.
    if ($Arguments.Count -gt 0 -and $Arguments[0] -eq 'context') {
        $contextFile = [IO.Path]::GetTempFileName()
        try {
            $output = @(& py $registryScript --db $RegistryDb @Arguments --output $contextFile 2>&1)
            if ($LASTEXITCODE -ne 0) { throw "REGISTRY_BLOCKED: $($output -join [Environment]::NewLine)" }
            return (Get-Content -LiteralPath $contextFile -Raw -Encoding UTF8)
        } finally { Remove-Item -LiteralPath $contextFile -Force -ErrorAction SilentlyContinue }
    }
    $output = @(& py $registryScript --db $RegistryDb @Arguments 2>&1)
    if ($LASTEXITCODE -ne 0) { throw "REGISTRY_BLOCKED: $($output -join [Environment]::NewLine)" }
    return ($output -join [Environment]::NewLine)
}

foreach ($required in @($profilesPath, $registryScript, $batchRunner, $coverBuilder, $medicalLandscapeCoverBuilder, $avatarCoverBuilder, $avatarLandscapeCoverBuilder, $dramaticCoverBuilder, $finalizer, $coverInstaller, $reconciler, $pptGuard, $coverAccountThemeAuditor, $copyrightHelper)) {
    if (-not (Test-Path -LiteralPath $required -PathType Leaf)) { throw "Missing required skill resource: $required" }
}
. $copyrightHelper
if (-not $CopyrightExclusionCatalog) { $CopyrightExclusionCatalog = Get-DefaultCopyrightExclusionCatalogPath }
$copyrightCatalog = Import-CopyrightExclusionCatalog -Path $CopyrightExclusionCatalog
foreach ($requiredDir in @($RunRoot, $BusinessRoot, $BackgroundDir)) {
    if (-not (Test-Path -LiteralPath $requiredDir -PathType Container)) { throw "Required directory does not exist: $requiredDir" }
}

$planResolved = (Resolve-Path -LiteralPath $PlanPath).Path
$planDir = Split-Path -Parent $planResolved
$plan = Get-Content -LiteralPath $planResolved -Raw -Encoding UTF8 | ConvertFrom-Json
$profiles = Get-Content -LiteralPath $profilesPath -Raw -Encoding UTF8 | ConvertFrom-Json
$coverPolicyPath = [IO.Path]::GetFullPath([string]$profiles.theme_policy)
if (-not (Test-Path -LiteralPath $coverPolicyPath -PathType Leaf)) {
    throw "ACCOUNT_PROFILE_BLOCKED: theme policy is missing: $coverPolicyPath"
}

if ([string]$plan.schema -ne 'medical-ppt-six-account-plan-v1') {
    throw "SIX_ACCOUNT_PLAN_BLOCKED: unsupported schema: $($plan.schema)"
}
$batchId = ([string]$plan.batch_id).Trim()
Assert-SafeLeaf -Value $batchId -Label 'batch_id'
$batchSubfolder = if ($plan.PSObject.Properties.Name -contains 'batch_subfolder') { ([string]$plan.batch_subfolder).Trim() } else { '' }
if ($batchSubfolder) { Assert-SafeLeaf -Value $batchSubfolder -Label 'batch_subfolder' }
$batchDate = ([string]$plan.batch_date).Trim()
$parsedBatchDate = [datetime]::MinValue
if (-not [datetime]::TryParseExact($batchDate, 'yyyy-MM-dd', [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::None, [ref]$parsedBatchDate)) {
    throw "SIX_ACCOUNT_PLAN_BLOCKED: batch_date must be yyyy-MM-dd: $batchDate"
}
$todayLocal = (Get-Date).ToString('yyyy-MM-dd')
if ($batchDate -ne $todayLocal) {
    # A batch that starts before midnight may need to resume on the next local
    # date. Permit that only for a failed-only retry of the exact plan already
    # copied into the existing run directory. A new batch still has to use
    # today's date, so this cannot be used to bypass daily deduplication.
    $retryBatchRoot = Join-Path ([IO.Path]::GetFullPath($RunRoot)) $batchId
    $recordedPlan = Join-Path $retryBatchRoot 'batch-plan.json'
    $exactRecordedPlan = $false
    if ($AllowRetry -and $RetryFailedOnly -and (Test-Path -LiteralPath $recordedPlan -PathType Leaf)) {
        $requestedPlanHash = (Get-FileHash -LiteralPath $planResolved -Algorithm SHA256).Hash
        $recordedPlanHash = (Get-FileHash -LiteralPath $recordedPlan -Algorithm SHA256).Hash
        $exactRecordedPlan = $requestedPlanHash -eq $recordedPlanHash
    }
    if (-not $exactRecordedPlan) {
        throw "SIX_ACCOUNT_PLAN_BLOCKED: batch_date must equal the local execution date $todayLocal. A cross-midnight continuation requires -AllowRetry -RetryFailedOnly and the exact recorded plan."
    }
}

$profileRows = @($profiles.accounts)
$configuredAccounts = @($profileRows | ForEach-Object { [string]$_.account_id })
$planAccounts = @($plan.accounts)
$actualAccountIds = @($planAccounts | ForEach-Object { ([string]$_.account_id).Trim() })
if ($actualAccountIds.Count -eq 0) { throw 'SIX_ACCOUNT_PLAN_BLOCKED: plan must contain at least one configured account.' }
if (@($actualAccountIds | Sort-Object -Unique).Count -ne $actualAccountIds.Count) {
    throw 'SIX_ACCOUNT_PLAN_BLOCKED: account IDs must be unique.'
}
$unknownAccounts = @($actualAccountIds | Where-Object { $_ -notin $configuredAccounts })
if ($unknownAccounts.Count) {
    throw "SIX_ACCOUNT_PLAN_BLOCKED: unknown account(s): $($unknownAccounts -join ', '). Configured accounts: $($configuredAccounts -join ', ')"
}
# A plan can deliberately use a strict subset (for example, a five-account
# batch that excludes one account).  Preserve profile order for deterministic
# background allocation and never create output folders for omitted accounts.
$expectedAccounts = @($configuredAccounts | Where-Object { $_ -in $actualAccountIds })

$sourceManifestPath = Resolve-RelativePath -Value ([string]$plan.source_manifest) -Base $planDir
if (-not (Test-Path -LiteralPath $sourceManifestPath -PathType Leaf)) {
    throw "SIX_ACCOUNT_PLAN_BLOCKED: source_manifest does not exist: $sourceManifestPath"
}
$sourceManifest = Get-Content -LiteralPath $sourceManifestPath -Raw -Encoding UTF8 | ConvertFrom-Json
if ([string]$sourceManifest.status -ne 'INPUT_READY') {
    throw "SIX_ACCOUNT_PLAN_BLOCKED: source_manifest status is not INPUT_READY."
}
$sourceHashes = @{}
foreach ($row in @($sourceManifest.files)) {
    $manifestName = if ($row.name) { [string]$row.name } elseif ($row.path) { [IO.Path]::GetFileName([string]$row.path) } else { '' }
    Assert-NotCopyrightExcluded -Value $manifestName -Catalog $copyrightCatalog -Context 'six-account source manifest' | Out-Null
    $hash = ([string]$row.sha256).ToUpperInvariant()
    if ($hash) { $sourceHashes[$hash] = $row }
}

$profileById = @{}
foreach ($profile in $profileRows) {
    $accountId = [string]$profile.account_id
    $profileById[$accountId] = $profile
    $coverRenderer = if ($profile.PSObject.Properties.Name -contains 'cover_renderer') { [string]$profile.cover_renderer } else { 'medical_points_v1' }
    if ($coverRenderer -in @('avatar_rotation_v1', 'avatar_landscape_v1', 'avatar_dual_v1')) {
        $profileTemplateRootFields = if ($coverRenderer -eq 'avatar_dual_v1') {
            @('avatar_template_root', 'avatar_template_root_landscape')
        } elseif ($coverRenderer -eq 'avatar_landscape_v1') {
            @('avatar_template_root_landscape')
        } else {
            @('avatar_template_root')
        }
        $rotation = @($profile.avatar_rotation | ForEach-Object { [string]$_ })
        if (($rotation -join ',') -cne 'guide,case,scene') { throw "ACCOUNT_PROFILE_BLOCKED: avatar rotation must be guide,case,scene for ${accountId}" }
        foreach ($profileTemplateRootField in $profileTemplateRootFields) {
            $templateRoot = [IO.Path]::GetFullPath([string]$profile.$profileTemplateRootField)
            if (-not (Test-Path -LiteralPath $templateRoot -PathType Container)) { throw "ACCOUNT_PROFILE_BLOCKED: avatar template root missing for ${accountId}: $templateRoot" }
            foreach ($template in @('guide.png', 'case.png', 'scene.png')) {
                $templatePath = Join-Path $templateRoot $template
                if (-not (Test-Path -LiteralPath $templatePath -PathType Leaf)) { throw "ACCOUNT_PROFILE_BLOCKED: missing avatar template for ${accountId}: $templatePath" }
            }
        }
    } elseif ($coverRenderer -eq 'dramatic_story_v1') {
        $dramaticBackground = [IO.Path]::GetFullPath([string]$profile.dramatic_background)
        if (-not (Test-Path -LiteralPath $dramaticBackground -PathType Leaf)) { throw "ACCOUNT_PROFILE_BLOCKED: dramatic background missing for ${accountId}: $dramaticBackground" }
    } else {
        $coverRoot = [IO.Path]::GetFullPath([string]$profile.cover_root)
        if (-not (Test-Path -LiteralPath $coverRoot -PathType Container)) { throw "ACCOUNT_PROFILE_BLOCKED: cover root missing for ${accountId}: $coverRoot" }
        foreach ($theme in @($profiles.theme_files)) {
            $themePath = Join-Path $coverRoot ([string]$theme)
            if (-not (Test-Path -LiteralPath $themePath -PathType Leaf)) { throw "ACCOUNT_PROFILE_BLOCKED: missing theme for ${accountId}: $themePath" }
        }
    }
    foreach ($stateFolder in @('待发布', '归档')) {
        $accountRoot = Join-Path (Join-Path ([IO.Path]::GetFullPath($BusinessRoot)) $stateFolder) $accountId
        if (-not (Test-Path -LiteralPath $accountRoot -PathType Container)) { throw "ACCOUNT_PROFILE_BLOCKED: business account root missing for ${accountId}: $accountRoot" }
    }
    if ($profile.PSObject.Properties.Name -contains 'avatar' -and $profile.avatar -and -not (Test-Path -LiteralPath ([string]$profile.avatar) -PathType Leaf)) {
        throw "ACCOUNT_PROFILE_BLOCKED: avatar missing for ${accountId}: $($profile.avatar)"
    }
}

$validatedItems = [System.Collections.Generic.List[object]]::new()
$hashesInPlan = @{}
$accountItemCounts = @{}
foreach ($account in $planAccounts) {
    $accountId = ([string]$account.account_id).Trim()
    $items = @($account.items)
    if ($items.Count -eq 0) { throw "SIX_ACCOUNT_PLAN_BLOCKED: $accountId has no items." }
    $accountSourceNames = @($items | ForEach-Object { [IO.Path]::GetFileName(([string]$_.source_ppt).Trim()).ToLowerInvariant() })
    if (@($accountSourceNames | Sort-Object -Unique).Count -ne $accountSourceNames.Count) {
        throw "SIX_ACCOUNT_PLAN_BLOCKED: source filenames must be unique within ${accountId}; snapshots are filename-addressed."
    }
    $accountItemCounts[$accountId] = $items.Count
    $profile = $profileById[$accountId]
    $coverRenderer = if ($profile.PSObject.Properties.Name -contains 'cover_renderer') { [string]$profile.cover_renderer } else { 'medical_points_v1' }
    $coverRoot = [IO.Path]::GetFullPath([string]$profile.cover_root)
    for ($index = 0; $index -lt $items.Count; $index++) {
        $item = $items[$index]
        $sourcePath = Resolve-RelativePath -Value ([string]$item.source_ppt) -Base $planDir
        if (-not (Test-Path -LiteralPath $sourcePath -PathType Leaf)) { throw "SIX_ACCOUNT_PLAN_BLOCKED: source PPT missing: $sourcePath" }
        if ([IO.Path]::GetExtension($sourcePath).ToLowerInvariant() -notin @('.pptx', '.ppt')) { throw "SIX_ACCOUNT_PLAN_BLOCKED: source is not PPT/PPTX: $sourcePath" }
        $hash = (Get-FileHash -LiteralPath $sourcePath -Algorithm SHA256).Hash.ToUpperInvariant()
        if (-not $sourceHashes.ContainsKey($hash)) { throw "SIX_ACCOUNT_PLAN_BLOCKED: source PPT is not declared by source_manifest: $sourcePath" }
        if ($hashesInPlan.ContainsKey($hash)) {
            throw "DAILY_MATERIAL_DUPLICATE: the same source SHA-256 is assigned more than once on $batchDate ($($hashesInPlan[$hash]) and $accountId)."
        }
        $hashesInPlan[$hash] = $accountId

        $projectName = ([string]$item.project_name).Trim()
        Assert-NotCopyrightExcluded -Value $projectName -Catalog $copyrightCatalog -Context 'six-account project_name' | Out-Null
        Assert-NotCopyrightExcluded -Value ([string]$item.display_title) -Catalog $copyrightCatalog -Context 'six-account display_title' | Out-Null
        Assert-SafeLeaf -Value $projectName -Label 'project_name'
        $sourceStem = [IO.Path]::GetFileNameWithoutExtension($sourcePath).TrimEnd()
        if ($projectName -cne $sourceStem) { throw "SIX_ACCOUNT_PLAN_BLOCKED: project_name must exactly equal the source filename stem: '$projectName' != '$sourceStem'" }
        $displayTitle = ([string]$item.display_title).Trim()
        if ([string]::IsNullOrWhiteSpace($displayTitle)) { throw "SIX_ACCOUNT_PLAN_BLOCKED: display_title is required for $accountId/$projectName" }
        $points = @($item.points | ForEach-Object { ([string]$_).Trim() } | Where-Object { $_ })
        # LINT_POINTS_RANGE_3_9: the directory-first selector can legitimately
        # produce 7/8/9 real sections (covers gained 7-9 column layouts), so the
        # range gate must match the selector and the cover builder instead of
        # silently rejecting valid plans.
        if ($points.Count -lt 3 -or $points.Count -gt 9) { throw "SIX_ACCOUNT_PLAN_BLOCKED: points must contain 3-9 items for $accountId/$projectName" }
        $state = ([string]$item.business_state).ToLowerInvariant()
        if ($state -ne 'pending') { throw "SIX_ACCOUNT_PLAN_BLOCKED: six-account production currently accepts business_state=pending only; archive is handled by reconciliation." }
        if ($coverRenderer -in @('avatar_rotation_v1', 'avatar_landscape_v1', 'avatar_dual_v1')) {
            # The legacy plan may still carry cover_theme, but this account no
            # longer validates or consumes it.  Only the three avatar masters
            # declared in the profile can reach the renderer.
            $themeName = ''
            $themePath = ''
        } elseif ($coverRenderer -eq 'dramatic_story_v1') {
            # Dramatic covers use one text-free account master.  All changing
            # words are rendered deterministically from the plan/manifest.
            $themeName = ''
            $themePath = [IO.Path]::GetFullPath([string]$profile.dramatic_background)
        } else {
            $themeName = [IO.Path]::GetFileName(([string]$item.cover_theme).Trim())
            if ($themeName -notin @($profiles.theme_files)) { throw "SIX_ACCOUNT_PLAN_BLOCKED: unsupported cover_theme for $accountId/${projectName}: $themeName" }
            $themePath = Join-Path $coverRoot $themeName
        }
        $coverShortTitle = if ($item.PSObject.Properties.Name -contains 'cover_short_title') { ([string]$item.cover_short_title).Trim() } else { '' }
        $coverStoryLines = @()
        if ($item.PSObject.Properties.Name -contains 'cover_story_lines' -and $null -ne $item.cover_story_lines) {
            $coverStoryLines = @($item.cover_story_lines | ForEach-Object { ([string]$_).Trim() } | Where-Object { $_ })
            if ($coverStoryLines.Count -ne 3) { throw "SIX_ACCOUNT_PLAN_BLOCKED: cover_story_lines must contain exactly three non-empty lines for $accountId/$projectName" }
        }
        $coverStoryTopic = if ($item.PSObject.Properties.Name -contains 'cover_story_topic') { ([string]$item.cover_story_topic).Trim() } else { '' }
        $includeCover = if ($item.PSObject.Properties.Name -contains 'include_cover') { [bool]$item.include_cover } else { $true }

        $validatedItems.Add([pscustomobject]@{
            account_id = $accountId
            order = $index + 1
            source_ppt = $sourcePath
            source_sha256 = $hash
            source_bytes = (Get-Item -LiteralPath $sourcePath).Length
            project_name = $projectName
            display_title = $displayTitle
            points = $points
            cover_theme = $themeName
            cover_background = $themePath
            cover_renderer = $coverRenderer
            cover_short_title = $coverShortTitle
            cover_story_lines = @($coverStoryLines)
            cover_story_topic = $coverStoryTopic
            business_state = $state
            include_cover = $includeCover
        })
    }
}

$coverPlanAuditOutput = @(& py $coverAccountThemeAuditor --profiles $profilesPath --policy $coverPolicyPath --plan $planResolved --compact-summary 2>&1)
if ($LASTEXITCODE -ne 0) {
    throw "COVER_ACCOUNT_THEME_REVIEW: $($coverPlanAuditOutput -join [Environment]::NewLine)"
}
$coverPlanAudit = ($coverPlanAuditOutput | Select-Object -Last 1) | ConvertFrom-Json

# Enforce the user's daily rule across separate batches, not only inside this plan.
$dailyConflicts = [System.Collections.Generic.List[object]]::new()
$priorBackgroundsBySource = @{}
foreach ($accountId in $expectedAccounts) {
    $contextText = Invoke-RegistryCommand -Arguments @('context', '--account-id', $accountId)
    $context = $contextText | ConvertFrom-Json
    foreach ($assignment in @($context.assignments)) {
        $sha = ([string]$assignment.source_sha256).ToUpperInvariant()
        if (-not $hashesInPlan.ContainsKey($sha)) { continue }
        # LINT_SAME_RUN_RESUME_IDEMPOTENT: 本批次自己上一轮写下的 background_sha256
        # 是正在恢复的现场，不是“跨日期旧版本”。把它当成 prior 会强迫同一组换一张
        # 新背景，pool 只有 20 张时会在续跑途中 BACKGROUND_FETCH_REQUIRED 假失败。
        $sameRunRetry = $AllowRetry -and ([string]$assignment.run_id -eq $batchId)
        if ($sameRunRetry) { continue }
        $backgroundMatch = [regex]::Match([string]$assignment.notes, '(?i)(?:^|[;；\s])background_sha256=([A-F0-9]{64})(?:$|[;；\s])')
        if ($backgroundMatch.Success) {
            if (-not $priorBackgroundsBySource.ContainsKey($sha)) {
                $priorBackgroundsBySource[$sha] = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
            }
            [void]$priorBackgroundsBySource[$sha].Add($backgroundMatch.Groups[1].Value.ToUpperInvariant())
        }
        if (-not $assignment.claimed_at) { continue }
        $claimedLocalDate = Get-LocalDateKey -Value $assignment.claimed_at
        $sameRunRetry = $AllowRetry -and ([string]$assignment.run_id -eq $batchId)
        if ($claimedLocalDate -eq $batchDate -and -not $sameRunRetry) {
            $dailyConflicts.Add([pscustomobject]@{ sha256 = $sha; existing_account = $accountId; requested_account = $hashesInPlan[$sha]; run_id = [string]$assignment.run_id })
        }
    }
}
if ($dailyConflicts.Count -gt 0) {
    $detail = @($dailyConflicts | ForEach-Object { "$($_.sha256):$($_.existing_account)->$($_.requested_account)" }) -join '; '
    throw "DAILY_MATERIAL_DUPLICATE: source material was already assigned on ${batchDate}: $detail"
}

$backgroundResolved = (Resolve-Path -LiteralPath $BackgroundDir).Path.TrimEnd('\')
$backgroundManifestPath = Join-Path $backgroundResolved 'background-sources.json'
if (-not (Test-Path -LiteralPath $backgroundManifestPath -PathType Leaf)) { throw "BACKGROUND_SOURCE_REQUIRED: missing $backgroundManifestPath" }
$backgroundManifestObject = Get-Content -LiteralPath $backgroundManifestPath -Raw -Encoding UTF8 | ConvertFrom-Json
$backgroundRows = if ($null -ne $backgroundManifestObject.backgrounds) { @($backgroundManifestObject.backgrounds) } else { @($backgroundManifestObject) }
$backgroundByName = @{}
foreach ($row in $backgroundRows) {
    $name = if ($row.filename) { [IO.Path]::GetFileName([string]$row.filename) } elseif ($row.output) { [IO.Path]::GetFileName([string]$row.output) } else { '' }
    if ($name) { $backgroundByName[$name.ToLowerInvariant()] = $row }
}
$backgroundCandidates = [System.Collections.Generic.List[object]]::new()
foreach ($file in @(Get-ChildItem -LiteralPath $backgroundResolved -File | Where-Object Extension -match '^\.(png|jpg|jpeg)$' | Sort-Object Name)) {
    $key = $file.Name.ToLowerInvariant()
    if (-not $backgroundByName.ContainsKey($key)) { throw "BACKGROUND_SOURCE_REQUIRED: no source record for $($file.Name)" }
    $source = $backgroundByName[$key]
    $sourcePage = [string]$source.source_page
    $sourceAddress = if ($sourcePage) { $sourcePage } elseif ($source.user_provided -and $source.source_address) { [string]$source.source_address } else { '' }
    if (-not $sourceAddress) { throw "BACKGROUND_SOURCE_REQUIRED: no source address for $($file.Name)" }
    $hash = (Get-FileHash -LiteralPath $file.FullName -Algorithm SHA256).Hash.ToUpperInvariant()
    if ($source.prepared_sha256 -and ([string]$source.prepared_sha256).ToUpperInvariant() -ne $hash) { throw "BACKGROUND_SOURCE_REQUIRED: SHA mismatch for $($file.Name)" }
    $backgroundCandidates.Add([pscustomobject]@{ file = $file; sha256 = $hash; source = $source })
}
if (@($backgroundCandidates | Group-Object sha256 | Where-Object Count -gt 1).Count -gt 0) { throw 'BACKGROUND_FETCH_REQUIRED: candidate backgrounds are duplicated by SHA-256.' }
$requiredBackgroundCount = 0
foreach ($accountId in $expectedAccounts) { $requiredBackgroundCount += [int][Math]::Ceiling([int]$accountItemCounts[$accountId] / 5) }
if ($backgroundCandidates.Count -lt $requiredBackgroundCount) { throw "BACKGROUND_FETCH_REQUIRED: six-account batch requires $requiredBackgroundCount unique backgrounds, found $($backgroundCandidates.Count)." }

$orderedBackgrounds = @($backgroundCandidates)
$previousHash = ''
if (Test-Path -LiteralPath $BackgroundHistoryPath -PathType Leaf) {
    $history = Get-Content -LiteralPath $BackgroundHistoryPath -Raw -Encoding UTF8 | ConvertFrom-Json
    $previousHash = ([string]$history.last_task.last_background.sha256).ToUpperInvariant()
    if ($previousHash) {
        $firstDifferent = @($orderedBackgrounds | Where-Object sha256 -ne $previousHash | Select-Object -First 1)
        if ($firstDifferent.Count -eq 0) { throw 'BACKGROUND_FETCH_REQUIRED: no candidate differs from the previous task final background.' }
        $first = $firstDifferent[0]
        $orderedBackgrounds = @($first) + @($orderedBackgrounds | Where-Object sha256 -ne $first.sha256)
    }
}

# Plan the allocation before any rendering. A source reused on another date must not receive a background hash recorded for its earlier account version.
$availableBackgrounds = [System.Collections.Generic.List[object]]::new()
foreach ($candidate in $orderedBackgrounds) { $availableBackgrounds.Add($candidate) }
$plannedBackgrounds = @{}
$selectedBackgrounds = [System.Collections.Generic.List[object]]::new()
$isFirstGlobalBackground = $true
foreach ($accountId in $expectedAccounts) {
    $itemsForAccount = @($validatedItems | Where-Object account_id -eq $accountId | Sort-Object order)
    $groups = [int][Math]::Ceiling($itemsForAccount.Count / 5)
    $accountPlan = [System.Collections.Generic.List[object]]::new()
    for ($groupIndex = 0; $groupIndex -lt $groups; $groupIndex++) {
        $start = $groupIndex * 5
        $end = [Math]::Min($start + 4, $itemsForAccount.Count - 1)
        $forbidden = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
        for ($itemIndex = $start; $itemIndex -le $end; $itemIndex++) {
            $sourceSha = [string]$itemsForAccount[$itemIndex].source_sha256
            if ($priorBackgroundsBySource.ContainsKey($sourceSha)) {
                foreach ($usedHash in $priorBackgroundsBySource[$sourceSha]) { [void]$forbidden.Add([string]$usedHash) }
            }
        }
        $candidate = $null
        foreach ($available in $availableBackgrounds) {
            if ($forbidden.Contains([string]$available.sha256)) { continue }
            if ($isFirstGlobalBackground -and $previousHash -and ([string]$available.sha256 -eq $previousHash)) { continue }
            $candidate = $available
            break
        }
        if ($null -eq $candidate) {
            throw "BACKGROUND_FETCH_REQUIRED: no unused background satisfies cross-date source differentiation for ${accountId} group $($groupIndex + 1)."
        }
        [void]$availableBackgrounds.Remove($candidate)
        $accountPlan.Add($candidate)
        $selectedBackgrounds.Add($candidate)
        $isFirstGlobalBackground = $false
    }
    $plannedBackgrounds[$accountId] = @($accountPlan)
}

$preflight = [ordered]@{
    status = 'READY'
    schema = [string]$plan.schema
    batch_id = $batchId
    batch_date = $batchDate
    account_count = $expectedAccounts.Count
    project_count = $validatedItems.Count
    unique_source_sha256 = @($hashesInPlan.Keys).Count
    required_backgrounds = $requiredBackgroundCount
    available_backgrounds = $backgroundCandidates.Count
    selected_background_sha256 = @($selectedBackgrounds.sha256)
    apply = [bool]$Apply
    batch_subfolder = $batchSubfolder
    cover_required_count = @($validatedItems | Where-Object include_cover).Count
    no_cover_count = @($validatedItems | Where-Object { -not $_.include_cover }).Count
    cover_account_theme_status = [string]$coverPlanAudit.status
    content_review = 'SKIPPED_BY_USER; ORIGINAL_COPYRIGHT_CONFIRMED'
    scope_note = '同日跨账号源素材不重复；封面账号与主题路由已脚本核对。'
}
if ($PreflightOnly) { return [pscustomobject]$preflight }
if ($RetryFailedOnly -and -not $AllowRetry) {
    throw 'SIX_ACCOUNT_PLAN_BLOCKED: -RetryFailedOnly requires -AllowRetry.'
}

$runRootResolved = (Resolve-Path -LiteralPath $RunRoot).Path.TrimEnd('\')
$batchRoot = Join-Path $runRootResolved $batchId
if (Test-Path -LiteralPath $batchRoot) {
    if (-not $AllowRetry) { throw "RUN_EXISTS: batch run directory already exists: $batchRoot" }
} else {
    New-Item -ItemType Directory -Path $batchRoot | Out-Null
}
$priorAccountResults = @{}
$priorSummaryPath = Join-Path $batchRoot 'six-account-run.json'
if ($RetryFailedOnly -and (Test-Path -LiteralPath $priorSummaryPath -PathType Leaf)) {
    $priorSummary = Get-Content -LiteralPath $priorSummaryPath -Raw -Encoding UTF8 | ConvertFrom-Json
    foreach ($priorAccount in @($priorSummary.accounts)) {
        $priorAccountResults[[string]$priorAccount.account_id] = $priorAccount
    }
}
if ($RetryFailedOnly) {
    # A process can be interrupted after an account has completed but before
    # the batch summary is written. Prefer a verified per-account checkpoint
    # when present so successful work is not rendered again.
    foreach ($accountId in $expectedAccounts) {
        $checkpointPath = Join-Path $batchRoot (Join-Path 'accounts' (Join-Path $accountId 'account-result.json'))
        if (Test-Path -LiteralPath $checkpointPath -PathType Leaf) {
            try {
                $checkpoint = Get-Content -LiteralPath $checkpointPath -Raw -Encoding UTF8 | ConvertFrom-Json
                if ([string]$checkpoint.account_id -eq $accountId) {
                    $priorAccountResults[$accountId] = $checkpoint
                }
            }
            catch { }
        }
    }
}
$recordedPlanPath = Join-Path $batchRoot 'batch-plan.json'
# A resume may already use the canonical plan stored in its own batch root.
# Copying a file onto itself is an error in PowerShell and previously blocked
# the first production attempt immediately after a successful preflight.
if (-not [IO.Path]::GetFullPath($planResolved).Equals([IO.Path]::GetFullPath($recordedPlanPath), [StringComparison]::OrdinalIgnoreCase)) {
    Copy-Item -LiteralPath $planResolved -Destination $recordedPlanPath -Force
}
Write-JsonFile -Value $preflight -Path (Join-Path $batchRoot 'preflight.json')
Write-JsonFile -Value $coverPlanAudit -Path (Join-Path $batchRoot 'cover-account-theme-plan-audit.json') -Depth 14

# Allocate globally unique background hashes to each account, while preserving the five-PPT grouping rule inside each account.
$allocatedBackgrounds = @{}
foreach ($accountId in $expectedAccounts) {
    $groups = [int][Math]::Ceiling([int]$accountItemCounts[$accountId] / 5)
    $accountBackgroundDir = Join-Path $batchRoot (Join-Path 'accounts' (Join-Path $accountId 'backgrounds'))
    New-Item -ItemType Directory -Force -Path $accountBackgroundDir | Out-Null
    $manifestRows = [System.Collections.Generic.List[object]]::new()
    $allocated = [System.Collections.Generic.List[object]]::new()
    for ($i = 0; $i -lt $groups; $i++) {
        $candidate = $plannedBackgrounds[$accountId][$i]
        $extension = $candidate.file.Extension.ToLowerInvariant()
        $targetName = 'bg_{0:D3}{1}' -f ($i + 1), $extension
        $targetPath = Join-Path $accountBackgroundDir $targetName
        Copy-Item -LiteralPath $candidate.file.FullName -Destination $targetPath -Force
        $source = $candidate.source
        $manifestRows.Add([ordered]@{
            filename = $targetName
            prepared_sha256 = $candidate.sha256.ToLowerInvariant()
            source_file = [string]$source.source_file
            source_sha256 = [string]$source.source_sha256
            source_page = [string]$source.source_page
            source_address = [string]$source.source_address
            original_file_url = [string]$source.original_file_url
            author = [string]$source.author
            license = [string]$source.license
            user_provided = [bool]$source.user_provided
        })
        $allocated.Add([pscustomobject]@{ path = $targetPath; sha256 = $candidate.sha256; source_page = [string]$source.source_page })
    }
    Write-JsonFile -Value ([ordered]@{ backgrounds = $manifestRows }) -Path (Join-Path $accountBackgroundDir 'background-sources.json')
    $allocatedBackgrounds[$accountId] = @($allocated)
}

Invoke-RegistryCommand -Arguments @('init') | Out-Null
$accountResults = [System.Collections.Generic.List[object]]::new()
$failedAccounts = 0

foreach ($accountId in $expectedAccounts) {
    $accountBase = Join-Path $batchRoot (Join-Path 'accounts' $accountId)
    $snapshotDir = Join-Path $accountBase 'input-snapshot'
    $collageDir = Join-Path $accountBase 'collages'
    $coverDir = Join-Path $accountBase 'covers'
    $portraitCoverDir = Join-Path $accountBase 'covers-portrait'
    New-Item -ItemType Directory -Force -Path $snapshotDir, $collageDir, $coverDir, $portraitCoverDir | Out-Null
    $status = 'PENDING'
    $errorMessage = $null
    $context = $null
    if ($RetryFailedOnly -and $priorAccountResults.ContainsKey($accountId)) {
        $priorAccount = $priorAccountResults[$accountId]
        $priorStatus = [string]$priorAccount.status
        $statusEligible = if ($Apply) { $priorStatus -eq 'INSTALLED' } else { $priorStatus -in @('TECHNICAL_READY', 'INSTALLED') }
        $qaPath = Join-Path $accountBase 'qa-results.json'
        $qaEligible = $false
        if (Test-Path -LiteralPath $qaPath -PathType Leaf) {
            try {
                $priorQa = Get-Content -LiteralPath $qaPath -Raw -Encoding UTF8 | ConvertFrom-Json
                $qaEligible = ([string]$priorQa.status -in @('PASS', 'TECHNICAL_READY'))
            }
            catch { $qaEligible = $false }
        }
        if ($statusEligible -and $qaEligible) {
            $accountResults.Add([pscustomobject]@{
                account_id = $accountId; status = $priorStatus; project_count = [int]$priorAccount.project_count;
                collage_count = [int]$priorAccount.collage_count; cover_count = [int]$priorAccount.cover_count;
                backgrounds = @($priorAccount.backgrounds); output_root = $accountBase; error = $null;
                retry_action = 'SKIPPED_PREVIOUS_SUCCESS'
            })
            continue
        }
    }
    if ($RetryFailedOnly) {
        # Failed accounts may contain a complete old snapshot plus partial
        # outputs. Move those generated work folders outside the account root
        # before rebuilding so excluded PPTs cannot leak into the retry and the
        # no-generated-PPT guard does not inspect the preserved backup.
        $retryStamp = (Get-Date).ToUniversalTime().ToString('yyyyMMdd-HHmmssfff')
        $retryBackupRoot = Join-Path $batchRoot (Join-Path 'retry-discarded' (Join-Path $accountId $retryStamp))
        # Keep collageDir in place: run-photocraft-batch now verifies each
        # project's input/background/output hashes and safely resumes only
        # valid projects. Moving the whole directory would discard that
        # checkpoint and force needless rendering on every retry.
        foreach ($workDir in @($snapshotDir, $coverDir, $portraitCoverDir)) {
            if (Test-Path -LiteralPath $workDir -PathType Container) {
                $hasContent = @(Get-ChildItem -LiteralPath $workDir -Force -ErrorAction SilentlyContinue).Count -gt 0
                if ($hasContent) {
                    New-Item -ItemType Directory -Path $retryBackupRoot -Force | Out-Null
                    Move-Item -LiteralPath $workDir -Destination (Join-Path $retryBackupRoot (Split-Path -Leaf $workDir))
                }
            }
        }
        New-Item -ItemType Directory -Force -Path $snapshotDir, $collageDir, $coverDir, $portraitCoverDir | Out-Null
    }
    try {
        $items = @($validatedItems | Where-Object account_id -eq $accountId | Sort-Object order)
        $profile = $profileById[$accountId]
        $coverRenderer = if ($profile.PSObject.Properties.Name -contains 'cover_renderer') { [string]$profile.cover_renderer } else { 'medical_points_v1' }
        $isAvatarFamily = $coverRenderer -in @('avatar_rotation_v1', 'avatar_landscape_v1', 'avatar_dual_v1')
        $isAvatarDual = ($coverRenderer -eq 'avatar_dual_v1')
        $isMedicalDual = ($coverRenderer -eq 'medical_dual_v1')
        $isDualCover = ($isAvatarDual -or $isMedicalDual)
        $isAvatarLandscape = ($coverRenderer -in @('avatar_landscape_v1', 'avatar_dual_v1'))
        $avatarBuilder = if ($isAvatarLandscape) { $avatarLandscapeCoverBuilder } else { $avatarCoverBuilder }
        $avatarRenderMode = if ($isAvatarDual) { 'avatar_dual_v1' } elseif ($isAvatarLandscape) { 'avatar_landscape_v1' } else { 'avatar_cover_rotation_v1' }
        $avatarTemplateRoot = if (-not $isAvatarFamily) {
            ''
        } elseif ($isAvatarLandscape) {
            [IO.Path]::GetFullPath([string]$profile.avatar_template_root_landscape)
        } else {
            [IO.Path]::GetFullPath([string]$profile.avatar_template_root)
        }
        $avatarCanvasW = if ($isAvatarLandscape) { 1200 } else { 1200 }
        $avatarCanvasH = if ($isAvatarLandscape) { 510 } else { 1600 }
        Write-Output "ACCOUNT_START account=$accountId projects=$($items.Count)"
        $inputRows = [System.Collections.Generic.List[object]]::new()
        foreach ($item in $items) {
            $snapshot = Join-Path $snapshotDir ([IO.Path]::GetFileName([string]$item.source_ppt))
            Copy-Item -LiteralPath $item.source_ppt -Destination $snapshot -Force
            (Get-Item -LiteralPath $snapshot).IsReadOnly = $true
            $snapshotHash = (Get-FileHash -LiteralPath $snapshot -Algorithm SHA256).Hash.ToUpperInvariant()
            if ($snapshotHash -ne $item.source_sha256) { throw "SNAPSHOT_HASH_MISMATCH: $snapshot" }
            $item | Add-Member -NotePropertyName snapshot_path -NotePropertyValue $snapshot -Force
            $inputRows.Add([ordered]@{
                order = [int]$item.order
                name = [IO.Path]::GetFileName([string]$item.source_ppt)
                path = [string]$item.source_ppt
                bytes = [int64]$item.source_bytes
                sha256 = [string]$item.source_sha256
                identical_aliases = @()
                snapshot_path = $snapshot
            })
        }
        $accountInputManifest = Join-Path $accountBase 'input-manifest.json'
        Write-JsonFile -Value ([ordered]@{
            schema_version = 1; status = 'INPUT_READY'; created_at_utc = (Get-Date).ToUniversalTime().ToString('o');
            input_root = [string]$sourceManifest.input_root; file_count = $inputRows.Count; files = $inputRows;
            mutation_allowed = $false; create_ppt_allowed = $false
        }) -Path $accountInputManifest

        $contextPath = Join-Path $accountBase 'account-context.json'
        $claimArgs = @('claim', '--account-id', $accountId, '--agent-id', $AgentId, '--run-id', $batchId, '--input-manifest', $accountInputManifest, '--context-out', $contextPath, '--operations', 'technical_smoke,cover_build')
        if ($AllowRetry) { $claimArgs += '--allow-retry' }
        Invoke-RegistryCommand -Arguments $claimArgs | Out-Null
        $context = Get-Content -LiteralPath $contextPath -Raw -Encoding UTF8 | ConvertFrom-Json
        $claimedItems = @($context.claims)
        # LINT_RETRY_CLAIM_SUBSET: on a checkpointed retry the registry
        # deliberately returns only REVIEW/failed items.  Completed projects
        # retain their prior INSTALLLED status and must not require a new
        # token; the normal path still requires a complete claim set.
        if ((-not $RetryFailedOnly -and $claimedItems.Count -ne $items.Count) -or
            ($RetryFailedOnly -and $claimedItems.Count -eq 0) -or
            @($claimedItems | Where-Object { -not $_.claim_token }).Count -gt 0) {
            $scope = if ($RetryFailedOnly) { 'retry subset' } else { 'full account' }
            throw "REGISTRY_BLOCKED: $scope claims are incomplete for $accountId."
        }
        foreach ($claim in $claimedItems) {
            Invoke-RegistryCommand -Arguments @('set-status', '--account-id', $accountId, '--sha256', [string]$claim.sha256, '--agent-id', $AgentId, '--claim-token', [string]$claim.claim_token, '--status', 'PROCESSING') | Out-Null
        }

        $batchArgs = @{
            InputDir = $snapshotDir; BackgroundDir = (Join-Path $accountBase 'backgrounds'); OutputRoot = $collageDir;
            TaskId = "$batchId-$accountId"; AccountId = $accountId; CompactOutput = $true;
            BackgroundHistoryPath = $BackgroundHistoryPath; AllowPartial = $true;
            PerPptTimeoutSeconds = $PerPptTimeoutSeconds; CopyrightExclusionCatalog = $CopyrightExclusionCatalog
        }
        if ($EnvironmentValidated) { $batchArgs.EnvironmentValidated = $true }
        if ($PhotoCraftCli) { $batchArgs.PhotoCraftCli = $PhotoCraftCli }
        $renderResult = & $batchRunner @batchArgs | Select-Object -Last 1
        if ([string]$renderResult.status -notin @('TECHNICAL_READY', 'PARTIAL_LOCAL_FALLBACK')) { throw "RENDER_REVIEW: $accountId returned $($renderResult.status)" }
        $renderAssignmentPath = Join-Path $collageDir 'background-assignments.json'
        if (-not (Test-Path -LiteralPath $renderAssignmentPath -PathType Leaf)) { throw "RENDER_REVIEW: missing assignment record for $accountId" }
        $renderAssignments = Get-Content -LiteralPath $renderAssignmentPath -Raw -Encoding UTF8 | ConvertFrom-Json
        $readyAssignments = @($renderAssignments.assignments | Where-Object { [string]$_.status -eq 'TECHNICAL_READY' })
        $failedAssignments = @($renderAssignments.assignments | Where-Object { [string]$_.status -ne 'TECHNICAL_READY' })
        if ($readyAssignments.Count -eq 0) { throw "RENDER_REVIEW: $accountId has no technically-ready projects" }
        # The renderer enumerates the snapshot directory by filename.  Its
        # numeric order is therefore an execution order, not the plan order.
        # Keep plan semantics attached to a rendered file by its immutable
        # snapshot filename, never by its transient numeric position.
        $itemBySnapshotName = @{}
        foreach ($candidateItem in $items) {
            $snapshotName = [IO.Path]::GetFileName([string]$candidateItem.snapshot_path).ToLowerInvariant()
            if ($itemBySnapshotName.ContainsKey($snapshotName)) { throw "RENDER_REVIEW: $accountId has duplicate snapshot filename: $snapshotName" }
            $itemBySnapshotName[$snapshotName] = $candidateItem
        }
        $readyPairs = [System.Collections.Generic.List[object]]::new()
        foreach ($assignment in $readyAssignments) {
            $snapshotName = [IO.Path]::GetFileName([string]$assignment.ppt).ToLowerInvariant()
            if (-not $itemBySnapshotName.ContainsKey($snapshotName)) { throw "RENDER_REVIEW: $accountId assignment has no planned source match: $snapshotName" }
            $readyPairs.Add([pscustomobject]@{ item = $itemBySnapshotName[$snapshotName]; assignment = $assignment })
        }
        $readyItems = @($readyPairs | ForEach-Object { $_.item })
        $readyAssignmentsPath = Join-Path $collageDir 'ready-background-assignments.json'
        $readyAssignmentRecord = [ordered]@{}
        foreach ($property in $renderAssignments.PSObject.Properties) { $readyAssignmentRecord[$property.Name] = $property.Value }
        $readyAssignmentRecord.assignments = @($readyAssignments)
        $readyAssignmentRecord.ppt_count = $readyAssignments.Count
        $readyAssignmentRecord.local_failures = $failedAssignments.Count
        Write-JsonFile -Value $readyAssignmentRecord -Path $readyAssignmentsPath -Depth 12

        $coverItems = [System.Collections.Generic.List[object]]::new()
        foreach ($pair in @($readyPairs | Where-Object { $_.item.include_cover })) {
            $item = $pair.item
            $assignment = $pair.assignment
            $filename = '{0:D2}_成品封面.png' -f [int]$assignment.order
            $coverItems.Add([ordered]@{
                account_id = $accountId
                # Finalization names the business folder after the actual
                # snapshot file.  This is a deterministic linkage check;
                # display_title remains the semantic cover text.
                project_name = [IO.Path]::GetFileNameWithoutExtension([string]$assignment.ppt)
                display_title = [string]$item.display_title
                cover_short_title = [string]$item.cover_short_title
                source_ppt = [string]$assignment.ppt
                background = [string]$item.cover_background
                points = @($item.points)
                issue_no = [int]$assignment.order
                cover_renderer = $coverRenderer
                story_lines = @($item.cover_story_lines)
                story_topic = [string]$item.cover_story_topic
                filename = $filename
                cover_path = "covers/$filename"
                business_state = 'pending'
            })
        }
        $coverManifestPath = Join-Path $accountBase 'cover-manifest.json'
        Write-JsonFile -Value ([ordered]@{ items = @($coverItems | ForEach-Object { $_ }) }) -Path $coverManifestPath
        $portraitCoverManifestPath = $null
        if ($isDualCover -and $coverItems.Count -gt 0) {
            $portraitManifest = Get-Content -LiteralPath $coverManifestPath -Raw -Encoding UTF8 | ConvertFrom-Json
            foreach ($portraitItem in @($portraitManifest.items)) {
                $portraitItem.cover_path = "covers-portrait/$([string]$portraitItem.filename)"
            }
            $portraitCoverManifestPath = Join-Path $accountBase 'cover-manifest-portrait.json'
            Write-JsonFile -Value $portraitManifest -Path $portraitCoverManifestPath
        }
        $coverThemeAuditPath = $null
        if ($coverItems.Count -gt 0) {
            if ($isAvatarFamily) {
                $avatarRenderItems = [System.Collections.Generic.List[object]]::new()
                foreach ($coverItem in $coverItems) {
                    $renderItem = [ordered]@{
                        template = 'auto'
                        title = [string]$coverItem.display_title
                        issue_no = [int]$coverItem.issue_no
                        filename = [string]$coverItem.filename
                    }
                    if (-not [string]::IsNullOrWhiteSpace([string]$coverItem.cover_short_title)) {
                        $renderItem.short_title = [string]$coverItem.cover_short_title
                    }
                    $avatarRenderItems.Add([pscustomobject]$renderItem)
                }
                $avatarRenderManifestPath = Join-Path $accountBase 'avatar-cover-render-manifest.json'
                Write-JsonFile -Value ([ordered]@{ mode = $avatarRenderMode; items = @($avatarRenderItems) }) -Path $avatarRenderManifestPath
                if ($isAvatarDual) {
                    $landscapeTemplateRoot = [IO.Path]::GetFullPath([string]$profile.avatar_template_root_landscape)
                    $portraitTemplateRoot = [IO.Path]::GetFullPath([string]$profile.avatar_template_root)
                    $landscapeOutput = @(& py $avatarLandscapeCoverBuilder $avatarRenderManifestPath --out-dir $coverDir --template-root $landscapeTemplateRoot 2>&1)
                    $landscapeExitCode = $LASTEXITCODE
                    $portraitOutput = @(& py $avatarCoverBuilder $avatarRenderManifestPath --out-dir $portraitCoverDir --template-root $portraitTemplateRoot 2>&1)
                    $portraitExitCode = $LASTEXITCODE
                    $coverOutput = @($landscapeOutput) + @($portraitOutput)
                    if ($landscapeExitCode -ne 0 -or $portraitExitCode -ne 0) {
                        throw "COVER_BUILD_REVIEW: dual avatar build failed (landscape=$landscapeExitCode portrait=$portraitExitCode): $($coverOutput -join [Environment]::NewLine)"
                    }
                } else {
                    $coverOutput = @(& py $avatarBuilder $avatarRenderManifestPath --out-dir $coverDir --template-root $avatarTemplateRoot 2>&1)
                }
            } elseif ($isMedicalDual) {
                $portraitOutput = @(& py $coverBuilder $portraitCoverManifestPath --out-dir $portraitCoverDir 2>&1)
                $portraitExitCode = $LASTEXITCODE
                $landscapeOutput = @(& py $medicalLandscapeCoverBuilder $coverManifestPath --out-dir $coverDir 2>&1)
                $landscapeExitCode = $LASTEXITCODE
                $coverOutput = @($landscapeOutput) + @($portraitOutput)
                if ($landscapeExitCode -ne 0 -or $portraitExitCode -ne 0) {
                    throw "COVER_BUILD_REVIEW: dual medical build failed (landscape=$landscapeExitCode portrait=$portraitExitCode): $($coverOutput -join [Environment]::NewLine)"
                }
            } elseif ($coverRenderer -eq 'dramatic_story_v1') {
                $dramaticRenderItems = [System.Collections.Generic.List[object]]::new()
                foreach ($coverItem in $coverItems) {
                    $renderItem = [ordered]@{
                        project_name = [string]$coverItem.project_name
                        title = [string]$coverItem.display_title
                        short_title = [string]$coverItem.cover_short_title
                        topic = if (-not [string]::IsNullOrWhiteSpace([string]$coverItem.story_topic)) { [string]$coverItem.story_topic } else { '护理专题' }
                        issue_no = [int]$coverItem.issue_no
                        filename = [string]$coverItem.filename
                    }
                    if (@($coverItem.story_lines).Count -eq 3) { $renderItem.lines = @($coverItem.story_lines) }
                    $dramaticRenderItems.Add([pscustomobject]$renderItem)
                }
                $dramaticRenderManifestPath = Join-Path $accountBase 'dramatic-story-cover-render-manifest.json'
                Write-JsonFile -Value ([ordered]@{ schema = 'dramatic_story_cover_v1'; items = @($dramaticRenderItems) }) -Path $dramaticRenderManifestPath
                $dramaticBackground = [IO.Path]::GetFullPath([string]$profile.dramatic_background)
                $coverOutput = @(& py $dramaticCoverBuilder $dramaticRenderManifestPath --out-dir $coverDir --background $dramaticBackground 2>&1)
            } else {
                $coverOutput = @(& py $coverBuilder $coverManifestPath --out-dir $coverDir 2>&1)
            }
            if ($LASTEXITCODE -ne 0) { throw "COVER_BUILD_REVIEW: $($coverOutput -join [Environment]::NewLine)" }
            $expectedCoverW = 1200
            $expectedCoverH = if ($isMedicalDual) { 510 } elseif ($isAvatarFamily) { $avatarCanvasH } else { 1600 }
            foreach ($coverItem in $coverItems) {
                $coverPath = Join-Path $coverDir ([string]$coverItem.filename)
                if (-not (Test-Path -LiteralPath $coverPath -PathType Leaf)) { throw "COVER_BUILD_REVIEW: missing $coverPath" }
                $image = [Drawing.Image]::FromFile($coverPath)
                try { if ($image.Width -ne $expectedCoverW -or $image.Height -ne $expectedCoverH) { throw "COVER_BUILD_REVIEW: cover is not ${expectedCoverW}x${expectedCoverH}: $coverPath" } } finally { $image.Dispose() }
                if ($isDualCover) {
                    $portraitPath = Join-Path $portraitCoverDir ([string]$coverItem.filename)
                    if (-not (Test-Path -LiteralPath $portraitPath -PathType Leaf)) { throw "COVER_BUILD_REVIEW: missing $portraitPath" }
                    $portraitImage = [Drawing.Image]::FromFile($portraitPath)
                    try { if ($portraitImage.Width -ne 1200 -or $portraitImage.Height -ne 1600) { throw "COVER_BUILD_REVIEW: portrait cover is not 1200x1600: $portraitPath" } } finally { $portraitImage.Dispose() }
                }
            }

            if ($isAvatarFamily) {
                $rotation = @('guide', 'case', 'scene')
                $avatarAuditRows = [System.Collections.Generic.List[object]]::new()
                $avatarVariants = if ($isAvatarDual) {
                    @(
                        [pscustomobject]@{ name = 'landscape'; directory = $coverDir; width = 1200; height = 510 },
                        [pscustomobject]@{ name = 'portrait'; directory = $portraitCoverDir; width = 1200; height = 1600 }
                    )
                } else {
                    @([pscustomobject]@{ name = $(if ($isAvatarLandscape) { 'landscape' } else { 'portrait' }); directory = $coverDir; width = $avatarCanvasW; height = $avatarCanvasH })
                }
                foreach ($variant in $avatarVariants) {
                    foreach ($coverItem in $coverItems) {
                        $layoutPath = [IO.Path]::ChangeExtension((Join-Path ([string]$variant.directory) ([string]$coverItem.filename)), '.layout.json')
                        if (-not (Test-Path -LiteralPath $layoutPath -PathType Leaf)) { throw "COVER_BUILD_REVIEW: missing layout report $layoutPath" }
                        $layout = Get-Content -LiteralPath $layoutPath -Raw -Encoding UTF8 | ConvertFrom-Json
                        $expectedTemplate = $rotation[([int]$coverItem.issue_no - 1) % $rotation.Count]
                        if ([string]$layout.status -ne 'PASS' -or [string]$layout.template -cne $expectedTemplate -or [string]$layout.template_selection -cne 'auto_by_issue') {
                            throw "COVER_BUILD_REVIEW: avatar rotation mismatch for $($coverItem.filename); variant=$($variant.name) expected=$expectedTemplate actual=$($layout.template)"
                        }
                        $avatarAuditRows.Add([pscustomobject]@{
                            variant = [string]$variant.name
                            filename = [string]$coverItem.filename
                            issue_no = [int]$coverItem.issue_no
                            expected_template = $expectedTemplate
                            actual_template = [string]$layout.template
                            canvas = @([int]$variant.width, [int]$variant.height)
                            layout_report = $layoutPath
                            status = 'PASS'
                        })
                    }
                }
                $coverThemeAuditPath = Join-Path $accountBase 'avatar-cover-rotation-audit.json'
                Write-JsonFile -Value ([ordered]@{
                    status = 'PASS'
                    renderer = $coverRenderer
                    rotation = $rotation
                    count = $avatarAuditRows.Count
                    rows = @($avatarAuditRows)
                }) -Path $coverThemeAuditPath
            } elseif ($isMedicalDual) {
                $portraitThemeAuditPath = Join-Path $accountBase 'cover-account-theme-portrait-audit.json'
                $portraitThemeAuditOutput = @(& py $coverAccountThemeAuditor --profiles $profilesPath --policy $coverPolicyPath --account-id $accountId --cover-manifest $portraitCoverManifestPath --require-account-field --require-generated --output $portraitThemeAuditPath --compact-summary 2>&1)
                if ($LASTEXITCODE -ne 0) { throw "COVER_ACCOUNT_THEME_REVIEW: $($portraitThemeAuditOutput -join [Environment]::NewLine)" }
                $landscapeAuditRows = [System.Collections.Generic.List[object]]::new()
                foreach ($coverItem in $coverItems) {
                    $landscapePath = Join-Path $coverDir ([string]$coverItem.filename)
                    $layoutPath = [IO.Path]::ChangeExtension($landscapePath, '.layout.json')
                    if (-not (Test-Path -LiteralPath $layoutPath -PathType Leaf)) { throw "COVER_BUILD_REVIEW: missing landscape layout report $layoutPath" }
                    $layout = Get-Content -LiteralPath $layoutPath -Raw -Encoding UTF8 | ConvertFrom-Json
                    if ([string]$layout.status -ne 'PASS' -or [string]$layout.schema -cne 'medical_landscape_cover_v1' -or ((@($layout.canvas) -join 'x') -cne '1200x510') -or [bool]$layout.truncated) {
                        throw "COVER_BUILD_REVIEW: medical landscape layout mismatch for $($coverItem.filename)"
                    }
                    $expectedBackgroundHash = (Get-FileHash -LiteralPath ([string]$coverItem.background) -Algorithm SHA256).Hash.ToUpperInvariant()
                    if (([string]$layout.source_background_sha256).ToUpperInvariant() -ne $expectedBackgroundHash) {
                        throw "COVER_BUILD_REVIEW: medical landscape source background hash mismatch for $($coverItem.filename)"
                    }
                    $landscapeAuditRows.Add([pscustomobject]@{
                        filename = [string]$coverItem.filename
                        layout_report = $layoutPath
                        source_background_sha256 = $expectedBackgroundHash
                        output_sha256 = (Get-FileHash -LiteralPath $landscapePath -Algorithm SHA256).Hash.ToUpperInvariant()
                        status = 'PASS'
                    })
                }
                $coverThemeAuditPath = Join-Path $accountBase 'medical-dual-cover-audit.json'
                Write-JsonFile -Value ([ordered]@{
                    status = 'PASS'
                    renderer = 'medical_dual_v1'
                    portrait_theme_audit = $portraitThemeAuditPath
                    landscape_count = $landscapeAuditRows.Count
                    rows = @($landscapeAuditRows)
                }) -Path $coverThemeAuditPath
            } elseif ($coverRenderer -eq 'dramatic_story_v1') {
                $dramaticAuditRows = [System.Collections.Generic.List[object]]::new()
                foreach ($coverItem in $coverItems) {
                    $layoutPath = [IO.Path]::ChangeExtension((Join-Path $coverDir ([string]$coverItem.filename)), '.layout.json')
                    if (-not (Test-Path -LiteralPath $layoutPath -PathType Leaf)) { throw "COVER_BUILD_REVIEW: missing dramatic layout report $layoutPath" }
                    $layout = Get-Content -LiteralPath $layoutPath -Raw -Encoding UTF8 | ConvertFrom-Json
                    if ([string]$layout.status -ne 'PASS' -or [string]$layout.schema -cne 'dramatic_story_cover_v1' -or @($layout.lines).Count -ne 3) {
                        throw "COVER_BUILD_REVIEW: dramatic cover layout mismatch for $($coverItem.filename)"
                    }
                    $dramaticAuditRows.Add([pscustomobject]@{
                        filename = [string]$coverItem.filename
                        issue_no = [int]$coverItem.issue_no
                        layout_report = $layoutPath
                        output_sha256 = [string]$layout.output_sha256
                        status = 'PASS'
                    })
                }
                $coverThemeAuditPath = Join-Path $accountBase 'dramatic-story-cover-audit.json'
                Write-JsonFile -Value ([ordered]@{
                    status = 'PASS'
                    renderer = 'dramatic_story_v1'
                    background = [IO.Path]::GetFullPath([string]$profile.dramatic_background)
                    count = $dramaticAuditRows.Count
                    rows = @($dramaticAuditRows)
                }) -Path $coverThemeAuditPath
            } else {
                $coverThemeAuditPath = Join-Path $accountBase 'cover-account-theme-audit.json'
                $coverThemeAuditOutput = @(& py $coverAccountThemeAuditor --profiles $profilesPath --policy $coverPolicyPath --account-id $accountId --cover-manifest $coverManifestPath --require-account-field --require-generated --output $coverThemeAuditPath --compact-summary 2>&1)
                if ($LASTEXITCODE -ne 0) { throw "COVER_ACCOUNT_THEME_REVIEW: $($coverThemeAuditOutput -join [Environment]::NewLine)" }
            }
        }

        $pendingAccountRoot = Join-Path (Join-Path ([IO.Path]::GetFullPath($BusinessRoot)) '待发布') $accountId
        $pendingRoot = if ($batchSubfolder) { Join-Path $pendingAccountRoot $batchSubfolder } else { $pendingAccountRoot }
        if ($Apply -and -not (Test-Path -LiteralPath $pendingRoot -PathType Container)) {
            New-Item -ItemType Directory -Path $pendingRoot -Force | Out-Null
        }
        $finalizeArgs = @{
            RunRoot = $accountBase; OutputsRoot = $collageDir; AssignmentsPath = $readyAssignmentsPath;
            PendingRoot = $pendingRoot; SourceRoot = $accountBase; MarkerLabel = "$batchId-$accountId"
        }
        if (-not $Apply) { $finalizeArgs.ValidateOnly = $true }
        $finalizeResult = & $finalizer @finalizeArgs

        if ($Apply -and $coverItems.Count -gt 0) {
            $installerArgs = @{
                ManifestPath        = $coverManifestPath
                BusinessRoot        = $BusinessRoot
                Account             = $accountId
                PendingRootOverride = $pendingRoot
                RunDir              = $accountBase
            }
            if ($isAvatarFamily -or $isMedicalDual) {
                $installerArgs.CoverWidth  = $avatarCanvasW
                $installerArgs.CoverHeight = if ($isMedicalDual) { 510 } else { $avatarCanvasH }
            }
            if ($isDualCover) {
                $installerArgs.ReportPath = Join-Path $accountBase 'cover-landscape-install-dry-run.json'
            }
            & $coverInstaller @installerArgs | Out-Null
            $installerArgs.Apply = $true
            if ($isDualCover) {
                $installerArgs.ReportPath = Join-Path $accountBase 'cover-landscape-install-qa.json'
            }
            & $coverInstaller @installerArgs | Out-Null
            if ($isDualCover) {
                $portraitInstallerArgs = @{
                    ManifestPath        = $portraitCoverManifestPath
                    BusinessRoot        = $BusinessRoot
                    Account             = $accountId
                    PendingRootOverride = $pendingRoot
                    RunDir              = $accountBase
                    OutputName          = '成品竖版封面图.png'
                    CoverWidth          = 1200
                    CoverHeight         = 1600
                    ReportPath          = (Join-Path $accountBase 'cover-portrait-install-dry-run.json')
                }
                & $coverInstaller @portraitInstallerArgs | Out-Null
                $portraitInstallerArgs.Apply = $true
                $portraitInstallerArgs.ReportPath = Join-Path $accountBase 'cover-portrait-install-qa.json'
                & $coverInstaller @portraitInstallerArgs | Out-Null
            }
            $archiveRoot = Join-Path (Join-Path ([IO.Path]::GetFullPath($BusinessRoot)) '归档') $accountId
            & $reconciler -PendingRoot $pendingRoot -ArchiveRoot $archiveRoot -ReportPath (Join-Path $accountBase 'pending-archive-reconcile-dry-run.json') | Out-Null
            & $reconciler -PendingRoot $pendingRoot -ArchiveRoot $archiveRoot -ReportPath (Join-Path $accountBase 'pending-archive-reconcile.json') -Apply | Out-Null

            if ($coverRenderer -in @('avatar_rotation_v1', 'avatar_landscape_v1', 'avatar_dual_v1', 'medical_dual_v1', 'dramatic_story_v1')) {
                $installedRows = [System.Collections.Generic.List[object]]::new()
                foreach ($coverItem in $coverItems) {
                    $generatedPath = Join-Path $coverDir ([string]$coverItem.filename)
                    $installedPath = Join-Path (Join-Path $pendingRoot ([string]$coverItem.project_name)) '成品封面图.png'
                    if (-not (Test-Path -LiteralPath $installedPath -PathType Leaf)) { throw "COVER_INSTALL_REVIEW: missing $installedPath" }
                    $generatedHash = (Get-FileHash -LiteralPath $generatedPath -Algorithm SHA256).Hash
                    $installedHash = (Get-FileHash -LiteralPath $installedPath -Algorithm SHA256).Hash
                    if ($generatedHash -ne $installedHash) { throw "COVER_INSTALL_REVIEW: installed scripted cover hash mismatch: $installedPath" }
                    $installedRow = [ordered]@{
                        project_name = [string]$coverItem.project_name
                        landscape_generated = $generatedPath
                        landscape_installed = $installedPath
                        landscape_sha256 = $installedHash
                        status = 'PASS'
                    }
                    if ($isDualCover) {
                        $portraitGeneratedPath = Join-Path $portraitCoverDir ([string]$coverItem.filename)
                        $portraitInstalledPath = Join-Path (Join-Path $pendingRoot ([string]$coverItem.project_name)) '成品竖版封面图.png'
                        if (-not (Test-Path -LiteralPath $portraitInstalledPath -PathType Leaf)) { throw "COVER_INSTALL_REVIEW: missing $portraitInstalledPath" }
                        $portraitGeneratedHash = (Get-FileHash -LiteralPath $portraitGeneratedPath -Algorithm SHA256).Hash
                        $portraitInstalledHash = (Get-FileHash -LiteralPath $portraitInstalledPath -Algorithm SHA256).Hash
                        if ($portraitGeneratedHash -ne $portraitInstalledHash) { throw "COVER_INSTALL_REVIEW: installed portrait cover hash mismatch: $portraitInstalledPath" }
                        $installedRow.portrait_generated = $portraitGeneratedPath
                        $installedRow.portrait_installed = $portraitInstalledPath
                        $installedRow.portrait_sha256 = $portraitInstalledHash
                        $installedRow.business_cover_count = @(Get-ChildItem -LiteralPath (Split-Path -Parent $installedPath) -File | Where-Object { $_.Name -in @('成品封面图.png', '成品竖版封面图.png') }).Count
                        if ($installedRow.business_cover_count -ne 2) { throw "COVER_INSTALL_REVIEW: expected exactly two canonical covers for $($coverItem.project_name)" }
                    }
                    $installedRows.Add([pscustomobject]$installedRow)
                }
                $installedCoverAuditPath = Join-Path $accountBase "$coverRenderer-install-audit.json"
                Write-JsonFile -Value ([ordered]@{ status = 'PASS'; renderer = $coverRenderer; count = $installedRows.Count; rows = @($installedRows) }) -Path $installedCoverAuditPath
            } else {
                $installedCoverAuditPath = Join-Path $accountBase 'cover-account-theme-install-audit.json'
                $installedCoverAuditOutput = @(& py $coverAccountThemeAuditor --profiles $profilesPath --policy $coverPolicyPath --account-id $accountId --cover-manifest $coverManifestPath --require-account-field --require-generated --business-root $BusinessRoot --pending-account-root $pendingRoot --require-installed --output $installedCoverAuditPath --compact-summary 2>&1)
                if ($LASTEXITCODE -ne 0) { throw "COVER_ACCOUNT_THEME_INSTALL_REVIEW: $($installedCoverAuditOutput -join [Environment]::NewLine)" }
            }
        }

        $unexpectedNoCoverFiles = [System.Collections.Generic.List[string]]::new()
        foreach ($pair in @($readyPairs | Where-Object { -not $_.item.include_cover })) {
            $projectRoot = if ($Apply) { Join-Path $pendingRoot ([IO.Path]::GetFileNameWithoutExtension([string]$pair.assignment.ppt)) } else { $coverDir }
            $candidates = if ($Apply) {
                @((Join-Path $projectRoot '成品封面图.png'), (Join-Path $projectRoot '成品竖版封面图.png'))
            } else {
                @(
                    (Join-Path $coverDir ('{0:D2}_成品封面.png' -f [int]$pair.assignment.order)),
                    (Join-Path $portraitCoverDir ('{0:D2}_成品封面.png' -f [int]$pair.assignment.order))
                )
            }
            foreach ($candidate in $candidates) {
                if (Test-Path -LiteralPath $candidate -PathType Leaf) { $unexpectedNoCoverFiles.Add($candidate) }
            }
        }
        if ($unexpectedNoCoverFiles.Count -gt 0) { throw "NO_COVER_REVIEW: unexpected cover files: $($unexpectedNoCoverFiles -join '; ')" }

        & $pptGuard -InputManifest $accountInputManifest -RunRoot $accountBase -CompactOutput | Out-Null
        foreach ($claim in $claimedItems) {
            $claimedItem = @($items | Where-Object source_sha256 -eq ([string]$claim.sha256) | Select-Object -First 1)[0]
            $rendered = @($readyPairs | Where-Object { [string]$_.item.source_sha256 -eq [string]$claim.sha256 } | ForEach-Object { $_.assignment } | Select-Object -First 1)[0]
            if ($null -eq $rendered) {
                Invoke-RegistryCommand -Arguments @(
                    'set-status', '--account-id', $accountId, '--sha256', [string]$claim.sha256, '--agent-id', $AgentId,
                    '--claim-token', [string]$claim.claim_token, '--status', 'REVIEW', '--output-path', $accountBase,
                    '--notes', '本地渲染未通过；已隔离，不影响同账号其他项目。'
                ) | Out-Null
                continue
            }
            $backgroundHash = [string]$rendered.background_sha256
            $coverReadyNote = if ($isAvatarFamily) {
                $avatarKind = if ($isAvatarDual) { '三款横版与竖版双封面' } elseif ($isAvatarLandscape) { '三款横版头像封面' } else { '三款头像封面' }
                "六账号技术检查及$avatarKind轮换检查通过；background_sha256=$backgroundHash；原创版权确认沿用。"
            } elseif ($isMedicalDual) {
                "五账号技术检查及专科横竖双封面检查通过；background_sha256=$backgroundHash；原创版权确认沿用。"
            } elseif ($coverRenderer -eq 'dramatic_story_v1') {
                "六账号技术检查及短剧式可变标题封面检查通过；background_sha256=$backgroundHash；原创版权确认沿用。"
            } else {
                "六账号技术检查及封面账号/主题匹配通过；background_sha256=$backgroundHash；原创版权确认沿用。"
            }
            Invoke-RegistryCommand -Arguments @(
                'set-status', '--account-id', $accountId, '--sha256', [string]$claim.sha256, '--agent-id', $AgentId,
                '--claim-token', [string]$claim.claim_token, '--status', 'TECHNICAL_READY', '--output-path', $accountBase,
                '--executor', 'photocraft-local-auto-route-v1', '--notes', $coverReadyNote
            ) | Out-Null
            if ($Apply) {
                Invoke-RegistryCommand -Arguments @(
                    'set-status', '--account-id', $accountId, '--sha256', [string]$claim.sha256, '--agent-id', $AgentId,
                    '--claim-token', [string]$claim.claim_token, '--status', 'INSTALLED', '--output-path', $accountBase,
                    '--executor', 'photocraft-local-auto-route-v1', '--notes', "已入库；background_sha256=$backgroundHash"
                ) | Out-Null
            }
        }
        $isPartial = $failedAssignments.Count -gt 0
        if ($isPartial) { $failedAccounts++ }
        $status = if ($isPartial) { if ($Apply) { 'PARTIAL_INSTALLED' } else { 'PARTIAL_TECHNICAL_READY' } } elseif ($Apply) { 'INSTALLED' } else { 'TECHNICAL_READY' }
        $accountResults.Add([pscustomobject]@{
            account_id = $accountId; status = $status; project_count = $readyItems.Count; planned_project_count = $items.Count; failed_project_count = $failedAssignments.Count;
            collage_count = (@(Get-ChildItem -LiteralPath $collageDir -Recurse -File -Filter '拼图_*.png')).Count;
            cover_count = (@(Get-ChildItem -LiteralPath $coverDir -File -Filter '*.png')).Count;
            portrait_cover_count = if ($isDualCover) { (@(Get-ChildItem -LiteralPath $portraitCoverDir -File -Filter '*.png')).Count } else { 0 };
            no_cover_count = @($readyPairs | Where-Object { -not $_.item.include_cover }).Count;
            no_cover_audit = 'PASS';
            cover_account_theme_audit = $coverThemeAuditPath;
            backgrounds = @($allocatedBackgrounds[$accountId]); output_root = $accountBase;
            error = if ($isPartial) { "PARTIAL_LOCAL_FALLBACK: $($failedAssignments.Count) project(s) isolated; see $renderAssignmentPath" } else { $null };
            failed_projects = @($failedAssignments | ForEach-Object { [ordered]@{ order = [int]$_.order; ppt = [string]$_.ppt; error = [string]$_.error } })
        })
        Write-JsonFile -Value $accountResults[$accountResults.Count - 1] -Path (Join-Path $accountBase 'account-result.json') -Depth 12
        Write-Output "ACCOUNT_DONE account=$accountId status=$status projects=$($items.Count) covers=$($coverItems.Count)"
    }
    catch {
        $failedAccounts++
        $errorMessage = $_.Exception.Message
        if ($null -ne $context) {
            foreach ($claim in $claimedItems) {
                try {
                    Invoke-RegistryCommand -Arguments @(
                        'set-status', '--account-id', $accountId, '--sha256', [string]$claim.sha256, '--agent-id', $AgentId,
                        '--claim-token', [string]$claim.claim_token, '--status', 'REVIEW', '--output-path', $accountBase,
                        '--notes', "六账号批次需要审核：$errorMessage"
                    ) | Out-Null
                }
                catch { }
            }
        }
        $accountResults.Add([pscustomobject]@{
            account_id = $accountId; status = 'REVIEW'; project_count = [int]$accountItemCounts[$accountId];
            collage_count = (@(Get-ChildItem -LiteralPath $collageDir -Recurse -File -Filter '拼图_*.png' -ErrorAction SilentlyContinue)).Count;
            cover_count = (@(Get-ChildItem -LiteralPath $coverDir -File -Filter '*.png' -ErrorAction SilentlyContinue)).Count;
            backgrounds = @($allocatedBackgrounds[$accountId]); output_root = $accountBase; error = $errorMessage
        })
        Write-JsonFile -Value $accountResults[$accountResults.Count - 1] -Path (Join-Path $accountBase 'account-result.json') -Depth 12
        Write-Output "ACCOUNT_DONE account=$accountId status=REVIEW error=$errorMessage"
    }
}

$overallStatus = if ($failedAccounts -eq 0) { if ($Apply) { 'INSTALLED' } else { 'TECHNICAL_READY' } } else { 'REVIEW' }
$projectsPlanned = ($accountResults | ForEach-Object { if ($null -ne $_.planned_project_count) { [int]$_.planned_project_count } else { [int]$_.project_count } } | Measure-Object -Sum).Sum
$projectsIsolated = ($accountResults | ForEach-Object { if ($null -ne $_.failed_project_count) { [int]$_.failed_project_count } else { 0 } } | Measure-Object -Sum).Sum
$accountsNeedingIntervention = @($accountResults | Where-Object { [string]$_.status -notin @('TECHNICAL_READY', 'INSTALLED') }).Count
$summary = [ordered]@{
    schema = 'medical-ppt-six-account-run-v1'
    status = $overallStatus
    batch_id = $batchId
    batch_date = $batchDate
    account_count = $expectedAccounts.Count
    failed_accounts = $failedAccounts
    accounts_needing_intervention = $accountsNeedingIntervention
    project_count = ($accountResults.project_count | Measure-Object -Sum).Sum
    planned_project_count = $projectsPlanned
    isolated_project_count = $projectsIsolated
    collage_count = ($accountResults.collage_count | Measure-Object -Sum).Sum
    cover_count = ($accountResults.cover_count | Measure-Object -Sum).Sum
    no_cover_count = ($accountResults.no_cover_count | Measure-Object -Sum).Sum
    batch_subfolder = $batchSubfolder
    apply = [bool]$Apply
    accounts = $accountResults
    cover_account_theme_status = if ($accountsNeedingIntervention -eq 0) { 'PASS' } else { 'PARTIAL_OR_REVIEW' }
    content_review = 'SKIPPED_BY_USER; ORIGINAL_COPYRIGHT_CONFIRMED'
    scope_note = '六账号技术流水线；封面账号与主题路由已脚本核对；未自动公开发布。'
}
$summaryPath = Join-Path $batchRoot 'six-account-run.json'
Write-JsonFile -Value $summary -Path $summaryPath -Depth 14

if ($failedAccounts -gt 0) {
    [pscustomobject]@{ status = 'REVIEW'; failed_accounts = $failedAccounts; record = $summaryPath } | ConvertTo-Json -Compress | Write-Error
    throw "$failedAccounts account(s) require review. See $summaryPath"
}

[pscustomobject]@{
    status = $overallStatus
    accounts = $expectedAccounts.Count
    projects = $summary.project_count
    collages = $summary.collage_count
    covers = $summary.cover_count
    no_covers = $summary.no_cover_count
    record = $summaryPath
}
