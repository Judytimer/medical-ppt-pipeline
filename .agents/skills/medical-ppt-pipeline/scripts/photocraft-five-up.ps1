param(
    [Parameter(Mandatory = $true)] [string]$Slide1,
    [Parameter(Mandatory = $true)] [string]$Slide2,
    [Parameter(Mandatory = $true)] [string]$Slide3,
    [Parameter(Mandatory = $true)] [string]$Slide4,
    [Parameter(Mandatory = $true)] [string]$Slide5,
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

foreach ($path in @($Slide1, $Slide2, $Slide3, $Slide4, $Slide5, $Background, $PhotoCraftCli)) {
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { throw "LOCAL_FALLBACK: required file does not exist: $path" }
}

$outputParent = Split-Path -Parent $OutputPath
if ($outputParent) { New-Item -ItemType Directory -Path $outputParent -Force | Out-Null }

function Json([hashtable]$Value) { $Value | ConvertTo-Json -Compress -Depth 12 }
$titleFontSize = Get-PhotoCraftTitleFontSize -Text $Title -MaxWidth 940 -MaxSize 48 -MinSize 24
$arguments = [System.Collections.Generic.List[string]]::new()
$arguments.Add('run')
$arguments.Add('--new')
$arguments.Add((Json @{ width = 1200; height = 1600; background = '#eef7fb'; name = 'photocraft-five-up' }))

function Add-Command([string]$Id, [hashtable]$Params) {
    $arguments.Add('--cmd')
    $arguments.Add($Id)
    if ($null -ne $Params) { $arguments.Add('--params'); $arguments.Add((Json $Params)) }
}

function Add-Card([string]$Slide, [int]$X, [int]$Y, [int]$Width, [int]$Height, [string]$Name) {
    $right = $X + $Width
    $bottom = $Y + $Height
    Add-Command 'shape.create' @{ kind = 'roundedRect'; rect = @(($X + 10), ($Y + 14), $Width, $Height); radii = 20; fill = '#263238'; name = "$Name 阴影" }
    Add-Command 'layer.setProps' @{ opacity = 0.24 }
    Add-Command 'shape.create' @{ kind = 'roundedRect'; rect = @($X, $Y, $Width, $Height); radii = 20; fill = '#ffffff'; name = "$Name 圆角蒙版" }
    Add-Command 'file.placeEmbedded' @{ path = (Get-Item -LiteralPath $Slide).FullName; fit = $false; smartObject = $true; center = @(($X + ($Width / 2)), ($Y + ($Height / 2))) }
    Add-Command 'edit.transform' @{ quad = @(@($X, $Y), @($right, $Y), @($right, $bottom), @($X, $bottom)); interpolation = 'bicubic' }
    Add-Command 'layer.setProps' @{ clipped = $true; name = $Name }
}

Add-Command 'file.placeEmbedded' @{ path = (Get-Item -LiteralPath $Background).FullName; fit = $false; smartObject = $true; center = @(600, 800) }
Add-Card -Slide $Slide1 -X 20 -Y 40 -Width 1160 -Height 653 -Name '页面1'
Add-Command 'type.create' @{ x = 100; y = 775; box = @(100, 730, 1000, 118); text = $Title; name = '标题'; align = 'center'; font = 'FangSong'; size = $titleFontSize; color = '#111111' }
Add-Card -Slide $Slide2 -X 20 -Y 885 -Width 570 -Height 321 -Name '页面2'
Add-Card -Slide $Slide3 -X 610 -Y 885 -Width 570 -Height 321 -Name '页面3'
Add-Card -Slide $Slide4 -X 20 -Y 1240 -Width 570 -Height 321 -Name '页面4'
Add-Card -Slide $Slide5 -X 610 -Y 1240 -Width 570 -Height 321 -Name '页面5'

if (-not $DisableBadge) {
    Add-Command 'shape.create' @{ kind = 'roundedRect'; rect = @(1128, 48, 60, 122); radii = 4; fill = '#263238'; name = '印章阴影' }
    Add-Command 'layer.setProps' @{ opacity = 0.28 }
    Add-Command 'shape.create' @{ kind = 'roundedRect'; rect = @(1120, 40, 60, 122); radii = 4; fill = '#d63031'; name = '状态印章' }
    Add-Command 'type.create' @{ x = 1124; y = 54; box = @(1124, 54, 52, 100); text = (($BadgeText.ToCharArray()) -join "`n"); name = '状态印章文字'; align = 'center'; font = 'Microsoft YaHei'; size = 34; color = '#ffffff' }
}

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
    Layout = 'layout5-native-geometry-v1'
    TitleFontSize = $titleFontSize
    PhotoCraftCli = (Get-Item -LiteralPath $PhotoCraftCli).FullName
}
