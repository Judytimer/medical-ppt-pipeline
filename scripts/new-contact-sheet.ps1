param(
    [Parameter(Mandatory = $true)]
    [string]$InputDirectory,

    [Parameter(Mandatory = $true)]
    [string]$OutputPath
)

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Drawing

$files = @(Get-ChildItem -LiteralPath $InputDirectory -File -Include *.jpg, *.jpeg, *.png | Sort-Object Name)
if ($files.Count -eq 0) {
    throw "No images found in $InputDirectory"
}

$thumbWidth = 300
$thumbHeight = 400
$labelHeight = 30
$columns = [Math]::Min(4, $files.Count)
$rows = [Math]::Ceiling($files.Count / $columns)
$sheet = New-Object System.Drawing.Bitmap ($columns * $thumbWidth), ($rows * ($thumbHeight + $labelHeight))
$graphics = [System.Drawing.Graphics]::FromImage($sheet)
$graphics.Clear([System.Drawing.Color]::White)
$font = New-Object System.Drawing.Font 'Microsoft YaHei', 12
$textBrush = [System.Drawing.Brushes]::Black

try {
    for ($index = 0; $index -lt $files.Count; $index++) {
        $column = $index % $columns
        $row = [Math]::Floor($index / $columns)
        $x = $column * $thumbWidth
        $y = $row * ($thumbHeight + $labelHeight)
        $image = [System.Drawing.Image]::FromFile($files[$index].FullName)
        try {
            $graphics.DrawImage($image, $x, $y, $thumbWidth, $thumbHeight)
            $graphics.DrawString($files[$index].Name, $font, $textBrush, ($x + 8), ($y + $thumbHeight + 4))
        }
        finally {
            $image.Dispose()
        }
    }

    $parent = Split-Path -Parent $OutputPath
    if ($parent -and -not (Test-Path -LiteralPath $parent)) {
        New-Item -ItemType Directory -Path $parent -Force | Out-Null
    }
    $sheet.Save($OutputPath, [System.Drawing.Imaging.ImageFormat]::Png)
}
finally {
    $font.Dispose()
    $graphics.Dispose()
    $sheet.Dispose()
}

[pscustomobject]@{ OutputPath = $OutputPath; Images = $files.Count; Columns = $columns; Rows = $rows }
