param(
    [Parameter(Mandatory = $true)] [string]$InputPath,
    [Parameter(Mandatory = $true)] [string]$OutputDir
)

$ErrorActionPreference = 'Stop'
$scriptRoot = Split-Path -Parent $MyInvocation.MyCommand.Path
$tagScript = Join-Path $scriptRoot 'simple-provenance.py'
if (-not (Test-Path -LiteralPath $tagScript -PathType Leaf)) { throw "Missing helper: $tagScript" }
$pythonCommand = Get-Command python -ErrorAction SilentlyContinue
if (-not $pythonCommand) { throw 'Python is required for the provenance tag.' }

$inputItem = Get-Item -LiteralPath $InputPath
if ($inputItem.PSIsContainer) {
    $images = @(Get-ChildItem -LiteralPath $inputItem.FullName -File |
        Where-Object Extension -match '^\.(png|jpg|jpeg)$' |
        Sort-Object Name)
}
else {
    if ($inputItem.Extension -notmatch '^\.(png|jpg|jpeg)$') { throw "Unsupported image: $($inputItem.FullName)" }
    $images = @($inputItem)
}
if ($images.Count -eq 0) { throw 'No PNG or JPEG images were found.' }

$resolvedOutput = [System.IO.Path]::GetFullPath($OutputDir)
if ($inputItem.PSIsContainer -and $resolvedOutput -eq [System.IO.Path]::GetFullPath($inputItem.FullName)) {
    throw 'OutputDir must be separate from the input directory; originals are never overwritten.'
}
New-Item -ItemType Directory -Path $resolvedOutput -Force | Out-Null
$recordsDir = Join-Path $resolvedOutput 'provenance-records'
New-Item -ItemType Directory -Path $recordsDir -Force | Out-Null

$items = [System.Collections.Generic.List[object]]::new()
foreach ($image in $images) {
    $destination = Join-Path $resolvedOutput $image.Name
    if ([System.IO.Path]::GetFullPath($destination) -eq [System.IO.Path]::GetFullPath($image.FullName)) {
        throw "Refusing to overwrite source image: $($image.FullName)"
    }
    $beforeHash = (Get-FileHash -LiteralPath $image.FullName -Algorithm SHA256).Hash
    $assetId = $beforeHash.Substring(0, 16)
    $recordPath = Join-Path $recordsDir "$($image.BaseName).provenance.json"
    $toolOutput = & $pythonCommand.Source -X utf8 $tagScript embed $image.FullName --output $destination --asset-id $assetId --json-output $recordPath 2>&1
    if ($LASTEXITCODE -ne 0) { throw "Provenance tag failed for $($image.FullName): $toolOutput" }
    $record = Get-Content -LiteralPath $recordPath -Raw | ConvertFrom-Json
    $items.Add([pscustomobject]@{
        source = $image.FullName
        output = (Get-Item -LiteralPath $destination).FullName
        record = (Get-Item -LiteralPath $recordPath).FullName
        asset_id = $record.asset_id
        found = $record.verification.found
        pixels_reencoded = $record.pixels_reencoded
        sha256_before = $record.sha256_before
        sha256_after = $record.sha256_after
    })
}

$manifest = [ordered]@{
    scheme = 'medical-ppt-container-tag-v1'
    input = $inputItem.FullName
    output = $resolvedOutput
    originals_overwritten = $false
    count = $items.Count
    items = $items
}
$manifestPath = Join-Path $resolvedOutput 'provenance-manifest.json'
$manifest | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $manifestPath -Encoding UTF8
$manifest
