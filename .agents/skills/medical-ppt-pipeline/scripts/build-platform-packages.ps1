param(
    [Parameter(Mandatory = $true)] [string]$OutputRoot,
    [string]$SkillRoot = (Split-Path -Parent $PSScriptRoot),
    [switch]$CompactOutput
)

$ErrorActionPreference = 'Stop'

function Resolve-RequiredDirectory([string]$Path, [string]$Label) {
    if (-not (Test-Path -LiteralPath $Path -PathType Container)) {
        throw "$Label does not exist: $Path"
    }
    return (Resolve-Path -LiteralPath $Path).Path.TrimEnd('\')
}

function Find-7Zip {
    $command = Get-Command 7z.exe, 7z, 7za.exe, 7za -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($command) { return $command.Source }
    foreach ($candidate in @('C:\Program Files\7-Zip\7z.exe', 'C:\Program Files (x86)\7-Zip\7z.exe')) {
        if (Test-Path -LiteralPath $candidate -PathType Leaf) { return $candidate }
    }
    throw '7-Zip is required to build platform packages but was not found.'
}

$skillResolved = Resolve-RequiredDirectory $SkillRoot 'Skill root'
$sevenZip = Find-7Zip
$skillEntry = Join-Path $skillResolved 'SKILL.md'
if (-not (Test-Path -LiteralPath $skillEntry -PathType Leaf)) {
    throw "Skill root has no SKILL.md: $skillResolved"
}

$outputFull = [IO.Path]::GetFullPath($OutputRoot).TrimEnd('\')
if (Test-Path -LiteralPath $outputFull) {
    $existing = @(Get-ChildItem -LiteralPath $outputFull -Force)
    if ($existing.Count -gt 0) {
        throw "OutputRoot must be empty or new: $outputFull"
    }
} else {
    New-Item -ItemType Directory -Path $outputFull -Force | Out-Null
}

$requiredCore = @(
    'SKILL.md',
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
foreach ($relative in $requiredCore) {
    if (-not (Test-Path -LiteralPath (Join-Path $skillResolved $relative) -PathType Leaf)) {
        throw "Required skill file is missing: $relative"
    }
}

$sourceRows = [System.Collections.Generic.List[object]]::new()
Get-ChildItem -LiteralPath $skillResolved -Recurse -File | Where-Object {
    $_.FullName -notmatch '[\\/]__pycache__[\\/]' -and $_.Extension -ne '.pyc'
} | Sort-Object FullName | ForEach-Object {
    $relative = $_.FullName.Substring($skillResolved.Length).TrimStart('\').Replace('\', '/')
    $sourceRows.Add([pscustomobject]@{
        path = $relative
        bytes = $_.Length
        sha256 = (Get-FileHash -LiteralPath $_.FullName -Algorithm SHA256).Hash
    })
}

$platforms = @(
    [pscustomobject]@{
        name = 'workbuddy'
        adapter = 'references/platform-workbuddy.md'
        entry_prompt = 'prompts/workbuddy.md'
        official_docs = 'https://www.workbuddy.cn/docs/workbuddy/From-Beginner-to-Expert-Guide/Function-Description/Skills-Market'
    },
    [pscustomobject]@{
        name = 'doubao'
        adapter = 'references/platform-doubao.md'
        entry_prompt = 'prompts/doubao.md'
        official_docs = 'https://www.doubao.com/work/docs/zh-cn/articles/081010973544-skills'
    }
)

$packageRows = [System.Collections.Generic.List[object]]::new()
foreach ($platform in $platforms) {
    $platformRoot = Join-Path $outputFull $platform.name
    $packageRoot = Join-Path $platformRoot 'medical-ppt-pipeline'
    New-Item -ItemType Directory -Path $packageRoot -Force | Out-Null

    Get-ChildItem -LiteralPath $skillResolved -Force | Where-Object {
        $_.Name -ne '__pycache__' -and $_.Extension -ne '.pyc'
    } | ForEach-Object {
        Copy-Item -LiteralPath $_.FullName -Destination $packageRoot -Recurse -Force
    }
    Get-ChildItem -LiteralPath $packageRoot -Recurse -Directory -Filter '__pycache__' | Remove-Item -Recurse -Force
    Get-ChildItem -LiteralPath $packageRoot -Recurse -File -Filter '*.pyc' | Remove-Item -Force

    $platformBlock = @(
        '',
        '## 当前导入包的平台入口',
        "- 目标平台：$($platform.name)",
        "- 开始任务前读取 ``$($platform.adapter)`` 与 ``$($platform.entry_prompt)``。",
        '- 平台入口只调整权限、运行环境与交接方式；核心生产脚本和 QA 规则不得改写。'
    ) -join [Environment]::NewLine
    Add-Content -LiteralPath (Join-Path $packageRoot 'SKILL.md') -Value $platformBlock -Encoding utf8

    $packageFileRows = [System.Collections.Generic.List[object]]::new()
    Get-ChildItem -LiteralPath $packageRoot -Recurse -File | Sort-Object FullName | ForEach-Object {
        $relative = $_.FullName.Substring($packageRoot.Length).TrimStart('\').Replace('\', '/')
        $packageFileRows.Add([pscustomobject]@{
            path = $relative
            bytes = $_.Length
            sha256 = (Get-FileHash -LiteralPath $_.FullName -Algorithm SHA256).Hash
        })
    }
    $packageManifest = [ordered]@{
        schema_version = 1
        target_platform = $platform.name
        created_at_utc = (Get-Date).ToUniversalTime().ToString('o')
        source_skill = $skillResolved
        adapter = $platform.adapter
        entry_prompt = $platform.entry_prompt
        official_docs = $platform.official_docs
        source_files = $sourceRows
        package_files_before_manifest = $packageFileRows
        scope_note = '迁移包只适配入口与运行边界；不授权外部登录或公开发布。'
    }
    $manifestPath = Join-Path $packageRoot 'package-manifest.json'
    $packageManifest | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $manifestPath -Encoding utf8NoBOM

    $zipPath = Join-Path $platformRoot "medical-ppt-pipeline-$($platform.name).zip"
    Push-Location $platformRoot
    try {
        & $sevenZip a -tzip $zipPath 'medical-ppt-pipeline' -mx=5 -y -bso0 -bsp0 | Out-Null
        if ($LASTEXITCODE -ne 0) { throw "7-Zip package build failed for $($platform.name): exit code $LASTEXITCODE" }
    } finally {
        Pop-Location
    }
    $packageRows.Add([pscustomobject]@{
        platform = $platform.name
        folder = $packageRoot
        zip = $zipPath
        zip_sha256 = (Get-FileHash -LiteralPath $zipPath -Algorithm SHA256).Hash
        adapter = $platform.adapter
        entry_prompt = $platform.entry_prompt
    })
}

$buildManifest = [ordered]@{
    schema_version = 1
    created_at_utc = (Get-Date).ToUniversalTime().ToString('o')
    source_skill = $skillResolved
    source_files = $sourceRows
    packages = $packageRows
    publication_performed = $false
}
$buildManifestPath = Join-Path $outputFull 'build-manifest.json'
$buildManifest | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $buildManifestPath -Encoding utf8NoBOM

if ($CompactOutput) {
    [pscustomobject]@{
        status = 'BUILT_FOR_AUDIT'
        package_count = $packageRows.Count
        workbuddy_zip = @($packageRows | Where-Object platform -eq 'workbuddy')[0].zip
        doubao_folder = @($packageRows | Where-Object platform -eq 'doubao')[0].folder
        manifest = $buildManifestPath
    }
} else {
    $buildManifest
}
