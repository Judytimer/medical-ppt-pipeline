param(
    [Parameter(Mandatory = $true)][string]$RunRoot,
    [Parameter(Mandatory = $true)][string]$OutputPath
)

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Drawing

$accountsRoot = Join-Path ([IO.Path]::GetFullPath($RunRoot)) 'accounts'
if (-not (Test-Path -LiteralPath $accountsRoot -PathType Container)) { throw "Accounts root not found: $accountsRoot" }

$items = [Collections.Generic.List[object]]::new()
foreach ($accountDir in @(Get-ChildItem -LiteralPath $accountsRoot -Directory | Sort-Object Name)) {
    $manifestPath = Join-Path $accountDir.FullName 'cover-manifest.json'
    if (-not (Test-Path -LiteralPath $manifestPath -PathType Leaf)) { continue }
    $manifest = Get-Content -LiteralPath $manifestPath -Raw -Encoding UTF8 | ConvertFrom-Json
    foreach ($item in @($manifest.items)) {
        $landscape = Join-Path (Join-Path $accountDir.FullName 'covers') ([string]$item.filename)
        $portrait = Join-Path (Join-Path $accountDir.FullName 'covers-portrait') ([string]$item.filename)
        if (-not (Test-Path -LiteralPath $landscape -PathType Leaf) -or -not (Test-Path -LiteralPath $portrait -PathType Leaf)) {
            throw "Dual cover pair missing: $($accountDir.Name)/$($item.filename)"
        }
        $items.Add([pscustomobject]@{
            account = $accountDir.Name
            title = [string]$item.display_title
            landscape = $landscape
            portrait = $portrait
        })
    }
}
if ($items.Count -eq 0) { throw 'No dual cover pairs found.' }

$columns = 3
$cellWidth = 520
$cellHeight = 430
$margin = 24
$rows = [Math]::Ceiling($items.Count / $columns)
$sheet = [Drawing.Bitmap]::new($columns * $cellWidth + $margin * 2, $rows * $cellHeight + $margin * 2)
$graphics = [Drawing.Graphics]::FromImage($sheet)
$graphics.SmoothingMode = [Drawing.Drawing2D.SmoothingMode]::HighQuality
$graphics.InterpolationMode = [Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
$graphics.Clear([Drawing.Color]::FromArgb(242, 246, 250))
$titleFont = [Drawing.Font]::new('Microsoft YaHei', 13, [Drawing.FontStyle]::Bold)
$metaFont = [Drawing.Font]::new('Microsoft YaHei', 11, [Drawing.FontStyle]::Regular)
$borderPen = [Drawing.Pen]::new([Drawing.Color]::FromArgb(214, 224, 234), 1)
$titleBrush = [Drawing.SolidBrush]::new([Drawing.Color]::FromArgb(22, 48, 79))
$metaBrush = [Drawing.SolidBrush]::new([Drawing.Color]::FromArgb(47, 112, 181))

try {
    for ($index = 0; $index -lt $items.Count; $index++) {
        $column = $index % $columns
        $row = [Math]::Floor($index / $columns)
        $x = $margin + $column * $cellWidth
        $y = $margin + $row * $cellHeight
        $graphics.FillRectangle([Drawing.Brushes]::White, $x, $y, $cellWidth - 16, $cellHeight - 16)
        $graphics.DrawRectangle($borderPen, $x, $y, $cellWidth - 16, $cellHeight - 16)

        $wide = [Drawing.Image]::FromFile($items[$index].landscape)
        $tall = [Drawing.Image]::FromFile($items[$index].portrait)
        try {
            $graphics.DrawImage($wide, $x + 14, $y + 14, 476, 202)
            $graphics.DrawImage($tall, $x + 14, $y + 232, 122, 163)
        } finally {
            $wide.Dispose()
            $tall.Dispose()
        }

        $graphics.DrawString($items[$index].account, $metaFont, $metaBrush, [Drawing.RectangleF]::new($x + 154, $y + 236, 330, 28))
        $graphics.DrawString($items[$index].title, $titleFont, $titleBrush, [Drawing.RectangleF]::new($x + 154, $y + 272, 330, 112))
    }
    $parent = Split-Path -Parent ([IO.Path]::GetFullPath($OutputPath))
    if ($parent) { New-Item -ItemType Directory -Path $parent -Force | Out-Null }
    $sheet.Save([IO.Path]::GetFullPath($OutputPath), [Drawing.Imaging.ImageFormat]::Png)
} finally {
    $titleFont.Dispose(); $metaFont.Dispose(); $borderPen.Dispose(); $titleBrush.Dispose(); $metaBrush.Dispose()
    $graphics.Dispose(); $sheet.Dispose()
}

[pscustomobject]@{ status = 'PASS'; pairs = $items.Count; output = [IO.Path]::GetFullPath($OutputPath) }
