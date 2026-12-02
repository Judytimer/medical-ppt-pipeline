param(
    [Parameter(Mandatory = $true)]
    [string]$InputPpt,

    [Parameter(Mandatory = $true)]
    [string]$OutputDir,

    [int]$Width = 1600,

    [int]$Height = 900
)

$ErrorActionPreference = 'Stop'

$inputFile = Get-Item -LiteralPath $InputPpt -ErrorAction Stop
if ($inputFile.Extension -ne '.pptx' -and $inputFile.Extension -ne '.ppt') {
    throw "Input must be a PowerPoint presentation: $InputPpt"
}

New-Item -ItemType Directory -Path $OutputDir -Force | Out-Null
$outputPath = (Get-Item -LiteralPath $OutputDir).FullName

$powerPoint = $null
$presentation = $null
try {
    $powerPoint = New-Object -ComObject PowerPoint.Application
    $presentation = $powerPoint.Presentations.Open($inputFile.FullName, $true, $false, $false)
    $slideCount = $presentation.Slides.Count
    $presentation.Export($outputPath, 'PNG', $Width, $Height)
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
    throw "PowerPoint reported $slideCount slides but exported $($slides.Count) images."
}

[pscustomobject]@{
    Input = $inputFile.FullName
    OutputDir = $outputPath
    SlideCount = $slideCount
    Width = $Width
    Height = $Height
}
