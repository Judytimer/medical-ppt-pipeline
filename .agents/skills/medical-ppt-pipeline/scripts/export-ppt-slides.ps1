param(
    [Parameter(Mandatory = $true)]
    [string]$InputPpt,

    [Parameter(Mandatory = $true)]
    [string]$OutputDir,

    [int]$Width = 1600,

    [int]$Height = 900,

    # Preserve a non-16:9 source inside the calibrated 16:9 collage path.
    # This is explicitly letterboxing, never stretching or cropping a slide.
    [switch]$NormalizeTo16x9
)

$ErrorActionPreference = 'Stop'

$inputFile = Get-Item -LiteralPath $InputPpt -ErrorAction Stop
if ($inputFile.Extension -notin @('.pptx', '.ppt')) {
    throw "LOCAL_FALLBACK: input is not a PowerPoint presentation: $InputPpt"
}

New-Item -ItemType Directory -Path $OutputDir -Force | Out-Null
$outputPath = (Get-Item -LiteralPath $OutputDir).FullName

$powerPoint = $null
$presentation = $null
try {
    $powerPoint = New-Object -ComObject PowerPoint.Application
    $presentation = $powerPoint.Presentations.Open($inputFile.FullName, $true, $false, $false)
    $slideCount = $presentation.Slides.Count
    $slideWidth = [double]$presentation.PageSetup.SlideWidth
    $slideHeight = [double]$presentation.PageSetup.SlideHeight
    $exportWidth = $Width
    $exportHeight = $Height
    $sourceAspectRatio = $slideWidth / $slideHeight
    $normalizationRequired = $NormalizeTo16x9 -and ([math]::Abs($sourceAspectRatio - ($Width / $Height)) -gt 0.02)
    if ($normalizationRequired) {
        $exportHeight = [int][math]::Round($Width / $sourceAspectRatio)
    }
    $presentation.Export($outputPath, 'PNG', $exportWidth, $exportHeight)
}
catch {
    throw "LOCAL_FALLBACK: PowerPoint export failed: $($_.Exception.Message)"
}
finally {
    if ($presentation) {
        $presentation.Close()
        [void][Runtime.InteropServices.Marshal]::FinalReleaseComObject($presentation)
    }
    if ($powerPoint) {
        $powerPoint.Quit()
        [void][Runtime.InteropServices.Marshal]::FinalReleaseComObject($powerPoint)
    }
    [GC]::Collect()
    [GC]::WaitForPendingFinalizers()
}

$slides = Get-ChildItem -LiteralPath $outputPath -File |
    Where-Object { $_.Extension -match '^\.(png|jpg|jpeg)$' } |
    Sort-Object {
        if ($_.BaseName -match '(\d+)$') { [int]$matches[1] } else { [int]::MaxValue }
    }

if ($slides.Count -ne $slideCount) {
    throw "LOCAL_FALLBACK: PowerPoint reported $slideCount slides but exported $($slides.Count) images."
}

if ($normalizationRequired) {
    Add-Type -AssemblyName System.Drawing
    foreach ($slide in $slides) {
        $sourceImage = [Drawing.Image]::FromFile($slide.FullName)
        try {
            $scale = [math]::Min($Width / $sourceImage.Width, $Height / $sourceImage.Height)
            $drawWidth = [int][math]::Round($sourceImage.Width * $scale)
            $drawHeight = [int][math]::Round($sourceImage.Height * $scale)
            $drawX = [int][math]::Floor(($Width - $drawWidth) / 2)
            $drawY = [int][math]::Floor(($Height - $drawHeight) / 2)
            $canvas = [Drawing.Bitmap]::new($Width, $Height)
            try {
                $graphics = [Drawing.Graphics]::FromImage($canvas)
                try {
                    $graphics.Clear([Drawing.Color]::White)
                    $graphics.InterpolationMode = [Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
                    $graphics.DrawImage($sourceImage, $drawX, $drawY, $drawWidth, $drawHeight)
                }
                finally { $graphics.Dispose() }
                $temporary = "$($slide.FullName).normalizing.png"
                $canvas.Save($temporary, [Drawing.Imaging.ImageFormat]::Png)
            }
            finally { $canvas.Dispose() }
        }
        finally { $sourceImage.Dispose() }
        Move-Item -LiteralPath $temporary -Destination $slide.FullName -Force
    }
}

[pscustomobject]@{
    Input = $inputFile.FullName
    OutputDir = $outputPath
    SlideCount = $slideCount
    SlideWidth = $slideWidth
    SlideHeight = $slideHeight
    AspectRatio = [math]::Round($sourceAspectRatio, 6)
    Width = $Width
    Height = $Height
    NormalizedTo16x9 = [bool]$normalizationRequired
    Normalization = if ($normalizationRequired) { 'letterbox_white; preserve_source_aspect; no_crop_no_stretch' } else { 'none' }
}
