param(
    [Parameter(Mandatory = $true)]
    [string]$InputPpt,

    [Parameter(Mandatory = $true)]
    [string]$Background,

    [Parameter(Mandatory = $true)]
    [string]$OutputRoot,

    [Parameter(Mandatory = $true)]
    [string]$Title,

    [ValidateRange(2, 20)]
    [int]$Iterations = 3,

    [string]$BadgeText = '成品'
)

$ErrorActionPreference = 'Stop'

$scriptRoot = Split-Path -Parent $MyInvocation.MyCommand.Path
$exportScript = Join-Path $scriptRoot 'export-ppt-slides.ps1'
$composeScript = Join-Path $scriptRoot 'new-photocraft-two-up.ps1'

foreach ($path in @($InputPpt, $Background, $exportScript, $composeScript)) {
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
        throw "Required file does not exist: $path"
    }
}

New-Item -ItemType Directory -Path $OutputRoot -Force | Out-Null
$iterationRecords = [System.Collections.Generic.List[object]]::new()
$outputRecords = [System.Collections.Generic.List[object]]::new()
$slideRecords = [System.Collections.Generic.List[object]]::new()

for ($iteration = 1; $iteration -le $Iterations; $iteration++) {
    $iterationWatch = [Diagnostics.Stopwatch]::StartNew()
    $iterationDir = Join-Path $OutputRoot ('run-{0:D2}' -f $iteration)
    $slidesDir = Join-Path $iterationDir 'slides'
    $outputsDir = Join-Path $iterationDir 'outputs'
    New-Item -ItemType Directory -Path $slidesDir, $outputsDir -Force | Out-Null

    $exportWatch = [Diagnostics.Stopwatch]::StartNew()
    & $exportScript -InputPpt $InputPpt -OutputDir $slidesDir -Width 1600 -Height 900 | Out-Null
    $exportWatch.Stop()

    $slides = Get-ChildItem -LiteralPath $slidesDir -File |
        Where-Object { $_.Extension -match '^\.(png|jpg|jpeg)$' } |
        Sort-Object {
            if ($_.BaseName -match '(\d+)$') { [int]$matches[1] } else { [int]::MaxValue }
        }

    if ($slides.Count -eq 0 -or ($slides.Count % 2) -ne 0) {
        throw "The stability sample requires a non-zero even slide count; got $($slides.Count)."
    }

    for ($slideIndex = 0; $slideIndex -lt $slides.Count; $slideIndex++) {
        $slideRecords.Add([pscustomobject]@{
            iteration = $iteration
            slide = $slideIndex + 1
            sha256 = (Get-FileHash -Algorithm SHA256 -LiteralPath $slides[$slideIndex].FullName).Hash
            bytes = $slides[$slideIndex].Length
        })
    }

    $composeTotalMs = 0.0
    $pairNumber = 0
    for ($index = 0; $index -lt $slides.Count; $index += 2) {
        $pairNumber++
        $page1 = $index + 1
        $page2 = $index + 2
        $outputPath = Join-Path $outputsDir ('双拼_{0:D3}.png' -f $pairNumber)
        $composeWatch = [Diagnostics.Stopwatch]::StartNew()
        & $composeScript `
            -Slide1 $slides[$index].FullName `
            -Slide2 $slides[$index + 1].FullName `
            -Background $Background `
            -OutputPath $outputPath `
            -Title $Title `
            -BadgeText $BadgeText *> $null
        $composeWatch.Stop()
        $composeTotalMs += $composeWatch.Elapsed.TotalMilliseconds

        Add-Type -AssemblyName System.Drawing
        $image = [Drawing.Image]::FromFile($outputPath)
        try {
            if ($image.Width -ne 1200 -or $image.Height -ne 1600) {
                throw "Unexpected output size for $outputPath`: $($image.Width)x$($image.Height)"
            }
        }
        finally {
            $image.Dispose()
        }

        $outputItem = Get-Item -LiteralPath $outputPath
        $outputRecords.Add([pscustomobject]@{
            iteration = $iteration
            pair = $pairNumber
            pages = @($page1, $page2)
            elapsed_ms = [math]::Round($composeWatch.Elapsed.TotalMilliseconds, 2)
            bytes = $outputItem.Length
            sha256 = (Get-FileHash -Algorithm SHA256 -LiteralPath $outputPath).Hash
            dimensions = '1200x1600'
        })
    }

    $iterationWatch.Stop()
    $iterationRecords.Add([pscustomobject]@{
        iteration = $iteration
        slides = $slides.Count
        collages = $pairNumber
        export_ms = [math]::Round($exportWatch.Elapsed.TotalMilliseconds, 2)
        compose_ms = [math]::Round($composeTotalMs, 2)
        total_ms = [math]::Round($iterationWatch.Elapsed.TotalMilliseconds, 2)
    })

    Write-Host ("Completed iteration {0}/{1}: export={2:N0}ms compose={3:N0}ms total={4:N0}ms" -f `
        $iteration, $Iterations, $exportWatch.Elapsed.TotalMilliseconds, $composeTotalMs, $iterationWatch.Elapsed.TotalMilliseconds)
}

$slideNumbers = $slideRecords | Select-Object -ExpandProperty slide -Unique | Sort-Object
$slideDeterminism = foreach ($slide in $slideNumbers) {
    $hashes = @($slideRecords | Where-Object slide -eq $slide | Select-Object -ExpandProperty sha256 -Unique)
    [pscustomobject]@{ slide = $slide; distinct_hashes = $hashes.Count; deterministic = ($hashes.Count -eq 1) }
}

$pairNumbers = $outputRecords | Select-Object -ExpandProperty pair -Unique | Sort-Object
$outputDeterminism = foreach ($pair in $pairNumbers) {
    $hashes = @($outputRecords | Where-Object pair -eq $pair | Select-Object -ExpandProperty sha256 -Unique)
    [pscustomobject]@{ pair = $pair; distinct_hashes = $hashes.Count; deterministic = ($hashes.Count -eq 1) }
}

$averageExportMs = ($iterationRecords | Measure-Object -Property export_ms -Average).Average
$averageComposeRunMs = ($iterationRecords | Measure-Object -Property compose_ms -Average).Average
$averageTotalMs = ($iterationRecords | Measure-Object -Property total_ms -Average).Average
$averagePerCollageMs = ($outputRecords | Measure-Object -Property elapsed_ms -Average).Average

$summary = [ordered]@{
    status = if (($slideDeterminism.deterministic -notcontains $false) -and ($outputDeterminism.deterministic -notcontains $false)) { 'PASS' } else { 'REVIEW' }
    mode = 'technical_smoke'
    iterations = $Iterations
    slides_per_iteration = $slideNumbers.Count
    collages_per_iteration = $pairNumbers.Count
    total_collages_generated = $outputRecords.Count
    failures = 0
    slide_exports_byte_identical = ($slideDeterminism.deterministic -notcontains $false)
    collage_outputs_byte_identical = ($outputDeterminism.deterministic -notcontains $false)
    average_export_ms = [math]::Round($averageExportMs, 2)
    average_compose_run_ms = [math]::Round($averageComposeRunMs, 2)
    average_total_ms = [math]::Round($averageTotalMs, 2)
    average_per_collage_ms = [math]::Round($averagePerCollageMs, 2)
    estimated_collages_per_minute = [math]::Round(60000 / $averagePerCollageMs, 2)
    token_usage_local_pipeline = 0
    scope_note = '仅测量本地渲染、合成、尺寸与字节级确定性；未进行医学、隐私、版权或发布审核。'
}

$result = [ordered]@{
    summary = $summary
    iterations = $iterationRecords
    slide_determinism = $slideDeterminism
    output_determinism = $outputDeterminism
    outputs = $outputRecords
}

$resultPath = Join-Path $OutputRoot 'benchmark-results.json'
$result | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $resultPath -Encoding UTF8
$summary | ConvertTo-Json -Depth 4
