param(
    [Parameter(Mandatory = $true)]
    [string]$ManifestPath,

    [string]$BusinessRoot = 'F:\医疗\医疗拼图',

    [string]$Account = 'ppt赶稿库',

    [string]$PendingRootOverride,

    [string]$ArchiveRootOverride,

    [string]$RunDir,

    [string]$ReportPath,

    [string]$OutputName = '成品封面图.png',

    [string[]]$ProtectedProjectNames = @('待发布2'),

    [string]$CopyrightExclusionCatalog,

    [int]$CoverWidth = 1200,

    [int]$CoverHeight = 1600,

    [switch]$Apply
)

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Drawing
Add-Type -AssemblyName System.IO.Compression.FileSystem
$copyrightHelper = Join-Path $PSScriptRoot 'copyright-exclusions.ps1'
if (-not (Test-Path -LiteralPath $copyrightHelper -PathType Leaf)) { throw "COPYRIGHT_EXCLUSION_CONFIG_MISSING: $copyrightHelper" }
. $copyrightHelper
if (-not $CopyrightExclusionCatalog) { $CopyrightExclusionCatalog = Get-DefaultCopyrightExclusionCatalogPath }
$copyrightCatalog = Import-CopyrightExclusionCatalog -Path $CopyrightExclusionCatalog

function Resolve-ManifestPath {
    param([string]$Value, [string]$BaseDirectory)
    if ([IO.Path]::IsPathRooted($Value)) {
        return (Resolve-Path -LiteralPath $Value).Path
    }
    return (Resolve-Path -LiteralPath (Join-Path $BaseDirectory $Value)).Path
}

function Normalize-CoverTitle {
    param([string]$Value)
    if ($null -eq $Value) { return '' }
    return (($Value.ToLowerInvariant() -replace '\s+', '') -replace '[“”"''《》【】\[\]（）()，,。\.：:；;、·—_\-]', '')
}

function Get-PptTitleCandidates {
    param([string]$PptPath)
    $archive = $null
    try {
        $archive = [IO.Compression.ZipFile]::OpenRead($PptPath)
        $entries = @(
            $archive.Entries |
                Where-Object { $_.FullName -match '^ppt/slides/slide([12])\.xml$' } |
                Sort-Object { [int]([regex]::Match($_.FullName, 'slide(\d+)\.xml').Groups[1].Value) }
        )
        $values = [Collections.Generic.List[string]]::new()
        foreach ($entry in $entries) {
            $stream = $null
            $reader = $null
            try {
                $stream = $entry.Open()
                $reader = [IO.StreamReader]::new($stream)
                [xml]$xml = $reader.ReadToEnd()
            } finally {
                if ($reader) { $reader.Dispose() }
                elseif ($stream) { $stream.Dispose() }
            }
            $ns = [Xml.XmlNamespaceManager]::new($xml.NameTable)
            $ns.AddNamespace('p', 'http://schemas.openxmlformats.org/presentationml/2006/main')
            $ns.AddNamespace('a', 'http://schemas.openxmlformats.org/drawingml/2006/main')
            foreach ($shape in $xml.SelectNodes('//p:sp', $ns)) {
                $runs = @($shape.SelectNodes('.//a:t', $ns) | ForEach-Object { [string]$_.InnerText })
                $value = (($runs -join '') -replace '\s+', ' ').Trim()
                if ($value -and $value.Length -ge 3 -and $value.Length -le 100) {
                    $values.Add($value)
                }
            }
        }
        return @($values | Select-Object -Unique)
    } finally {
        if ($archive) { $archive.Dispose() }
    }
}

function Add-Warning {
    param([Collections.Generic.List[string]]$Warnings, [string]$Value)
    if (-not $Warnings.Contains($Value)) { $Warnings.Add($Value) }
}

$manifest = (Resolve-Path -LiteralPath $ManifestPath).Path
$manifestDir = Split-Path -Parent $manifest
if (-not $RunDir) { $RunDir = $manifestDir }
New-Item -ItemType Directory -Force -Path $RunDir | Out-Null
if (-not $ReportPath) {
    $ReportPath = Join-Path $RunDir $(if ($Apply) { 'cover-install-qa.json' } else { 'cover-install-dry-run.json' })
}

$raw = Get-Content -LiteralPath $manifest -Raw | ConvertFrom-Json
$items = if ($raw -is [Array]) {
    @($raw)
} elseif ($null -ne $raw.PSObject.Properties['items']) {
    @($raw.items)
} else {
    @($raw)
}
if ($items.Count -eq 0) { throw 'Cover batch manifest contains no items.' }
if (@($items | Where-Object { $null -eq $_ }).Count -gt 0) { throw 'Cover batch manifest contains null items.' }

$businessResolved = (Resolve-Path -LiteralPath $BusinessRoot).Path.TrimEnd('\')
$pendingOverrideResolved = if ($PendingRootOverride) { (Resolve-Path -LiteralPath $PendingRootOverride).Path.TrimEnd('\') } else { $null }
$archiveOverrideResolved = if ($ArchiveRootOverride) { (Resolve-Path -LiteralPath $ArchiveRootOverride).Path.TrimEnd('\') } else { $null }
$rows = [Collections.Generic.List[object]]::new()
$blockingErrors = [Collections.Generic.List[string]]::new()
$seenDestinations = @{}

foreach ($item in $items) {
    $projectName = [string]$item.project_name
    $displayTitle = [string]$item.display_title
    $state = ([string]$item.business_state).ToLowerInvariant()
    $rowErrors = [Collections.Generic.List[string]]::new()
    $warnings = [Collections.Generic.List[string]]::new()

    if (-not $projectName) { $rowErrors.Add('MISSING_PROJECT_NAME') }
    if (-not $displayTitle) { $rowErrors.Add('MISSING_DISPLAY_TITLE') }
    if ($state -notin @('pending', 'archive')) { $rowErrors.Add('INVALID_BUSINESS_STATE') }
    if ($projectName -and ([IO.Path]::GetFileName($projectName) -cne $projectName -or $projectName -in @('.', '..'))) {
        $rowErrors.Add('INVALID_PROJECT_NAME')
    }
    if ($ProtectedProjectNames -ccontains $projectName) { $rowErrors.Add('PROTECTED_PROJECT') }
    if ($projectName -and $null -ne (Find-CopyrightExclusionMatch -Value $projectName -Catalog $copyrightCatalog)) { $rowErrors.Add('COPYRIGHT_EXCLUDED_PROJECT') }
    if ($displayTitle -and $null -ne (Find-CopyrightExclusionMatch -Value $displayTitle -Catalog $copyrightCatalog)) { $rowErrors.Add('COPYRIGHT_EXCLUDED_TITLE') }

    $sourcePpt = $null
    $coverPath = $null
    try { if ($item.source_ppt) { $sourcePpt = Resolve-ManifestPath ([string]$item.source_ppt) $manifestDir } else { $rowErrors.Add('MISSING_SOURCE_PPT') } }
    catch { $rowErrors.Add('SOURCE_PPT_NOT_FOUND') }
    if ($sourcePpt -and $null -ne (Find-CopyrightExclusionMatch -Value ([IO.Path]::GetFileName($sourcePpt)) -Catalog $copyrightCatalog)) { $rowErrors.Add('COPYRIGHT_EXCLUDED_SOURCE') }
    try { if ($item.cover_path) { $coverPath = Resolve-ManifestPath ([string]$item.cover_path) $manifestDir } else { $rowErrors.Add('MISSING_COVER_PATH') } }
    catch { $rowErrors.Add('COVER_NOT_FOUND') }

    # A final project folder is keyed by its rendered source file.  The
    # human-readable cover title can differ, but its install target cannot.
    # Reject positional/semantic-plan drift before any cover is copied.
    if ($sourcePpt -and $projectName) {
        $expectedProjectName = [IO.Path]::GetFileNameWithoutExtension([string]$sourcePpt)
        if ($projectName -cne $expectedProjectName) { $rowErrors.Add('PROJECT_SOURCE_NAME_MISMATCH') }
    }

    $stateFolder = if ($state -eq 'pending') { '待发布' } elseif ($state -eq 'archive') { '归档' } else { $null }
    $accountRoot = if ($state -eq 'pending' -and $pendingOverrideResolved) {
        $pendingOverrideResolved
    } elseif ($state -eq 'archive' -and $archiveOverrideResolved) {
        $archiveOverrideResolved
    } elseif ($stateFolder) {
        Join-Path (Join-Path $businessResolved $stateFolder) $Account
    } else { $null }
    $projectDir = if ($accountRoot -and $projectName) { Join-Path $accountRoot $projectName } else { $null }
    $destination = if ($projectDir) { Join-Path $projectDir $OutputName } else { $null }

    if ($accountRoot -and -not (Test-Path -LiteralPath $accountRoot -PathType Container)) { $rowErrors.Add('ACCOUNT_ROOT_NOT_FOUND') }
    if ($projectDir -and -not (Test-Path -LiteralPath $projectDir -PathType Container)) { $rowErrors.Add('PROJECT_NOT_FOUND_EXACT') }
    if ($destination) {
        $key = $destination.ToLowerInvariant()
        if ($seenDestinations.ContainsKey($key)) { $rowErrors.Add('DUPLICATE_DESTINATION_IN_MANIFEST') }
        else { $seenDestinations[$key] = $true }
    }

    $sourceHash = $null
    $width = $null
    $height = $null
    if ($coverPath) {
        try {
            $image = [Drawing.Image]::FromFile($coverPath)
            try { $width = $image.Width; $height = $image.Height } finally { $image.Dispose() }
            if ($width -ne $CoverWidth -or $height -ne $CoverHeight) { $rowErrors.Add('COVER_SIZE_MISMATCH') }
            $sourceHash = (Get-FileHash -LiteralPath $coverPath -Algorithm SHA256).Hash
        } catch { $rowErrors.Add('COVER_READ_FAILED') }
    }

    $titleCandidates = @()
    if ($sourcePpt) {
        try {
            $titleCandidates = @(Get-PptTitleCandidates -PptPath $sourcePpt)
            $normalizedDisplay = Normalize-CoverTitle $displayTitle
            $foundOnTitleSlides = @($titleCandidates | Where-Object {
                $normalizedCandidate = Normalize-CoverTitle $_
                $normalizedCandidate -eq $normalizedDisplay -or
                    ($normalizedDisplay -and $normalizedCandidate.Contains($normalizedDisplay))
            }).Count -gt 0
            if (-not $foundOnTitleSlides) { Add-Warning $warnings 'DISPLAY_TITLE_NOT_FOUND_ON_FIRST_TWO_SLIDES' }

            $sourceStem = [IO.Path]::GetFileNameWithoutExtension($sourcePpt).Trim()
            if ((Normalize-CoverTitle $sourceStem) -ne $normalizedDisplay) {
                Add-Warning $warnings 'SOURCE_FILENAME_TITLE_MISMATCH'
            }
            if ((Normalize-CoverTitle $sourceStem) -ne (Normalize-CoverTitle $projectName)) {
                Add-Warning $warnings 'PROJECT_SOURCE_FILENAME_MISMATCH'
            }
        } catch { $rowErrors.Add('PPT_TITLE_READ_FAILED') }
    }

    $existingHash = $null
    $plannedAction = 'install'
    if ($destination -and (Test-Path -LiteralPath $destination -PathType Leaf)) {
        $existingHash = (Get-FileHash -LiteralPath $destination -Algorithm SHA256).Hash
        $plannedAction = if ($existingHash -eq $sourceHash) { 'skip_same_hash' } else { 'replace_with_backup' }
    }

    $row = [ordered]@{
        project_name = $projectName
        display_title = $displayTitle
        business_state = $state
        source_ppt = $sourcePpt
        cover_path = $coverPath
        destination = $destination
        width = $width
        height = $height
        source_sha256 = $sourceHash
        existing_sha256 = $existingHash
        title_page_candidates = @($titleCandidates)
        warnings = @($warnings)
        errors = @($rowErrors)
        planned_action = $plannedAction
        applied_action = $null
        destination_sha256 = $null
        cover_count = $null
        collage_count = $null
        expected_collage_count = if ($null -ne $item.expected_collage_count) { [int]$item.expected_collage_count } else { $null }
        backup = $null
        superseded_variants = @()
        qa_status = if ($rowErrors.Count) { 'FAIL' } elseif ($warnings.Count) { 'PASS_WITH_WARNINGS' } else { 'PASS' }
    }
    $rows.Add([pscustomobject]$row)
    foreach ($errorCode in $rowErrors) { $blockingErrors.Add("${projectName}:$errorCode") }
}

if ($blockingErrors.Count -eq 0 -and $Apply) {
    foreach ($row in $rows) {
        $destination = $row.destination
        $projectDir = Split-Path -Parent $destination
        $backup = $null
        if ($row.planned_action -eq 'skip_same_hash') {
            $row.applied_action = 'skipped_same_hash'
        } elseif ($row.planned_action -eq 'replace_with_backup') {
            $backupDir = Join-Path $RunDir (Join-Path 'replaced-business-covers' (Join-Path $row.business_state $row.project_name))
            New-Item -ItemType Directory -Force -Path $backupDir | Out-Null
            $outputStem = [IO.Path]::GetFileNameWithoutExtension($OutputName)
            $outputExtension = [IO.Path]::GetExtension($OutputName)
            $backup = Join-Path $backupDir ("{0}_旧版_{1}{2}" -f $outputStem, (Get-Date -Format 'yyyyMMdd-HHmmssfff'), $outputExtension)
            Copy-Item -LiteralPath $destination -Destination $backup
            Copy-Item -LiteralPath $row.cover_path -Destination $destination -Force
            $row.applied_action = 'replaced_with_backup'
        } else {
            Copy-Item -LiteralPath $row.cover_path -Destination $destination
            $row.applied_action = 'installed'
        }
        $row.backup = $backup

        $variantRecords = [Collections.Generic.List[object]]::new()
        $variants = @(Get-ChildItem -LiteralPath $projectDir -File | Where-Object { $_.Name -match '^成品封面图_.+\.png$' })
        foreach ($variant in $variants) {
            $variantBackupDir = Join-Path $RunDir (Join-Path 'superseded-business-cover-variants' (Join-Path $row.business_state $row.project_name))
            New-Item -ItemType Directory -Force -Path $variantBackupDir | Out-Null
            $variantBackup = Join-Path $variantBackupDir $variant.Name
            if (Test-Path -LiteralPath $variantBackup -PathType Leaf) {
                $existingBackupHash = (Get-FileHash -LiteralPath $variantBackup -Algorithm SHA256).Hash
                $variantHash = (Get-FileHash -LiteralPath $variant.FullName -Algorithm SHA256).Hash
                if ($existingBackupHash -ne $variantHash) {
                    $variantBackup = Join-Path $variantBackupDir ("{0}_{1}{2}" -f $variant.BaseName, (Get-Date -Format 'yyyyMMdd-HHmmssfff'), $variant.Extension)
                }
            }
            Copy-Item -LiteralPath $variant.FullName -Destination $variantBackup -Force
            Remove-Item -LiteralPath $variant.FullName -Force
            $variantRecords.Add([pscustomobject]@{ removed = $variant.FullName; backup = $variantBackup })
        }
        $row.superseded_variants = @($variantRecords)

        $row.destination_sha256 = (Get-FileHash -LiteralPath $destination -Algorithm SHA256).Hash
        $row.cover_count = @(Get-ChildItem -LiteralPath $projectDir -File -Filter '成品封面图*.png').Count
        $row.collage_count = @(Get-ChildItem -LiteralPath $projectDir -File -Filter '拼图_*.png').Count
        if ($row.destination_sha256 -ne $row.source_sha256) {
            $row.errors += 'DESTINATION_HASH_MISMATCH'
        }
        if ($row.cover_count -ne 1) {
            $row.errors += 'BUSINESS_COVER_COUNT_NOT_ONE'
        }
        if ($null -ne $row.expected_collage_count -and $row.collage_count -ne $row.expected_collage_count) {
            $row.errors += 'COLLAGE_COUNT_MISMATCH'
        }
        $row.qa_status = if (@($row.errors).Count) { 'FAIL' } elseif (@($row.warnings).Count) { 'PASS_WITH_WARNINGS' } else { 'PASS' }
    }
}

$failed = @($rows | Where-Object qa_status -eq 'FAIL').Count
$warned = @($rows | Where-Object qa_status -eq 'PASS_WITH_WARNINGS').Count
$report = [ordered]@{
    version = 1
    checked_at = (Get-Date).ToString('o')
    mode = if ($Apply) { 'apply' } else { 'dry-run' }
    manifest = $manifest
    business_root = $businessResolved
    account = $Account
    item_count = $rows.Count
    failed_count = $failed
    warning_count = $warned
    status = if ($failed) { 'FAIL' } elseif ($warned) { 'PASS_WITH_WARNINGS' } else { 'PASS' }
    rows = @($rows)
}
$reportParent = Split-Path -Parent $ReportPath
if ($reportParent) { New-Item -ItemType Directory -Force -Path $reportParent | Out-Null }
$report | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $ReportPath -Encoding UTF8

$summary = [ordered]@{
    status = $report.status
    mode = $report.mode
    items = $rows.Count
    failed = $failed
    warnings = $warned
    installed = @($rows | Where-Object applied_action -eq 'installed').Count
    replaced = @($rows | Where-Object applied_action -eq 'replaced_with_backup').Count
    skipped_same_hash = @($rows | Where-Object applied_action -eq 'skipped_same_hash').Count
    report = (Resolve-Path -LiteralPath $ReportPath).Path
}
$summary | ConvertTo-Json -Compress

if ($blockingErrors.Count -gt 0) {
    throw "Cover batch preflight failed: $($blockingErrors -join '; ')"
}
if ($Apply -and $failed -gt 0) {
    throw "Cover batch installation QA failed. See $ReportPath"
}
