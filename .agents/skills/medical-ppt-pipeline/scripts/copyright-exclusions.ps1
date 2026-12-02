$ErrorActionPreference = 'Stop'

function Get-DefaultCopyrightExclusionCatalogPath {
    return (Join-Path (Split-Path -Parent $PSScriptRoot) 'assets\copyright-exclusions\workbuddy-infringing-titles-20261130-v1.json')
}

function ConvertTo-CopyrightStrictKey {
    param([Parameter(Mandatory = $true)][AllowEmptyString()][string]$Value)
    $leaf = [IO.Path]::GetFileName($Value.Trim())
    if ([IO.Path]::GetExtension($leaf).ToLowerInvariant() -in @('.ppt', '.pptx')) {
        $leaf = [IO.Path]::GetFileNameWithoutExtension($leaf)
    }
    $normalized = $leaf.Normalize([Text.NormalizationForm]::FormKC).ToLowerInvariant()
    return [regex]::Replace($normalized, '[\p{P}\p{Z}\p{S}]', '')
}

function ConvertTo-CopyrightVariantKey {
    param([Parameter(Mandatory = $true)][AllowEmptyString()][string]$Value)
    $leaf = [IO.Path]::GetFileName($Value.Trim())
    if ([IO.Path]::GetExtension($leaf).ToLowerInvariant() -in @('.ppt', '.pptx')) {
        $leaf = [IO.Path]::GetFileNameWithoutExtension($leaf)
    }
    $normalized = $leaf.Normalize([Text.NormalizationForm]::FormKC).ToLowerInvariant().Trim()
    # Page counts, downloader copy suffixes and trailing PPT/version numbers are
    # packaging metadata, not semantic title differences.
    $normalized = [regex]::Replace($normalized, '[\(\[（【]\s*\d+\s*页\s*[\)\]）】]', '')
    $normalized = [regex]::Replace($normalized, '\s*[\(\[（【]\s*\d+\s*[\)\]）】]\s*$', '')
    $normalized = [regex]::Replace($normalized, '\s*[-_－—]*\s*(副本|copy)\s*\d*\s*$', '', [Text.RegularExpressions.RegexOptions]::IgnoreCase)
    $normalized = [regex]::Replace($normalized, '\s*ppt\s*\d*\s*$', '', [Text.RegularExpressions.RegexOptions]::IgnoreCase)
    $normalized = [regex]::Replace($normalized, '(?<=[\p{L}\p{IsCJKUnifiedIdeographs}])\d{1,3}\s*$', '')
    return [regex]::Replace($normalized, '[\p{P}\p{Z}\p{S}]', '')
}

function Import-CopyrightExclusionCatalog {
    param([string]$Path = (Get-DefaultCopyrightExclusionCatalogPath))
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        throw "COPYRIGHT_EXCLUSION_CONFIG_MISSING: $Path"
    }
    $resolved = (Resolve-Path -LiteralPath $Path).Path
    $catalog = Get-Content -LiteralPath $resolved -Raw -Encoding UTF8 | ConvertFrom-Json
    if ([string]$catalog.schema -ne 'medical-ppt-copyright-exclusion-catalog-v1') {
        throw "COPYRIGHT_EXCLUSION_CONFIG_INVALID: unsupported schema in $resolved"
    }
    $titles = @($catalog.titles | ForEach-Object { ([string]$_).Trim() } | Where-Object { $_ })
    if ($titles.Count -eq 0 -or $titles.Count -ne [int]$catalog.title_count) {
        throw "COPYRIGHT_EXCLUSION_CONFIG_INVALID: title_count does not match titles in $resolved"
    }
    if (@($titles | Sort-Object -Unique).Count -ne $titles.Count) {
        throw "COPYRIGHT_EXCLUSION_CONFIG_INVALID: duplicate literal titles in $resolved"
    }
    $catalog | Add-Member -NotePropertyName resolved_path -NotePropertyValue $resolved -Force
    return $catalog
}

function Find-CopyrightExclusionMatch {
    param(
        [Parameter(Mandatory = $true)][AllowEmptyString()][string]$Value,
        [Parameter(Mandatory = $true)]$Catalog
    )
    $strictKey = ConvertTo-CopyrightStrictKey $Value
    $variantKey = ConvertTo-CopyrightVariantKey $Value
    if (-not $strictKey -and -not $variantKey) { return $null }
    $strictMatches = @($Catalog.titles | Where-Object { (ConvertTo-CopyrightStrictKey ([string]$_)) -eq $strictKey })
    $variantMatches = @($Catalog.titles | Where-Object { (ConvertTo-CopyrightVariantKey ([string]$_)) -eq $variantKey })
    $matchType = if ($strictMatches.Count -gt 0) { 'normalized_exact' } elseif ($variantMatches.Count -gt 0) { 'recognized_filename_variant' } else { $null }
    if (-not $matchType) { return $null }
    $matchedTitles = if ($strictMatches.Count -gt 0) { $strictMatches } else { $variantMatches }
    return [pscustomobject]@{
        excluded = $true
        input_value = $Value
        match_type = $matchType
        matched_titles = @($matchedTitles | Select-Object -Unique)
        strict_key = $strictKey
        variant_key = $variantKey
        catalog_id = [string]$Catalog.catalog_id
        source_url = [string]$Catalog.source_url
    }
}

function Assert-NotCopyrightExcluded {
    param(
        [Parameter(Mandatory = $true)][AllowEmptyString()][string]$Value,
        [Parameter(Mandatory = $true)]$Catalog,
        [string]$Context = 'input'
    )
    $match = Find-CopyrightExclusionMatch -Value $Value -Catalog $Catalog
    if ($null -ne $match) {
        $matched = @($match.matched_titles) -join ' / '
        throw "COPYRIGHT_EXCLUDED: $Context '$Value' matches '$matched' via $($match.match_type); catalog=$($match.catalog_id); source=$($match.source_url)"
    }
    return $true
}
