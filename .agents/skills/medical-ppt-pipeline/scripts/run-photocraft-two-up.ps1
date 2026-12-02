param(
    [Parameter(Mandatory = $true)] [string]$InputPpt,
    [Parameter(Mandatory = $true)] [string]$Background,
    [Parameter(Mandatory = $true)] [string]$OutputDir,
    [string]$BadgeText = '成品',
    [switch]$DisableBadge,
    [switch]$DisableProvenanceTag,
    [switch]$EnvironmentValidated,
    [switch]$CompactOutput,
    [string]$AccountId,
    [string]$PhotoCraftCli,
    [string]$TitleOverride,
    [string]$CopyrightExclusionCatalog
)

$ErrorActionPreference = 'Stop'
$scriptRoot = Split-Path -Parent $MyInvocation.MyCommand.Path
$exportScript = Join-Path $scriptRoot 'export-ppt-slides.ps1'
$composeTwoScript = Join-Path $scriptRoot 'photocraft-two-up.ps1'
$composeTailScript = Join-Path $scriptRoot 'photocraft-three-up-32.ps1'
$composeThreeScript = Join-Path $scriptRoot 'photocraft-three-up-native32.ps1'
$composeFiveScript = Join-Path $scriptRoot 'photocraft-five-up.ps1'
$routeHelper = Join-Path $scriptRoot 'layout-route.ps1'
$provenanceScript = Join-Path $scriptRoot 'simple-provenance.py'
$titleFitHelper = Join-Path $scriptRoot 'title-fit.ps1'
$accountFingerprintScript = Join-Path $scriptRoot 'apply-account-slide-fingerprint.ps1'
$titleUtils = Join-Path $scriptRoot 'ppt-title-utils.ps1'
$copyrightHelper = Join-Path $scriptRoot 'copyright-exclusions.ps1'

foreach ($path in @($InputPpt, $Background, $exportScript, $composeTwoScript, $composeTailScript, $composeThreeScript, $composeFiveScript, $routeHelper, $titleFitHelper)) {
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { throw "LOCAL_FALLBACK: required file does not exist: $path" }
}
if (-not (Test-Path -LiteralPath $copyrightHelper -PathType Leaf)) { throw "COPYRIGHT_EXCLUSION_CONFIG_MISSING: $copyrightHelper" }
. $copyrightHelper
if (-not $CopyrightExclusionCatalog) { $CopyrightExclusionCatalog = Get-DefaultCopyrightExclusionCatalogPath }
$copyrightCatalog = Import-CopyrightExclusionCatalog -Path $CopyrightExclusionCatalog
Assert-NotCopyrightExcluded -Value ([IO.Path]::GetFileName($InputPpt)) -Catalog $copyrightCatalog -Context 'PhotoCraft input filename' | Out-Null
if ($TitleOverride) { Assert-NotCopyrightExcluded -Value $TitleOverride -Catalog $copyrightCatalog -Context 'PhotoCraft title override' | Out-Null }
. $titleFitHelper
. $routeHelper
if (-not (Test-Path -LiteralPath $titleUtils -PathType Leaf)) { throw "LOCAL_FALLBACK: ppt-title-utils.ps1 is missing: $titleUtils" }
. $titleUtils

$provenanceEnabled = -not $DisableProvenanceTag
if ($provenanceEnabled) {
    if (-not (Test-Path -LiteralPath $provenanceScript -PathType Leaf)) { throw "LOCAL_FALLBACK: provenance helper does not exist: $provenanceScript" }
    $pythonCommand = Get-Command python -ErrorAction SilentlyContinue
    if (-not $pythonCommand) { throw 'LOCAL_FALLBACK: Python is required for the provenance tag.' }
}

function Add-ProvenanceTag {
    param([Parameter(Mandatory = $true)] [string]$ImagePath)
    if (-not $provenanceEnabled) { return [pscustomobject]@{ enabled = $false; reason = 'disabled_by_user' } }
    $beforeHash = (Get-FileHash -Algorithm SHA256 -LiteralPath $ImagePath).Hash
    $assetId = $beforeHash.Substring(0, 16)
    $recordsDir = Join-Path $OutputDir 'provenance-records'
    New-Item -ItemType Directory -Path $recordsDir -Force | Out-Null
    $baseName = [System.IO.Path]::GetFileNameWithoutExtension($ImagePath)
    $extension = [System.IO.Path]::GetExtension($ImagePath)
    $recordPath = Join-Path $recordsDir "$baseName.provenance.json"
    $temporaryPath = Join-Path (Split-Path -Parent $ImagePath) "$baseName.tagged.tmp$extension"
    $toolOutput = & $pythonCommand.Source -X utf8 $provenanceScript embed $ImagePath --output $temporaryPath --asset-id $assetId --json-output $recordPath 2>&1
    if ($LASTEXITCODE -ne 0) {
        if (Test-Path -LiteralPath $temporaryPath) { Remove-Item -LiteralPath $temporaryPath -Force }
        throw "LOCAL_FALLBACK: provenance tag failed: $toolOutput"
    }
    Move-Item -LiteralPath $temporaryPath -Destination $ImagePath -Force
    $record = Get-Content -LiteralPath $recordPath -Raw | ConvertFrom-Json
    return [pscustomobject]@{
        enabled = $true
        scheme = $record.scheme
        asset_id = $record.asset_id
        found = $record.verification.found
        pixels_reencoded = $record.pixels_reencoded
        record = (Get-Item -LiteralPath $recordPath).FullName
        sha256_before = $record.sha256_before
        sha256_after = $record.sha256_after
    }
}

function Assert-OutputImage {
    param([Parameter(Mandatory = $true)] [string]$Path)
    $image = [Drawing.Image]::FromFile($Path)
    try {
        if ($image.Width -ne 1200 -or $image.Height -ne 1600) { throw "LOCAL_FALLBACK: output has unexpected size: $Path" }
    }
    finally { $image.Dispose() }
}

function Add-OutputRecord {
    param(
        [Parameter(Mandatory = $true)] [string]$OutputPath,
        [Parameter(Mandatory = $true)] [int[]]$Pages,
        [Parameter(Mandatory = $true)] [string]$Layout,
        [bool]$TailOverlap = $false
    )
    Assert-OutputImage -Path $OutputPath
    $provenance = Add-ProvenanceTag -ImagePath $OutputPath
    $outputItem = Get-Item -LiteralPath $OutputPath
    $records.Add([pscustomobject]@{
        file = $outputItem.Name
        pages = $Pages
        bytes = $outputItem.Length
        sha256 = (Get-FileHash -Algorithm SHA256 -LiteralPath $OutputPath).Hash
        dimensions = '1200x1600'
        layout = $Layout
        tail_overlap = $TailOverlap
        provenance_tag = $provenance
    })
}

Add-Type -AssemblyName System.Drawing
$backgroundImage = [Drawing.Image]::FromFile($Background)
try {
    if ($backgroundImage.Width -ne 1200 -or $backgroundImage.Height -ne 1600) {
        throw "LOCAL_FALLBACK: background must be 1200x1600; got $($backgroundImage.Width)x$($backgroundImage.Height)."
    }
}
finally { $backgroundImage.Dispose() }

New-Item -ItemType Directory -Path $OutputDir -Force | Out-Null
$slidesDir = Join-Path $OutputDir 'slides'
$outputsDir = Join-Path $OutputDir 'outputs'
New-Item -ItemType Directory -Path $slidesDir, $outputsDir -Force | Out-Null

$render = & $exportScript -InputPpt $InputPpt -OutputDir $slidesDir -Width 1600 -Height 900 -NormalizeTo16x9
$route = Get-MedicalPptCollageRoute -SlideCount $render.SlideCount

$slides = @(Get-ChildItem -LiteralPath $slidesDir -File |
    Where-Object { $_.Extension -match '^\.(png|jpg|jpeg)$' } |
    Sort-Object { if ($_.BaseName -match '(\d+)$') { [int]$matches[1] } else { [int]::MaxValue } })
if ($slides.Count -ne $render.SlideCount) { throw "LOCAL_FALLBACK: exported $($slides.Count) slide images for $($render.SlideCount) slides." }

$accountVariantRecord = [ordered]@{ enabled = $false; reason = 'single_account_or_not_requested' }
if (-not [string]::IsNullOrWhiteSpace($AccountId)) {
    if (-not (Test-Path -LiteralPath $accountFingerprintScript -PathType Leaf)) { throw "LOCAL_FALLBACK: account fingerprint helper does not exist: $accountFingerprintScript" }
    $variantDir = Join-Path $OutputDir 'slides-account-variant'
    $variantManifest = Join-Path $variantDir 'account-slide-fingerprint.json'
    $variant = & $accountFingerprintScript -InputPath $slidesDir -OutputDir $variantDir -AccountId $AccountId -ManifestPath $variantManifest
    if ($variant.status -ne 'PASS' -or [int]$variant.count -ne $render.SlideCount) { throw "LOCAL_FALLBACK: account slide fingerprint QA failed: $variantManifest" }
    $slides = @(Get-ChildItem -LiteralPath $variantDir -File |
        Where-Object { $_.Extension -match '^\.(png|jpg|jpeg)$' } |
        Sort-Object { if ($_.BaseName -match '(\d+)$') { [int]$matches[1] } else { [int]::MaxValue } })
    if ($slides.Count -ne $render.SlideCount) { throw "LOCAL_FALLBACK: account variant contains $($slides.Count) slides for $($render.SlideCount) source slides." }
    $accountVariantRecord = [ordered]@{
        enabled = $true
        scheme = [string]$variant.scheme
        account_id = $AccountId
        manifest = (Get-Item -LiteralPath $variantManifest).FullName
        count = [int]$variant.count
        status = [string]$variant.status
        purpose = [string]$variant.purpose
    }
}

$inputItem = Get-Item -LiteralPath $InputPpt
# 文件名里常带日期、年份、尾部序号；统一清洗后再做硬校验，不合格直接判 REVIEW。
$displayBaseName = if ([string]::IsNullOrWhiteSpace($TitleOverride)) {
    Normalize-PptTitle $inputItem.BaseName $inputItem.BaseName
} else {
    $TitleOverride.Trim()
}
$titleVerdict = Assert-PptTitle $displayBaseName
if (-not $titleVerdict.ok) { throw "TITLE_INVALID: $($titleVerdict.code): $displayBaseName ($InputPpt)" }
$title = "$displayBaseName｜$($render.SlideCount)页"
$records = [System.Collections.Generic.List[object]]::new()
$outputNumber = 0

if ($route.layout -eq 'layout2') {
    $hasThreeUpTail = ($render.SlideCount % 2) -ne 0
    $pairSlideLimit = if ($hasThreeUpTail) { $render.SlideCount - 3 } else { $render.SlideCount }
    for ($index = 0; $index -lt $pairSlideLimit; $index += 2) {
        $outputNumber++
        $outputPath = Join-Path $outputsDir ('拼图_{0:D3}.png' -f $outputNumber)
        $arguments = @{
            Slide1 = $slides[$index].FullName; Slide2 = $slides[$index + 1].FullName
            Background = $Background; OutputPath = $outputPath; Title = $title; BadgeText = $BadgeText
        }
        if ($DisableBadge) { $arguments.DisableBadge = $true }
        if ($PhotoCraftCli) { $arguments.PhotoCraftCli = $PhotoCraftCli }
        & $composeTwoScript @arguments | Out-Null
        Add-OutputRecord -OutputPath $outputPath -Pages @(($index + 1), ($index + 2)) -Layout 'layout2'
    }
    if ($hasThreeUpTail) {
        $outputNumber++
        $tailIndex = $render.SlideCount - 3
        $outputPath = Join-Path $outputsDir ('拼图_{0:D3}.png' -f $outputNumber)
        $arguments = @{
            Slide1 = $slides[$tailIndex].FullName; Slide2 = $slides[$tailIndex + 1].FullName; Slide3 = $slides[$tailIndex + 2].FullName
            Background = $Background; OutputPath = $outputPath; Title = $title; BadgeText = $BadgeText
        }
        if ($DisableBadge) { $arguments.DisableBadge = $true }
        if ($PhotoCraftCli) { $arguments.PhotoCraftCli = $PhotoCraftCli }
        & $composeTailScript @arguments | Out-Null
        Add-OutputRecord -OutputPath $outputPath -Pages @(($tailIndex + 1), ($tailIndex + 2), ($tailIndex + 3)) -Layout 'layout3-2-tail-hybrid'
    }
    $expected = [int][math]::Floor($render.SlideCount / 2)
}
elseif ($route.layout -eq 'layout3-2') {
    $expected = [int][math]::Ceiling($render.SlideCount / 3.0)
    for ($group = 0; $group -lt $expected; $group++) {
        $start = $group * 3
        $tailOverlap = $false
        if (($group -eq ($expected - 1)) -and (($render.SlideCount % 3) -ne 0)) {
            $start = $render.SlideCount - 3
            $tailOverlap = $true
        }
        $outputNumber++
        $outputPath = Join-Path $outputsDir ('拼图_{0:D3}.png' -f $outputNumber)
        $arguments = @{
            Slide1 = $slides[$start].FullName; Slide2 = $slides[$start + 1].FullName; Slide3 = $slides[$start + 2].FullName
            Background = $Background; OutputPath = $outputPath; Title = $title; BadgeText = $BadgeText
        }
        if ($DisableBadge) { $arguments.DisableBadge = $true }
        if ($PhotoCraftCli) { $arguments.PhotoCraftCli = $PhotoCraftCli }
        & $composeThreeScript @arguments | Out-Null
        Add-OutputRecord -OutputPath $outputPath -Pages @(($start + 1), ($start + 2), ($start + 3)) -Layout 'layout3-2' -TailOverlap $tailOverlap
    }
}
else {
    $expected = [int][math]::Ceiling($render.SlideCount / 5.0)
    for ($group = 0; $group -lt $expected; $group++) {
        $start = $group * 5
        $tailOverlap = $false
        if (($group -eq ($expected - 1)) -and (($render.SlideCount % 5) -ne 0)) {
            $start = $render.SlideCount - 5
            $tailOverlap = $true
        }
        $outputNumber++
        $outputPath = Join-Path $outputsDir ('拼图_{0:D3}.png' -f $outputNumber)
        $arguments = @{
            Slide1 = $slides[$start].FullName; Slide2 = $slides[$start + 1].FullName; Slide3 = $slides[$start + 2].FullName
            Slide4 = $slides[$start + 3].FullName; Slide5 = $slides[$start + 4].FullName
            Background = $Background; OutputPath = $outputPath; Title = $title; BadgeText = $BadgeText
        }
        if ($DisableBadge) { $arguments.DisableBadge = $true }
        if ($PhotoCraftCli) { $arguments.PhotoCraftCli = $PhotoCraftCli }
        & $composeFiveScript @arguments | Out-Null
        Add-OutputRecord -OutputPath $outputPath -Pages @(($start + 1), ($start + 2), ($start + 3), ($start + 4), ($start + 5)) -Layout 'layout5' -TailOverlap $tailOverlap
    }
}

if ($records.Count -ne $expected) { throw "LOCAL_FALLBACK: expected $expected outputs but generated $($records.Count)." }

$status = if ($EnvironmentValidated) { 'TECHNICAL_READY' } else { 'FIRST_BATCH_READY' }
$titleFontSize = if ($route.layout -eq 'layout3-2') {
    Get-PhotoCraftVerticalTitleFontSize -Text $title -MaxHeight 1400 -MaxSize 48 -MinSize 20
} elseif ($route.layout -eq 'layout5') {
    Get-PhotoCraftTitleFontSize -Text $title -MaxWidth 940 -MaxSize 48 -MinSize 24
} else {
    Get-PhotoCraftTitleFontSize -Text $title -MaxWidth 1000 -MaxSize 48 -MinSize 24
}

$runRecord = [ordered]@{
    status = $status
    executor = "photocraft-local-$($route.layout)-auto-route-v1"
    input = $inputItem.FullName
    input_sha256 = (Get-FileHash -Algorithm SHA256 -LiteralPath $inputItem.FullName).Hash
    slides = $render.SlideCount
    aspect_ratio = $render.AspectRatio
    aspect_adapter = [ordered]@{
        normalized_to_16x9 = [bool]$render.NormalizedTo16x9
        mode = [string]$render.Normalization
        lint = if ($render.NormalizedTo16x9) { 'LINT_NON16X9_LETTERBOX_ADAPTER' } else { $null }
    }
    route = [ordered]@{ layout = $route.layout; group_size = $route.group_size; rule = $route.rule; teacher_style = $route.teacher_style }
    background = (Get-Item -LiteralPath $Background).FullName
    background_sha256 = (Get-FileHash -Algorithm SHA256 -LiteralPath $Background).Hash
    title_base = $displayBaseName
    title_override_applied = -not [string]::IsNullOrWhiteSpace($TitleOverride)
    title = $title
    title_fit = [ordered]@{
        single_line = ($route.layout -ne 'layout3-2')
        orientation = if ($route.layout -eq 'layout3-2') { 'vertical-single-column' } else { 'horizontal-single-line' }
        font = 'FangSong'
        font_size = $titleFontSize
    }
    badge = if ($DisableBadge) { $null } else { $BadgeText }
    tail_policy = if ($route.layout -eq 'layout2') { 'odd-last-three-no-overlap' } else { 'last-group-backfills-from-end-to-keep-layout-full' }
    provenance_tag = if ($provenanceEnabled) {
        [ordered]@{ enabled = $true; scheme = 'medical-ppt-container-tag-v1' }
    } else {
        [ordered]@{ enabled = $false; reason = 'disabled_by_user' }
    }
    account_slide_variant = $accountVariantRecord
    outputs = $records
    content_review = 'SKIPPED_BY_USER; ORIGINAL_COPYRIGHT_CONFIRMED'
    scope_note = '执行确定性技术检查；原创版权确认沿用。'
}

$runRecord | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath (Join-Path $OutputDir 'local-run.json') -Encoding UTF8
if ($CompactOutput) {
    [pscustomobject]@{
        status = $status
        executor = $runRecord.executor
        slides = $render.SlideCount
        layout = $route.layout
        output_count = $records.Count
        account_variant = [bool]$accountVariantRecord.enabled
        account_id = if ($accountVariantRecord.enabled) { $AccountId } else { $null }
        record = (Join-Path $OutputDir 'local-run.json')
    }
} else {
    $runRecord
}
