param(
    [Parameter(Mandatory = $true)]
    [string]$OutputPath
)

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Drawing

$width = 1200
$height = 1600
$bitmap = New-Object System.Drawing.Bitmap $width, $height
$graphics = [System.Drawing.Graphics]::FromImage($bitmap)
try {
    $bounds = New-Object System.Drawing.Rectangle 0, 0, $width, $height
    $top = [System.Drawing.Color]::FromArgb(246, 251, 255)
    $bottom = [System.Drawing.Color]::FromArgb(223, 240, 250)
    $brush = New-Object System.Drawing.Drawing2D.LinearGradientBrush $bounds, $top, $bottom, 90
    try {
        $graphics.FillRectangle($brush, $bounds)
    }
    finally {
        $brush.Dispose()
    }

    $accent = New-Object System.Drawing.SolidBrush ([System.Drawing.Color]::FromArgb(230, 42, 139, 178))
    try {
        $graphics.FillRectangle($accent, 0, 0, $width, 18)
        $graphics.FillRectangle($accent, 0, ($height - 18), $width, 18)
    }
    finally {
        $accent.Dispose()
    }

    $parent = Split-Path -Parent $OutputPath
    if ($parent -and -not (Test-Path -LiteralPath $parent)) {
        New-Item -ItemType Directory -Path $parent -Force | Out-Null
    }
    $bitmap.Save($OutputPath, [System.Drawing.Imaging.ImageFormat]::Png)
}
finally {
    $graphics.Dispose()
    $bitmap.Dispose()
}

[pscustomobject]@{ OutputPath = $OutputPath; Width = $width; Height = $height }
