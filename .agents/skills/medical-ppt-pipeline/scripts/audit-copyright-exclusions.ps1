param(
    [string[]]$Roots = @(
        'F:\医疗\10.14\1014更新\QQ新下载解压-20261022',
        'F:\医疗\医疗拼图\待发布'
    ),
    [Parameter(Mandatory = $true)][string]$OutputPath,
    [string]$CopyrightExclusionCatalog,
    [switch]$CompactOutput
)

$ErrorActionPreference = 'Stop'
$copyrightHelper = Join-Path $PSScriptRoot 'copyright-exclusions.ps1'
if (-not (Test-Path -LiteralPath $copyrightHelper -PathType Leaf)) { throw "COPYRIGHT_EXCLUSION_CONFIG_MISSING: $copyrightHelper" }
. $copyrightHelper
if (-not $CopyrightExclusionCatalog) { $CopyrightExclusionCatalog = Get-DefaultCopyrightExclusionCatalogPath }
$catalog = Import-CopyrightExclusionCatalog -Path $CopyrightExclusionCatalog

$resolvedRoots = [Collections.Generic.List[string]]::new()
$matches = [Collections.Generic.List[object]]::new()
foreach ($root in @($Roots | Select-Object -Unique)) {
    if (-not (Test-Path -LiteralPath $root -PathType Container)) { throw "COPYRIGHT_AUDIT_BLOCKED: root not found: $root" }
    $resolved = (Resolve-Path -LiteralPath $root).Path.TrimEnd('\')
    $resolvedRoots.Add($resolved)

    foreach ($file in @(Get-ChildItem -LiteralPath $resolved -Recurse -File -ErrorAction Stop | Where-Object { $_.Extension.ToLowerInvariant() -in @('.ppt', '.pptx') })) {
        $match = Find-CopyrightExclusionMatch -Value $file.Name -Catalog $catalog
        if ($null -ne $match) {
            $matches.Add([pscustomobject]@{
                kind='source_file'; name=$file.Name; path=$file.FullName; match_type=$match.match_type; matched_titles=@($match.matched_titles)
            })
        }
    }
    foreach ($directory in @(Get-ChildItem -LiteralPath $resolved -Recurse -Directory -ErrorAction Stop)) {
        $match = Find-CopyrightExclusionMatch -Value $directory.Name -Catalog $catalog
        if ($null -ne $match) {
            $matches.Add([pscustomobject]@{
                kind='project_directory'; name=$directory.Name; path=$directory.FullName; match_type=$match.match_type; matched_titles=@($match.matched_titles)
            })
        }
    }
}

$deduplicated = @($matches | Sort-Object kind,path -Unique)
$output = [IO.Path]::GetFullPath($OutputPath)
$parent = Split-Path -Parent $output
if ($parent) { New-Item -ItemType Directory -Path $parent -Force | Out-Null }
$report = [ordered]@{
    schema='medical-ppt-copyright-exclusion-audit-v1'
    status=$(if($deduplicated.Count -eq 0){'PASS'}else{'EXCLUSIONS_FOUND'})
    audited_at_utc=(Get-Date).ToUniversalTime().ToString('o')
    roots=@($resolvedRoots)
    catalog=[ordered]@{ catalog_id=[string]$catalog.catalog_id; source_url=[string]$catalog.source_url; observed_at=[string]$catalog.observed_at; title_count=[int]$catalog.title_count; path=[string]$catalog.resolved_path }
    match_count=$deduplicated.Count
    matches=$deduplicated
    mutation_performed=$false
}
$report | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $output -Encoding utf8NoBOM
if ($CompactOutput) {
    [pscustomobject]@{ status=$report.status; matches=$deduplicated.Count; report=$output; catalog_id=[string]$catalog.catalog_id }
} else { $report }
