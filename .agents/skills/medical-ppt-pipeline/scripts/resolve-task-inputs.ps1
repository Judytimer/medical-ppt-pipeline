param(
    [string]$InputDir = 'F:\医疗\10.14\1014更新',
    [Parameter(Mandatory = $true)] [string]$OutputManifest,
    [ValidateRange(0, 100000)] [int]$ExpectedCount = 0,
    [string[]]$ExpectedNames = @(),
    [string]$TaskWorkspace = (Get-Location).Path,
    [string]$CopyrightExclusionCatalog,
    [switch]$DisableControlledDiscovery,
    [switch]$CompactOutput
)

$ErrorActionPreference = 'Stop'
$copyrightHelper = Join-Path $PSScriptRoot 'copyright-exclusions.ps1'
if (-not (Test-Path -LiteralPath $copyrightHelper -PathType Leaf)) { throw "COPYRIGHT_EXCLUSION_CONFIG_MISSING: $copyrightHelper" }
. $copyrightHelper
if (-not $CopyrightExclusionCatalog) { $CopyrightExclusionCatalog = Get-DefaultCopyrightExclusionCatalogPath }
$copyrightCatalog = Import-CopyrightExclusionCatalog -Path $CopyrightExclusionCatalog

$preferredRoot = 'F:\医疗\10.14\1014更新'
$activeSubdirectory = 'QQ新下载解压-20261022'
$excludedDirectories = @('【已归档-勿重复加工】', '【重复文件备份-20261024】')
$checkedPaths = [System.Collections.Generic.List[string]]::new()
$rootCandidates = [System.Collections.Generic.List[string]]::new()
$requestedFull = [IO.Path]::GetFullPath($InputDir).TrimEnd('\')
$rootCandidates.Add($requestedFull)

if (-not (Test-Path -LiteralPath $requestedFull -PathType Container) -and -not $DisableControlledDiscovery) {
    $requestedParent = Split-Path -Parent $requestedFull
    $requestedLeaf = Split-Path -Leaf $requestedFull
    if ($requestedParent) { $rootCandidates.Add((Join-Path $requestedParent $requestedLeaf)) }
    $rootCandidates.Add('F:\医疗\10.14\1014更新')
    if ($TaskWorkspace -and (Test-Path -LiteralPath $TaskWorkspace -PathType Container)) {
        $workspaceFull = (Resolve-Path -LiteralPath $TaskWorkspace).Path.TrimEnd('\')
        $rootCandidates.Add((Join-Path $workspaceFull '10.14\1014更新'))
        $rootCandidates.Add((Join-Path $workspaceFull '1014更新'))
    }
}

$inputRoot = $null
foreach ($candidate in @($rootCandidates | Select-Object -Unique)) {
    $candidateFull = [IO.Path]::GetFullPath($candidate).TrimEnd('\')
    $checkedPaths.Add($candidateFull)
    if (Test-Path -LiteralPath $candidateFull -PathType Container) {
        $inputRoot = (Resolve-Path -LiteralPath $candidateFull).Path.TrimEnd('\')
        break
    }
}
if (-not $inputRoot) {
    throw "INPUT_BLOCKED: original material root was not found. Checked only: $(@($checkedPaths) -join '; '). Provide an exact readable path; do not search the whole disk."
}

$manifestFull = [IO.Path]::GetFullPath($OutputManifest)
if ($manifestFull -eq $inputRoot -or $manifestFull.StartsWith($inputRoot + '\', [StringComparison]::OrdinalIgnoreCase)) {
    throw 'INPUT_BLOCKED: OutputManifest must be outside the source input directory.'
}

$files = @()
if ($ExpectedNames.Count -gt 0) {
    $normalizedExpected = @($ExpectedNames | ForEach-Object { [IO.Path]::GetFileName([string]$_) } | Sort-Object -Unique)
    if ($normalizedExpected.Count -ne $ExpectedNames.Count) {
        throw 'INPUT_BLOCKED: ExpectedNames contains duplicates or ambiguous paths.'
    }

    $candidateFiles = [System.Collections.Generic.List[object]]::new()
    @(Get-ChildItem -LiteralPath $inputRoot -File | Where-Object Extension -in @('.pptx', '.ppt')) | ForEach-Object {
        $candidateFiles.Add($_)
    }
    $activeRoot = Join-Path $inputRoot $activeSubdirectory
    if (Test-Path -LiteralPath $activeRoot -PathType Container) {
        @(Get-ChildItem -LiteralPath $activeRoot -Recurse -File -ErrorAction Stop |
            Where-Object Extension -in @('.pptx', '.ppt')) | ForEach-Object {
            $candidateFiles.Add($_)
        }
    }

    $selected = [System.Collections.Generic.List[object]]::new()
    foreach ($expectedName in $normalizedExpected) {
        $matches = @($candidateFiles | Where-Object { $_.Name.Equals($expectedName, [StringComparison]::OrdinalIgnoreCase) })
        if ($matches.Count -eq 0) {
            throw "INPUT_BLOCKED: expected existing PPT was not found under the confirmed source root or active source subtree: $expectedName"
        }
        $matchRows = @($matches | ForEach-Object {
            [pscustomobject]@{
                file = $_
                sha256 = (Get-FileHash -LiteralPath $_.FullName -Algorithm SHA256).Hash
                rank = if ($_.DirectoryName -eq $inputRoot) { 0 } else { 1 }
            }
        })
        $hashGroups = @($matchRows | Group-Object sha256)
        if ($hashGroups.Count -gt 1) {
            $paths = @($matchRows | ForEach-Object { $_.file.FullName }) -join '; '
            throw "INPUT_BLOCKED: multiple different files have the expected name '$expectedName': $paths"
        }
        $chosen = @($matchRows | Sort-Object rank, @{ Expression = { $_.file.FullName.Length } }, @{ Expression = { $_.file.FullName } })[0]
        $selected.Add([pscustomobject]@{
            file = $chosen.file
            aliases = @($matchRows | Where-Object { $_.file.FullName -ne $chosen.file.FullName } | ForEach-Object { $_.file.FullName })
        })
    }
    $files = @($selected)
} else {
    $files = @(Get-ChildItem -LiteralPath $inputRoot -File |
        Where-Object Extension -in @('.pptx', '.ppt') |
        Sort-Object Name |
        ForEach-Object { [pscustomobject]@{ file = $_; aliases = @() } })
}

$copyrightExclusions = [Collections.Generic.List[object]]::new()
$eligibleFiles = [Collections.Generic.List[object]]::new()
foreach ($entry in $files) {
    $match = Find-CopyrightExclusionMatch -Value $entry.file.Name -Catalog $copyrightCatalog
    if ($null -eq $match) {
        $eligibleFiles.Add($entry)
        continue
    }
    $copyrightExclusions.Add([pscustomobject]@{
        name = $entry.file.Name
        path = $entry.file.FullName
        match_type = $match.match_type
        matched_titles = @($match.matched_titles)
    })
}
if ($ExpectedNames.Count -gt 0 -and $copyrightExclusions.Count -gt 0) {
    $blocked = @($copyrightExclusions | ForEach-Object { "$($_.name) -> $(@($_.matched_titles) -join ' / ')" }) -join '; '
    throw "COPYRIGHT_EXCLUDED: explicitly requested PPT is on the exclusion catalog: $blocked; catalog=$($copyrightCatalog.catalog_id); source=$($copyrightCatalog.source_url)"
}
$files = @($eligibleFiles)

if ($files.Count -eq 0) {
    if ($copyrightExclusions.Count -gt 0) {
        throw "COPYRIGHT_EXCLUDED: every discovered PPT matched catalog $($copyrightCatalog.catalog_id); source=$($copyrightCatalog.source_url)"
    }
    throw "INPUT_BLOCKED: no existing .pptx or .ppt files were found in the specified directory: $inputRoot"
}
if ($ExpectedCount -gt 0 -and $files.Count -ne $ExpectedCount) {
    throw "INPUT_BLOCKED: expected $ExpectedCount existing PPT file(s), found $($files.Count) in $inputRoot. Do not create files to fill the gap."
}

$actualNames = @($files | ForEach-Object { $_.file.Name })
if ($ExpectedNames.Count -gt 0) {
    $nameDiff = @(Compare-Object $normalizedExpected @($actualNames | Sort-Object -Unique))
    if ($nameDiff.Count -gt 0) {
        $detail = @($nameDiff | ForEach-Object { "$($_.SideIndicator)$($_.InputObject)" }) -join '; '
        throw "INPUT_BLOCKED: exact input filenames do not match. Differences: $detail"
    }
}

$rows = [System.Collections.Generic.List[object]]::new()
for ($index = 0; $index -lt $files.Count; $index++) {
    $file = $files[$index].file
    $rows.Add([pscustomobject]@{
        order = $index + 1
        name = $file.Name
        path = $file.FullName
        bytes = $file.Length
        sha256 = (Get-FileHash -LiteralPath $file.FullName -Algorithm SHA256).Hash
        identical_aliases = @($files[$index].aliases)
    })
}

$manifestParent = Split-Path -Parent $manifestFull
if ($manifestParent) { New-Item -ItemType Directory -Path $manifestParent -Force | Out-Null }
$manifest = [ordered]@{
    schema_version = 2
    status = 'INPUT_READY'
    created_at_utc = (Get-Date).ToUniversalTime().ToString('o')
    preferred_original_material_root = $preferredRoot
    input_root = $inputRoot
    active_source_subdirectory = $activeSubdirectory
    excluded_directories = $excludedDirectories
    checked_root_paths = @($checkedPaths)
    controlled_discovery = -not $DisableControlledDiscovery
    recursive_search = ($ExpectedNames.Count -gt 0)
    expected_count = if ($ExpectedCount -gt 0) { $ExpectedCount } else { $null }
    expected_names = @($ExpectedNames)
    copyright_exclusion_catalog = [ordered]@{ catalog_id=[string]$copyrightCatalog.catalog_id; source_url=[string]$copyrightCatalog.source_url; path=[string]$copyrightCatalog.resolved_path; title_count=[int]$copyrightCatalog.title_count }
    skipped_copyright_count = $copyrightExclusions.Count
    copyright_exclusions = @($copyrightExclusions)
    file_count = $rows.Count
    files = $rows
    mutation_allowed = $false
    create_ppt_allowed = $false
}
$manifest | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $manifestFull -Encoding utf8NoBOM

if ($CompactOutput) {
    [pscustomobject]@{
        status = 'INPUT_READY'
        file_count = $rows.Count
        copyright_excluded = $copyrightExclusions.Count
        manifest = $manifestFull
        names = @($rows.name)
    }
} else {
    $manifest
}
