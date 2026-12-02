param(
    [Parameter(Mandatory = $true)] [string]$PackageBuildRoot,
    [switch]$CompactOutput
)

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.IO.Compression.FileSystem

if (-not (Test-Path -LiteralPath $PackageBuildRoot -PathType Container)) {
    throw "Package build root does not exist: $PackageBuildRoot"
}
$root = (Resolve-Path -LiteralPath $PackageBuildRoot).Path.TrimEnd('\')
$buildManifestPath = Join-Path $root 'build-manifest.json'
if (-not (Test-Path -LiteralPath $buildManifestPath -PathType Leaf)) {
    throw "Build manifest does not exist: $buildManifestPath"
}
$build = Get-Content -LiteralPath $buildManifestPath -Raw -Encoding UTF8 | ConvertFrom-Json
$checks = [System.Collections.Generic.List[object]]::new()

function Add-Check([string]$Name, [bool]$Pass, [string]$Detail) {
    $checks.Add([pscustomobject]@{ name = $Name; pass = $Pass; detail = $Detail })
}

$requiredCore = @(
    'scripts/run-photocraft-batch.ps1',
    'scripts/run-six-account-batch.ps1',
    'scripts/install-cover-batch.ps1',
    'scripts/audit-cover-account-theme.py',
    'scripts/discover-batch-inputs.ps1',
    'scripts/copyright-exclusions.ps1',
    'scripts/audit-copyright-exclusions.ps1',
    'scripts/test-copyright-exclusions.ps1',
    'scripts/replace-timed-out-materials.ps1',
    'scripts/new-batch-plan-from-outline.ps1',
    'scripts/classify-six-account-exceptions.ps1',
    'scripts/package-pending-batch-7z.ps1',
    'scripts/run-photocraft-two-up.ps1',
    'scripts/layout-route.ps1',
    'scripts/finalize-technical-run.ps1',
    'scripts/resolve-task-inputs.ps1',
    'scripts/assert-no-generated-ppt.ps1',
    'scripts/account-material-registry.py',
    'scripts/archive-reissue-title-policy.ps1',
    'scripts/test-archive-reissue-capacity.ps1',
    'scripts/run-archive-reissue.ps1',
    'scripts/run-archive-reissue-batch.ps1',
    'scripts/new-storage-retention-plan.ps1',
    'scripts/invoke-storage-retention-cleanup.ps1',
    'assets/copyright-exclusions/workbuddy-infringing-titles-20261130-v1.json',
    'references/photocraft-local.md',
    'references/cross-agent-contract.md',
    'references/task-input-contract.md',
    'references/account-material-coordination.md',
    'references/archive-reissue.md',
    'references/storage-retention.md',
    'references/platform-workbuddy.md',
    'references/platform-doubao.md',
    'references/local-autonomous-production.md',
    'references/low-budget-batch-planning.md',
    'references/package-compression.md',
    'prompts/workbuddy.md',
    'prompts/doubao.md'
)

foreach ($package in @($build.packages)) {
    $platform = [string]$package.platform
    $folder = [string]$package.folder
    $zipPath = [string]$package.zip
    $entryPath = Join-Path $folder 'SKILL.md'
    Add-Check "${platform}:folder_exists" (Test-Path -LiteralPath $folder -PathType Container) $folder
    Add-Check "${platform}:skill_entry_exists" (Test-Path -LiteralPath $entryPath -PathType Leaf) $entryPath
    Add-Check "${platform}:zip_exists" (Test-Path -LiteralPath $zipPath -PathType Leaf) $zipPath
    if (-not (Test-Path -LiteralPath $folder -PathType Container)) { continue }

    if (Test-Path -LiteralPath $entryPath -PathType Leaf) {
        $entry = Get-Content -LiteralPath $entryPath -Raw -Encoding UTF8
        $frontmatterMatch = [regex]::Match($entry, '(?ms)^---\s*\r?\n(.*?)\r?\n---')
        $frontmatter = if ($frontmatterMatch.Success) { $frontmatterMatch.Groups[1].Value } else { '' }
        Add-Check "${platform}:yaml_name" ($entry -match '(?ms)^---\s*.*?^name:\s*medical-ppt-pipeline\s*$') 'frontmatter name'
        Add-Check "${platform}:yaml_description" ($entry -match '(?ms)^---\s*.*?^description:\s*\S.+$') 'frontmatter description'
        foreach ($term in @('PPT拼图', '生成待发布内容素材', '医护PPT批量加工', '封面生成', '批量入库')) {
            Add-Check "${platform}:discovery_term:$term" ($frontmatter.Contains($term)) $term
        }
        Add-Check "${platform}:not_ppt_creator" ($frontmatter.Contains('不用于新建PPT')) '不用于新建PPT'
        Add-Check "${platform}:adapter_link" ($entry.Contains([string]$package.adapter)) ([string]$package.adapter)
        Add-Check "${platform}:entry_prompt_link" ($entry.Contains([string]$package.entry_prompt)) ([string]$package.entry_prompt)
    }

    foreach ($relative in $requiredCore) {
        $packageFile = Join-Path $folder $relative
        Add-Check "${platform}:required:$relative" (Test-Path -LiteralPath $packageFile -PathType Leaf) $packageFile
        $source = @($build.source_files | Where-Object path -eq $relative)
        if ($source.Count -eq 1 -and (Test-Path -LiteralPath $packageFile -PathType Leaf)) {
            $actualHash = (Get-FileHash -LiteralPath $packageFile -Algorithm SHA256).Hash
            Add-Check "${platform}:core_hash:$relative" ($actualHash -eq [string]$source[0].sha256) $actualHash
        }
    }

    foreach ($adapterRelative in @('references/platform-workbuddy.md', 'references/platform-doubao.md')) {
        $adapterPath = Join-Path $folder $adapterRelative
        if (Test-Path -LiteralPath $adapterPath -PathType Leaf) {
            $adapterText = Get-Content -LiteralPath $adapterPath -Raw -Encoding UTF8
            Add-Check "${platform}:account_registry:$adapterRelative" ($adapterText.Contains('account-material-registry.py')) 'account-material-registry.py'
            Add-Check "${platform}:account_context:$adapterRelative" ($adapterText.Contains('account-context.json')) 'account-context.json'
        }
    }

    $cacheArtifacts = @(Get-ChildItem -LiteralPath $folder -Recurse -Force | Where-Object {
        $_.Name -eq '__pycache__' -or $_.Extension -eq '.pyc'
    })
    Add-Check "${platform}:no_cache_artifacts" ($cacheArtifacts.Count -eq 0) "count=$($cacheArtifacts.Count)"

    if (Test-Path -LiteralPath $zipPath -PathType Leaf) {
        $actualZipHash = (Get-FileHash -LiteralPath $zipPath -Algorithm SHA256).Hash
        Add-Check "${platform}:zip_hash" ($actualZipHash -eq [string]$package.zip_sha256) $actualZipHash
        $archive = [IO.Compression.ZipFile]::OpenRead($zipPath)
        try {
            $entryNames = @($archive.Entries | ForEach-Object FullName)
            $skillEntries = @($entryNames | Where-Object { $_ -match '(^|/)medical-ppt-pipeline/SKILL\.md$' })
            Add-Check "${platform}:zip_skill_entry" ($skillEntries.Count -eq 1) "count=$($skillEntries.Count)"
        } finally {
            $archive.Dispose()
        }
    }
}

$failed = @($checks | Where-Object { -not $_.pass })
$audit = [ordered]@{
    schema_version = 1
    audited_at_utc = (Get-Date).ToUniversalTime().ToString('o')
    status = if ($failed.Count -eq 0) { 'PASS' } else { 'REVIEW' }
    package_count = @($build.packages).Count
    check_count = $checks.Count
    failed_check_count = $failed.Count
    checks = $checks
    scope_note = '仅审核Skill包结构、入口和核心文件一致性；未在目标平台执行。'
}
$auditPath = Join-Path $root 'package-audit.json'
$audit | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $auditPath -Encoding utf8NoBOM
if ($failed.Count -gt 0) {
    throw "Platform package audit failed with $($failed.Count) check(s). See $auditPath"
}
if ($CompactOutput) {
    [pscustomobject]@{
        status = 'PASS'
        packages = @($build.packages).Count
        checks = $checks.Count
        audit = $auditPath
    }
} else {
    $audit
}
