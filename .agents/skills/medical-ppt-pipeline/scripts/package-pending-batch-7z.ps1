param(
    [Parameter(Mandatory = $true)] [string]$BatchFolder,
    [string]$OutputDir = 'F:\医疗\医疗拼图\待发布',
    [string]$BusinessRoot = 'F:\医疗\医疗拼图',
    [string[]]$Accounts = @('ppt赶稿库', '星盏PPT', '莹点PPT', '小贴纸PPT', 'PPT救急包'),
    [string]$SemanticSelectionPath,
    [string]$CopyrightExclusionCatalog,
    [string]$ArchiveName,
    [switch]$VerifyExisting
)

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.IO.Compression.FileSystem
$copyrightHelper = Join-Path $PSScriptRoot 'copyright-exclusions.ps1'
if (-not (Test-Path -LiteralPath $copyrightHelper -PathType Leaf)) { throw "COPYRIGHT_EXCLUSION_CONFIG_MISSING: $copyrightHelper" }
. $copyrightHelper
if (-not $CopyrightExclusionCatalog) { $CopyrightExclusionCatalog = Get-DefaultCopyrightExclusionCatalogPath }
$copyrightCatalog = Import-CopyrightExclusionCatalog -Path $CopyrightExclusionCatalog

function Assert-Leaf([string]$Value, [string]$Label) {
    if ([string]::IsNullOrWhiteSpace($Value) -or [IO.Path]::GetFileName($Value) -cne $Value -or $Value -in @('.', '..')) { throw "PACKAGE_BLOCKED: invalid ${Label}: $Value" }
}
function Find-7Zip {
    $command = Get-Command 7z.exe, 7z, 7za.exe, 7za -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($command) { return $command.Source }
    foreach ($candidate in @('C:\Program Files\7-Zip\7z.exe', 'C:\Program Files (x86)\7-Zip\7z.exe')) { if (Test-Path -LiteralPath $candidate -PathType Leaf) { return $candidate } }
    throw 'PACKAGE_BLOCKED: 7-Zip command was not found.'
}

Assert-Leaf $BatchFolder 'batch folder'
$business = (Resolve-Path -LiteralPath $BusinessRoot).Path.TrimEnd('\')
$pendingRoot = Join-Path $business '待发布'
if (-not (Test-Path -LiteralPath $pendingRoot -PathType Container)) { throw "PACKAGE_BLOCKED: pending root not found: $pendingRoot" }
$accounts = @($Accounts | ForEach-Object { [string]$_ } | Select-Object -Unique)
if ($accounts.Count -eq 0) { throw 'PACKAGE_BLOCKED: account set is empty.' }
foreach ($account in $accounts) { Assert-Leaf $account 'account id' }
$requested = @{}
$selectionMode = 'deterministic_all'
if ($SemanticSelectionPath) {
    $selection = Get-Content -LiteralPath $SemanticSelectionPath -Raw -Encoding UTF8 | ConvertFrom-Json
    if ([string]$selection.schema -ne 'medical-ppt-semantic-selection-v1' -or [string]$selection.decision_source -ne 'gpt_semantic' -or [string]$selection.batch_folder -ne $BatchFolder) { throw 'PACKAGE_BLOCKED: invalid semantic selection contract.' }
    foreach ($project in @($selection.projects)) {
        $account = [string]$project.account_id; $name = [string]$project.project_name
        if ($account -notin $accounts) { throw "PACKAGE_BLOCKED: unknown selected account: $account" }
        Assert-Leaf $name 'selected project'
        Assert-NotCopyrightExcluded -Value $name -Catalog $copyrightCatalog -Context 'pending package project' | Out-Null
        $requested["$account/$name"] = $true
    }
    if ($requested.Count -eq 0) { throw 'PACKAGE_BLOCKED: semantic selection is empty.' }
    $selectionMode = 'gpt_semantic_selection'
}

$projectRows = [Collections.Generic.List[object]]::new()
$sourceFiles = [Collections.Generic.List[object]]::new()
foreach ($account in $accounts) {
    $batchRoot = Join-Path (Join-Path $pendingRoot $account) $BatchFolder
    if (-not (Test-Path -LiteralPath $batchRoot -PathType Container)) {
        if ($selectionMode -eq 'deterministic_all') { throw "PACKAGE_BLOCKED: expected batch root missing: $batchRoot" }
        continue
    }
    foreach ($project in @(Get-ChildItem -LiteralPath $batchRoot -Directory | Sort-Object Name)) {
        $key = "$account/$($project.Name)"
        if ($selectionMode -eq 'gpt_semantic_selection' -and -not $requested.ContainsKey($key)) { continue }
        Assert-NotCopyrightExcluded -Value $project.Name -Catalog $copyrightCatalog -Context 'pending package project' | Out-Null
        $files = @(Get-ChildItem -LiteralPath $project.FullName -Recurse -File | Sort-Object FullName)
        if ($files.Count -eq 0) { throw "PACKAGE_BLOCKED: project has no files: $($project.FullName)" }
        $projectRows.Add([pscustomobject]@{ account_id = $account; project_name = $project.Name; path = $project.FullName; file_count = $files.Count })
        foreach ($file in $files) {
            $relative = $file.FullName.Substring($pendingRoot.Length).TrimStart('\').Replace('\', '/')
            $sourceFiles.Add([pscustomobject]@{ relative_path = $relative; bytes = $file.Length; sha256 = (Get-FileHash -LiteralPath $file.FullName -Algorithm SHA256).Hash })
        }
    }
}
if ($selectionMode -eq 'gpt_semantic_selection') {
    $missing = @($requested.Keys | Where-Object { -not @($projectRows | ForEach-Object { "$($_.account_id)/$($_.project_name)" }).Contains($_) })
    if ($missing.Count) { throw "PACKAGE_BLOCKED: selected projects do not exist: $($missing -join '; ')" }
}
if ($projectRows.Count -eq 0 -or $sourceFiles.Count -eq 0) { throw 'PACKAGE_BLOCKED: no project files selected.' }

New-Item -ItemType Directory -Force -Path $OutputDir | Out-Null
$output = (Resolve-Path -LiteralPath $OutputDir).Path.TrimEnd('\')
if (-not $ArchiveName) { $ArchiveName = "$BatchFolder-$((Get-Date).ToString('yyyyMMdd-HHmmss')).zip" }
if ([IO.Path]::GetFileName($ArchiveName) -cne $ArchiveName -or [IO.Path]::GetExtension($ArchiveName).ToLowerInvariant() -ne '.zip') { throw "PACKAGE_BLOCKED: invalid archive name: $ArchiveName" }
$archivePath = Join-Path $output $ArchiveName
$archiveExists = Test-Path -LiteralPath $archivePath -PathType Leaf
if ($archiveExists -and -not $VerifyExisting) { throw "PACKAGE_BLOCKED: archive already exists: $archivePath" }
if (-not $archiveExists -and $VerifyExisting) { throw "PACKAGE_BLOCKED: archive to verify does not exist: $archivePath" }
$sevenZip = Find-7Zip
$relativeProjectRoots = @($projectRows | ForEach-Object { "$($_.account_id)\$BatchFolder\$($_.project_name)" })

if (-not $archiveExists) {
    Push-Location $pendingRoot
    try {
        # Explicit UTF-8 entry names are required for Chinese account and
        # project folders; otherwise a structurally valid ZIP can fail the
        # deterministic manifest comparison on another Windows code page.
        & $sevenZip a -tzip $archivePath @relativeProjectRoots -mx=5 -mcu=on -y -bso0 -bsp0 | Out-Null
        if ($LASTEXITCODE -ne 0) { throw "PACKAGE_BLOCKED: 7-Zip create failed with exit code $LASTEXITCODE" }
    } finally { Pop-Location }
}
& $sevenZip t $archivePath -bso0 -bsp0 | Out-Null
if ($LASTEXITCODE -ne 0) { throw "PACKAGE_QA_FAIL: 7-Zip test failed with exit code $LASTEXITCODE" }

$zip = [IO.Compression.ZipFile]::OpenRead($archivePath)
try { $actualNames = @($zip.Entries | Where-Object { -not $_.FullName.EndsWith('/') } | ForEach-Object { $_.FullName.Replace('\', '/') } | Sort-Object) } finally { $zip.Dispose() }
$expectedNames = @($sourceFiles | ForEach-Object relative_path | Sort-Object)
$missing = @(Compare-Object -ReferenceObject $expectedNames -DifferenceObject $actualNames | Where-Object SideIndicator -eq '<=' | Select-Object -ExpandProperty InputObject)
$unexpected = @(Compare-Object -ReferenceObject $expectedNames -DifferenceObject $actualNames | Where-Object SideIndicator -eq '=>' | Select-Object -ExpandProperty InputObject)
$manifestPath = Join-Path $output 'package-manifest.json'
$qaPath = Join-Path $output 'package-qa.json'
$manifest = [ordered]@{ schema = 'medical-ppt-pending-package-v1'; created_at = (Get-Date).ToString('o'); batch_folder = $BatchFolder; selection_mode = $selectionMode; semantic_selection = $SemanticSelectionPath; pending_root = $pendingRoot; archive = $archivePath; archive_sha256 = (Get-FileHash -LiteralPath $archivePath -Algorithm SHA256).Hash; projects = @($projectRows); files = @($sourceFiles) }
$qa = [ordered]@{ schema = 'medical-ppt-pending-package-qa-v1'; checked_at = (Get-Date).ToString('o'); archive = $archivePath; seven_zip_test = 'PASS'; expected_file_count = $expectedNames.Count; archived_file_count = $actualNames.Count; missing_entries = $missing; unexpected_entries = $unexpected; status = if ($missing.Count -eq 0 -and $unexpected.Count -eq 0) { 'PASS' } else { 'FAIL' } }
$manifest | ConvertTo-Json -Depth 12 | Set-Content -LiteralPath $manifestPath -Encoding utf8NoBOM
$qa | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $qaPath -Encoding utf8NoBOM
if ($qa.status -ne 'PASS') { throw "PACKAGE_QA_FAIL: manifest mismatch. See $qaPath" }
[pscustomobject]@{ status = 'PASS'; archive = $archivePath; projects = $projectRows.Count; files = $sourceFiles.Count; manifest = $manifestPath; qa = $qaPath } | ConvertTo-Json -Compress
