param(
    [Parameter(Mandatory = $true)] [string]$BatchRunDir,
    [Parameter(Mandatory = $true)] [string]$PendingRoot,
    [Parameter(Mandatory = $true)] [string]$RunDir,
    [switch]$Apply
)

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Drawing

$scriptRoot = Split-Path -Parent $MyInvocation.MyCommand.Path
$skillRoot = Split-Path -Parent $scriptRoot
$workspaceRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $skillRoot))
$portraitBuilder = Join-Path $workspaceRoot 'scripts\build_avatar_covers.py'
$portraitTemplateRoot = Join-Path $workspaceRoot 'assets\avatar-cover-templates\20261120-v2-variable-top'
$installer = Join-Path $scriptRoot 'install-cover-batch.ps1'
$sourceManifest = Join-Path (Join-Path $BatchRunDir 'accounts\ppt赶稿库') 'cover-manifest.json'

foreach ($requiredFile in @($portraitBuilder, $installer, $sourceManifest)) {
    if (-not (Test-Path -LiteralPath $requiredFile -PathType Leaf)) { throw "PORTRAIT_BACKFILL_BLOCKED: missing file: $requiredFile" }
}
foreach ($requiredDir in @($portraitTemplateRoot, $PendingRoot)) {
    if (-not (Test-Path -LiteralPath $requiredDir -PathType Container)) { throw "PORTRAIT_BACKFILL_BLOCKED: missing directory: $requiredDir" }
}

$batchResolved = (Resolve-Path -LiteralPath $BatchRunDir).Path
$pendingResolved = (Resolve-Path -LiteralPath $PendingRoot).Path
New-Item -ItemType Directory -Force -Path $RunDir | Out-Null
$runResolved = (Resolve-Path -LiteralPath $RunDir).Path
$renderDir = Join-Path $runResolved 'covers-portrait'
New-Item -ItemType Directory -Force -Path $renderDir | Out-Null

$manifest = Get-Content -LiteralPath $sourceManifest -Raw -Encoding UTF8 | ConvertFrom-Json
$manifestByProject = @{}
foreach ($item in @($manifest.items)) {
    $project = [string]$item.project_name
    if ($manifestByProject.ContainsKey($project)) { throw "PORTRAIT_BACKFILL_BLOCKED: duplicate manifest project: $project" }
    $manifestByProject[$project] = $item
}

$selectedProjects = [System.Collections.Generic.List[string]]::new()
$noCoverProjects = [System.Collections.Generic.List[string]]::new()
foreach ($projectDir in @(Get-ChildItem -LiteralPath $pendingResolved -Directory | Sort-Object Name)) {
    $landscapePath = Join-Path $projectDir.FullName '成品封面图.png'
    $portraitPath = Join-Path $projectDir.FullName '成品竖版封面图.png'
    if (Test-Path -LiteralPath $landscapePath -PathType Leaf) {
        if (-not $manifestByProject.ContainsKey($projectDir.Name)) { throw "PORTRAIT_BACKFILL_BLOCKED: covered project not found in source manifest: $($projectDir.Name)" }
        $image = [Drawing.Image]::FromFile($landscapePath)
        try {
            if ($image.Width -ne 1200 -or $image.Height -ne 510) { throw "PORTRAIT_BACKFILL_BLOCKED: landscape cover is not 1200x510: $landscapePath" }
        } finally { $image.Dispose() }
        $selectedProjects.Add($projectDir.Name)
    } else {
        if (Test-Path -LiteralPath $portraitPath -PathType Leaf) { throw "PORTRAIT_BACKFILL_BLOCKED: portrait exists without landscape cover: $portraitPath" }
        $noCoverProjects.Add($projectDir.Name)
    }
}
if ($selectedProjects.Count -eq 0) { throw 'PORTRAIT_BACKFILL_BLOCKED: no project with an existing landscape cover was found.' }

$renderItems = [System.Collections.Generic.List[object]]::new()
$installItems = [System.Collections.Generic.List[object]]::new()
foreach ($item in @($manifest.items)) {
    if (-not $selectedProjects.Contains([string]$item.project_name)) { continue }
    $renderItem = [ordered]@{
        template = 'auto'
        title = [string]$item.display_title
        issue_no = [int]$item.issue_no
        filename = [string]$item.filename
    }
    if (-not [string]::IsNullOrWhiteSpace([string]$item.cover_short_title)) {
        $renderItem.short_title = [string]$item.cover_short_title
    }
    $renderItems.Add([pscustomobject]$renderItem)

    $projectDir = Join-Path $pendingResolved ([string]$item.project_name)
    $installItems.Add([pscustomobject][ordered]@{
        account_id = 'ppt赶稿库'
        project_name = [string]$item.project_name
        display_title = [string]$item.display_title
        source_ppt = [string]$item.source_ppt
        issue_no = [int]$item.issue_no
        cover_path = Join-Path $renderDir ([string]$item.filename)
        business_state = 'pending'
        expected_collage_count = @(Get-ChildItem -LiteralPath $projectDir -File -Filter '拼图_*.png').Count
    })
}
if ($renderItems.Count -ne $selectedProjects.Count) { throw "PORTRAIT_BACKFILL_BLOCKED: manifest coverage mismatch; selected=$($selectedProjects.Count) renderable=$($renderItems.Count)" }

$renderManifestPath = Join-Path $runResolved 'portrait-render-manifest.json'
$installManifestPath = Join-Path $runResolved 'portrait-install-manifest.json'
[ordered]@{ mode = 'avatar_cover_rotation_v1'; items = @($renderItems) } | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $renderManifestPath -Encoding utf8NoBOM
[ordered]@{ items = @($installItems) } | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $installManifestPath -Encoding utf8NoBOM

$renderOutput = @(& py $portraitBuilder $renderManifestPath --out-dir $renderDir --template-root $portraitTemplateRoot 2>&1)
if ($LASTEXITCODE -ne 0) { throw "PORTRAIT_BACKFILL_BUILD_FAILED: $($renderOutput -join [Environment]::NewLine)" }

$rotation = @('guide', 'case', 'scene')
$renderAuditRows = [System.Collections.Generic.List[object]]::new()
foreach ($item in $installItems) {
    $coverPath = [string]$item.cover_path
    $layoutPath = [IO.Path]::ChangeExtension($coverPath, '.layout.json')
    if (-not (Test-Path -LiteralPath $coverPath -PathType Leaf) -or -not (Test-Path -LiteralPath $layoutPath -PathType Leaf)) {
        throw "PORTRAIT_BACKFILL_BUILD_FAILED: missing cover or layout report for $($item.project_name)"
    }
    $image = [Drawing.Image]::FromFile($coverPath)
    try {
        if ($image.Width -ne 1200 -or $image.Height -ne 1600) { throw "PORTRAIT_BACKFILL_BUILD_FAILED: cover is not 1200x1600: $coverPath" }
    } finally { $image.Dispose() }
    $layout = Get-Content -LiteralPath $layoutPath -Raw -Encoding UTF8 | ConvertFrom-Json
    $expectedTemplate = $rotation[([int]$item.issue_no - 1) % $rotation.Count]
    if ([string]$layout.status -ne 'PASS' -or [string]$layout.template -cne $expectedTemplate -or [string]$layout.template_selection -cne 'auto_by_issue') {
        throw "PORTRAIT_BACKFILL_BUILD_FAILED: rotation/layout mismatch for $($item.project_name)"
    }
    $renderAuditRows.Add([pscustomobject]@{
        project_name = [string]$item.project_name
        issue_no = [int]$item.issue_no
        template = $expectedTemplate
        generated = $coverPath
        generated_sha256 = (Get-FileHash -LiteralPath $coverPath -Algorithm SHA256).Hash
        layout_report = $layoutPath
        status = 'PASS'
    })
}

$installerArgs = @{
    ManifestPath = $installManifestPath
    Account = 'ppt赶稿库'
    PendingRootOverride = $pendingResolved
    RunDir = $runResolved
    OutputName = '成品竖版封面图.png'
    CoverWidth = 1200
    CoverHeight = 1600
    ReportPath = (Join-Path $runResolved 'portrait-install-dry-run.json')
}
& $installer @installerArgs | Out-Null

$installedRows = [System.Collections.Generic.List[object]]::new()
if ($Apply) {
    $installerArgs.Apply = $true
    $installerArgs.ReportPath = Join-Path $runResolved 'portrait-install-qa.json'
    & $installer @installerArgs | Out-Null
    foreach ($row in $renderAuditRows) {
        $projectDir = Join-Path $pendingResolved ([string]$row.project_name)
        $landscapePath = Join-Path $projectDir '成品封面图.png'
        $portraitPath = Join-Path $projectDir '成品竖版封面图.png'
        if (-not (Test-Path -LiteralPath $landscapePath -PathType Leaf) -or -not (Test-Path -LiteralPath $portraitPath -PathType Leaf)) {
            throw "PORTRAIT_BACKFILL_INSTALL_FAILED: dual cover is incomplete: $projectDir"
        }
        $canonicalCount = @(Get-ChildItem -LiteralPath $projectDir -File | Where-Object { $_.Name -in @('成品封面图.png', '成品竖版封面图.png') }).Count
        if ($canonicalCount -ne 2) { throw "PORTRAIT_BACKFILL_INSTALL_FAILED: expected two canonical covers: $projectDir" }
        $installedHash = (Get-FileHash -LiteralPath $portraitPath -Algorithm SHA256).Hash
        if ($installedHash -ne [string]$row.generated_sha256) { throw "PORTRAIT_BACKFILL_INSTALL_FAILED: portrait hash mismatch: $portraitPath" }
        $installedRows.Add([pscustomobject]@{
            project_name = [string]$row.project_name
            landscape = $landscapePath
            portrait = $portraitPath
            portrait_sha256 = $installedHash
            canonical_cover_count = $canonicalCount
            status = 'PASS'
        })
    }
    foreach ($project in $noCoverProjects) {
        $unexpectedPortrait = Join-Path (Join-Path $pendingResolved $project) '成品竖版封面图.png'
        if (Test-Path -LiteralPath $unexpectedPortrait -PathType Leaf) { throw "PORTRAIT_BACKFILL_INSTALL_FAILED: no-cover project was modified: $unexpectedPortrait" }
    }
}

$reportPath = Join-Path $runResolved 'portrait-backfill-audit.json'
$report = [ordered]@{
    schema = 'avatar-portrait-backfill-v1'
    status = 'PASS'
    mode = if ($Apply) { 'apply' } else { 'dry-run' }
    batch_run_dir = $batchResolved
    pending_root = $pendingResolved
    selected_count = $selectedProjects.Count
    no_cover_count = $noCoverProjects.Count
    selected_projects = @($selectedProjects)
    untouched_no_cover_projects = @($noCoverProjects)
    rendered = @($renderAuditRows)
    installed = @($installedRows)
}
$report | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $reportPath -Encoding utf8NoBOM
[ordered]@{ status = 'PASS'; mode = $report.mode; selected = $selectedProjects.Count; untouched_no_cover = $noCoverProjects.Count; report = $reportPath } | ConvertTo-Json -Compress
