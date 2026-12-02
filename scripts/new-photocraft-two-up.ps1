param(
    [Parameter(Mandatory = $true)]
    [string]$Slide1,

    [Parameter(Mandatory = $true)]
    [string]$Slide2,

    [Parameter(Mandatory = $true)]
    [string]$Background,

    [Parameter(Mandatory = $true)]
    [string]$OutputPath,

    [Parameter(Mandatory = $true)]
    [string]$Title,

    [string]$BadgeText = '成品',

    [switch]$DisableBadge,

    [string]$PhotoCraftCli = 'C:\Users\Administrator\Documents\Codex\2026-10-17\ca\work\photocraft-0.9.0\portable\photocraft-0.9.0-windows-x64-portable\photocraft-cli.exe'
)

$ErrorActionPreference = 'Stop'

foreach ($path in @($Slide1, $Slide2, $Background, $PhotoCraftCli)) {
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
        throw "Required file does not exist: $path"
    }
}

$outputParent = Split-Path -Parent $OutputPath
if ($outputParent) {
    New-Item -ItemType Directory -Path $outputParent -Force | Out-Null
}

function Json([hashtable]$Value) {
    return ($Value | ConvertTo-Json -Compress -Depth 12)
}

$top = 200
$cardWidth = 1160
$cardHeight = 653
$left = 20
$right = $left + $cardWidth
$firstBottom = $top + $cardHeight
$secondTop = 912
$secondBottom = $secondTop + $cardHeight
$shadowLeft = $left + 10
$firstShadowTop = $top + 14
$secondShadowTop = $secondTop + 14
$firstCenterY = $top + ($cardHeight / 2)
$secondCenterY = $secondTop + ($cardHeight / 2)

$arguments = [System.Collections.Generic.List[string]]::new()
$arguments.Add('run')
$arguments.Add('--new')
$arguments.Add((Json @{ width = 1200; height = 1600; background = '#eef7fb'; name = 'photocraft-two-up' }))

function Add-Command([string]$Id, [hashtable]$Params) {
    $arguments.Add('--cmd')
    $arguments.Add($Id)
    if ($null -ne $Params) {
        $arguments.Add('--params')
        $arguments.Add((Json $Params))
    }
}

# Full-canvas background. The prepared workflow background is already 1200x1600.
Add-Command 'file.placeEmbedded' @{ path = (Get-Item -LiteralPath $Background).FullName; fit = $false; smartObject = $true; center = @(600, 800) }

# The reference layout keeps the title on a pale header plate while allowing a
# small amount of the chosen background texture to show through.
Add-Command 'shape.create' @{ kind = 'rect'; rect = @(0, 0, 1200, 148); fill = '#ffffff'; name = '标题浅色衬底' }
Add-Command 'layer.setProps' @{ opacity = 0.9 }

# Title uses the total slide count, not the page range of the current collage.
Add-Command 'type.create' @{
    x = 80
    y = 72
    box = @(80, 60, 1040, 100)
    text = $Title
    name = '标题'
    align = 'center'
    font = 'FangSong'
    size = 48
    color = '#111111'
}

# Editable status badge. Pass -BadgeText '可编辑' for the alternate label, or
# -DisableBadge when no badge is wanted.
if (-not $DisableBadge) {
    Add-Command 'shape.create' @{ kind = 'roundedRect'; rect = @(1128, 48, 60, 122); radii = 4; fill = '#263238'; name = '印章阴影' }
    Add-Command 'layer.setProps' @{ opacity = 0.28 }
    Add-Command 'shape.create' @{ kind = 'roundedRect'; rect = @(1120, 40, 60, 122); radii = 4; fill = '#d63031'; name = '状态印章' }
    Add-Command 'type.create' @{
        x = 1124
        y = 54
        box = @(1124, 54, 52, 100)
        text = (($BadgeText.ToCharArray()) -join "`n")
        name = '状态印章文字'
        align = 'center'
        font = 'Microsoft YaHei'
        size = 34
        color = '#ffffff'
    }
}

# First card shadow, rounded white base, then the clipped slide.
Add-Command 'shape.create' @{ kind = 'roundedRect'; rect = @($shadowLeft, $firstShadowTop, $cardWidth, $cardHeight); radii = 20; fill = '#263238'; name = '上卡片阴影' }
Add-Command 'layer.setProps' @{ opacity = 0.24 }
Add-Command 'shape.create' @{ kind = 'roundedRect'; rect = @($left, $top, $cardWidth, $cardHeight); radii = 20; fill = '#ffffff'; name = '上卡片圆角蒙版' }
Add-Command 'file.placeEmbedded' @{ path = (Get-Item -LiteralPath $Slide1).FullName; fit = $false; smartObject = $true; center = @(600, $firstCenterY) }
Add-Command 'edit.transform' @{ quad = @(@($left, $top), @($right, $top), @($right, $firstBottom), @($left, $firstBottom)); interpolation = 'bicubic' }
Add-Command 'layer.setProps' @{ clipped = $true; name = '页面1' }

# Second card.
Add-Command 'shape.create' @{ kind = 'roundedRect'; rect = @($shadowLeft, $secondShadowTop, $cardWidth, $cardHeight); radii = 20; fill = '#263238'; name = '下卡片阴影' }
Add-Command 'layer.setProps' @{ opacity = 0.24 }
Add-Command 'shape.create' @{ kind = 'roundedRect'; rect = @($left, $secondTop, $cardWidth, $cardHeight); radii = 20; fill = '#ffffff'; name = '下卡片圆角蒙版' }
Add-Command 'file.placeEmbedded' @{ path = (Get-Item -LiteralPath $Slide2).FullName; fit = $false; smartObject = $true; center = @(600, $secondCenterY) }
Add-Command 'edit.transform' @{ quad = @(@($left, $secondTop), @($right, $secondTop), @($right, $secondBottom), @($left, $secondBottom)); interpolation = 'bicubic' }
Add-Command 'layer.setProps' @{ clipped = $true; name = '页面2' }

$arguments.Add('--out')
$arguments.Add($OutputPath)
$arguments.Add('--format')
$arguments.Add('png')

& $PhotoCraftCli @arguments
if ($LASTEXITCODE -ne 0) {
    throw "PhotoCraft exited with code $LASTEXITCODE"
}

$result = Get-Item -LiteralPath $OutputPath -ErrorAction Stop
[pscustomobject]@{
    Output = $result.FullName
    Bytes = $result.Length
    Canvas = '1200x1600'
    Layout = 'two-up-prototype'
}
