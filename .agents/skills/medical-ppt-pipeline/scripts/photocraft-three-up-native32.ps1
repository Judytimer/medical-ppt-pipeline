param(
    [Parameter(Mandatory = $true)] [string]$Slide1,
    [Parameter(Mandatory = $true)] [string]$Slide2,
    [Parameter(Mandatory = $true)] [string]$Slide3,
    [Parameter(Mandatory = $true)] [string]$Background,
    [Parameter(Mandatory = $true)] [string]$OutputPath,
    [Parameter(Mandatory = $true)] [string]$Title,
    [string]$BadgeText = '成品',
    [switch]$DisableBadge,
    [string]$PhotoCraftCli
)

$ErrorActionPreference = 'Stop'
$scriptRoot = Split-Path -Parent $MyInvocation.MyCommand.Path
$titleFitHelper = Join-Path $scriptRoot 'title-fit.ps1'
if (-not (Test-Path -LiteralPath $titleFitHelper -PathType Leaf)) { throw "LOCAL_FALLBACK: title fit helper does not exist: $titleFitHelper" }
. $titleFitHelper

if (-not $PhotoCraftCli) { $PhotoCraftCli = $env:PHOTOCRAFT_CLI }
if (-not $PhotoCraftCli) {
    $command = Get-Command 'photocraft-cli.exe' -ErrorAction SilentlyContinue
    if ($command) { $PhotoCraftCli = $command.Source }
}
if (-not $PhotoCraftCli) {
    $knownPortable = 'C:\Users\Administrator\Documents\Codex\2026-10-17\ca\work\photocraft-0.9.0\portable\photocraft-0.9.0-windows-x64-portable\photocraft-cli.exe'
    if (Test-Path -LiteralPath $knownPortable -PathType Leaf) { $PhotoCraftCli = $knownPortable }
}
if (-not $PhotoCraftCli) { throw 'LOCAL_FALLBACK: PhotoCraft CLI was not found.' }

foreach ($path in @($Slide1, $Slide2, $Slide3, $Background, $PhotoCraftCli)) {
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { throw "LOCAL_FALLBACK: required file does not exist: $path" }
}

$outputParent = Split-Path -Parent $OutputPath
if ($outputParent) { New-Item -ItemType Directory -Path $outputParent -Force | Out-Null }

function Json([hashtable]$Value) { $Value | ConvertTo-Json -Compress -Depth 12 }
$titleFontSize = Get-PhotoCraftVerticalTitleFontSize -Text $Title -MaxHeight 1400 -MaxSize 48 -MinSize 20
$verticalTitle = (($Title.ToCharArray()) -join "`n")

$arguments = [System.Collections.Generic.List[string]]::new()
$arguments.Add('run')
$arguments.Add('--new')
$arguments.Add((Json @{ width = 1200; height = 1600; background = '#eef7fb'; name = 'photocraft-three-up-native32' }))

function Add-Command([string]$Id, [hashtable]$Params) {
    $arguments.Add('--cmd')
    $arguments.Add($Id)
    if ($null -ne $Params) { $arguments.Add('--params'); $arguments.Add((Json $Params)) }
}

function Add-Card([string]$Slide, [int]$Y, [string]$Name) {
    $x = 146
    $width = 908
    $height = 511
    $right = $x + $width
    $bottom = $Y + $height
    Add-Command 'shape.create' @{ kind = 'roundedRect'; rect = @(156, ($Y + 12), $width, $height); radii = 20; fill = '#263238'; name = "$Name 阴影" }
    Add-Command 'layer.setProps' @{ opacity = 0.24 }
    Add-Command 'shape.create' @{ kind = 'roundedRect'; rect = @($x, $Y, $width, $height); radii = 20; fill = '#ffffff'; name = "$Name 圆角蒙版" }
    Add-Command 'file.placeEmbedded' @{ path = (Get-Item -LiteralPath $Slide).FullName; fit = $false; smartObject = $true; center = @(600, ($Y + ($height / 2))) }
    Add-Command 'edit.transform' @{ quad = @(@($x, $Y), @($right, $Y), @($right, $bottom), @($x, $bottom)); interpolation = 'bicubic' }
    Add-Command 'layer.setProps' @{ clipped = $true; name = $Name }
}

Add-Command 'file.placeEmbedded' @{ path = (Get-Item -LiteralPath $Background).FullName; fit = $false; smartObject = $true; center = @(600, 800) }
Add-Command 'shape.create' @{ kind = 'roundedRect'; rect = @(34, 50, 92, 1500); radii = 20; fill = '#ffffff'; name = '竖排标题浅色衬底' }
Add-Command 'layer.setProps' @{ opacity = 0.68 }
Add-Command 'type.create' @{ x = 38; y = 100; box = @(34, 80, 92, 1440); text = $verticalTitle; name = '竖排标题'; align = 'center'; font = 'FangSong'; size = $titleFontSize; color = '#111111' }

if (-not $DisableBadge) {
    Add-Command 'shape.create' @{ kind = 'roundedRect'; rect = @(1128, 48, 60, 122); radii = 4; fill = '#263238'; name = '印章阴影' }
    Add-Command 'layer.setProps' @{ opacity = 0.28 }
    Add-Command 'shape.create' @{ kind = 'roundedRect'; rect = @(1120, 40, 60, 122); radii = 4; fill = '#d63031'; name = '状态印章' }
    Add-Command 'type.create' @{ x = 1124; y = 54; box = @(1124, 54, 52, 100); text = (($BadgeText.ToCharArray()) -join "`n"); name = '状态印章文字'; align = 'center'; font = 'Microsoft YaHei'; size = 34; color = '#ffffff' }
}

Add-Card -Slide $Slide1 -Y 18 -Name '页面1'
Add-Card -Slide $Slide2 -Y 545 -Name '页面2'
Add-Card -Slide $Slide3 -Y 1072 -Name '页面3'

$arguments.Add('--out'); $arguments.Add($OutputPath)
$arguments.Add('--format'); $arguments.Add('png')
$cliOutput = & $PhotoCraftCli @arguments 2>&1
if ($LASTEXITCODE -ne 0) { throw "LOCAL_FALLBACK: PhotoCraft exited with code $LASTEXITCODE`: $cliOutput" }
if ($cliOutput -match 'font .* is not installed|fallback face') { throw "LOCAL_FALLBACK: PhotoCraft reported a font fallback: $cliOutput" }

$result = Get-Item -LiteralPath $OutputPath -ErrorAction Stop
[pscustomobject]@{
    Output = $result.FullName
    Bytes = $result.Length
    Canvas = '1200x1600'
    Layout = 'layout3-2-native-geometry-v1'
    TitleFontSize = $titleFontSize
    PhotoCraftCli = (Get-Item -LiteralPath $PhotoCraftCli).FullName
}
