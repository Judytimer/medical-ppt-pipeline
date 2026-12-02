param(
    [Parameter(Mandatory = $true)] [string]$RunRoot,
    [Parameter(Mandatory = $true)] [string]$OutputsRoot,
    [Parameter(Mandatory = $true)] [string]$AssignmentsPath,
    [Parameter(Mandatory = $true)] [string]$PendingRoot,
    [Parameter(Mandatory = $true)] [string]$SourceRoot,
    [string]$MarkerLabel = '本次20份已加工',
    [switch]$ValidateOnly,
    [switch]$AcceptReviewedFirstBatch
)

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Drawing

foreach ($path in @($RunRoot, $OutputsRoot, $PendingRoot, $SourceRoot)) {
    if (-not (Test-Path -LiteralPath $path -PathType Container)) {
        throw "Required directory does not exist: $path"
    }
}
if (-not (Test-Path -LiteralPath $AssignmentsPath -PathType Leaf)) {
    throw "Assignments file does not exist: $AssignmentsPath"
}

$runResolved = (Resolve-Path -LiteralPath $RunRoot).Path.TrimEnd('\')
$outputsResolved = (Resolve-Path -LiteralPath $OutputsRoot).Path.TrimEnd('\')
$pendingResolved = (Resolve-Path -LiteralPath $PendingRoot).Path.TrimEnd('\')
$assignments = Get-Content -LiteralPath $AssignmentsPath -Raw -Encoding UTF8 | ConvertFrom-Json
$projectResults = [System.Collections.Generic.List[object]]::new()
$manifestProjects = [System.Collections.Generic.List[object]]::new()

foreach ($assignment in @($assignments.assignments | Sort-Object order)) {
    $outputDir = [string]$assignment.output
    $outputPrefix = $outputsResolved + [IO.Path]::DirectorySeparatorChar
    if (-not $outputDir.StartsWith($outputPrefix, [System.StringComparison]::OrdinalIgnoreCase)) {
        throw "Output escaped the run root: $outputDir"
    }
    $runRecordPath = Join-Path $outputDir 'local-run.json'
    if (-not (Test-Path -LiteralPath $runRecordPath -PathType Leaf)) {
        throw "Missing local-run.json: $runRecordPath"
    }
    $record = Get-Content -LiteralPath $runRecordPath -Raw -Encoding UTF8 | ConvertFrom-Json
    $slides = [int]$record.slides
    $layout = [string]$record.route.layout
    $expectedCount = switch ($layout) {
        'layout2' { [int][math]::Floor($slides / 2) }
        'layout3-2' { [int][math]::Ceiling($slides / 3) }
        'layout5' { [int][math]::Ceiling($slides / 5) }
        default { throw "Unknown layout: $layout" }
    }
    $checks = [System.Collections.Generic.List[object]]::new()
    $actualOutputs = @($record.outputs)
    $statusPass = ($record.status -eq 'TECHNICAL_READY') -or ($AcceptReviewedFirstBatch -and $record.status -eq 'FIRST_BATCH_READY')
    $statusDetail = [string]$record.status
    if ($AcceptReviewedFirstBatch -and $record.status -eq 'FIRST_BATCH_READY') { $statusDetail += '; USER_REVIEW_ACCEPTED' }
    $checks.Add([pscustomobject]@{ name = 'status'; pass = $statusPass; detail = $statusDetail })
    $checks.Add([pscustomobject]@{ name = 'output_count'; pass = ($actualOutputs.Count -eq $expectedCount); detail = "$($actualOutputs.Count)/$expectedCount" })
    $titleOrientation = [string]$record.title_fit.orientation
    $titleNoWrap = [bool]$record.title_fit.single_line -or $titleOrientation -in @('vertical-single-column', 'vertical-single-line-native')
    $checks.Add([pscustomobject]@{ name = 'title_no_wrap'; pass = $titleNoWrap; detail = $titleOrientation })
    $checks.Add([pscustomobject]@{ name = 'badge'; pass = ($record.badge -eq '成品'); detail = [string]$record.badge })

    $flattenedPages = @($actualOutputs | ForEach-Object { @($_.pages) } | ForEach-Object { [int]$_ })
    $uniquePages = @($flattenedPages | Sort-Object -Unique)
    $expectedPages = @(1..$slides)
    $pageCoveragePass = ($uniquePages.Count -eq $expectedPages.Count) -and -not (Compare-Object $uniquePages $expectedPages)
    $checks.Add([pscustomobject]@{ name = 'page_coverage'; pass = $pageCoveragePass; detail = "$($uniquePages.Count)/$slides unique pages" })

    $fileRows = [System.Collections.Generic.List[object]]::new()
    foreach ($item in $actualOutputs) {
        $imagePath = Join-Path (Join-Path $outputDir 'outputs') ([string]$item.file)
        $exists = Test-Path -LiteralPath $imagePath -PathType Leaf
        $width = 0
        $height = 0
        $actualHash = $null
        if ($exists) {
            $image = [System.Drawing.Image]::FromFile($imagePath)
            try {
                $width = $image.Width
                $height = $image.Height
            } finally {
                $image.Dispose()
            }
            $actualHash = (Get-FileHash -Algorithm SHA256 -LiteralPath $imagePath).Hash
        }
        $fileRows.Add([pscustomobject]@{
            file = [string]$item.file
            pages = @($item.pages)
            exists = $exists
            dimensions = "${width}x${height}"
            dimensions_pass = ($width -eq 1200 -and $height -eq 1600 -and $item.dimensions -eq '1200x1600')
            sha256_pass = ($actualHash -eq [string]$item.sha256)
            provenance_pass = ([bool]$item.provenance_tag.enabled -and [bool]$item.provenance_tag.found -and -not [bool]$item.provenance_tag.pixels_reencoded)
            sha256 = $actualHash
        })
    }
    $checks.Add([pscustomobject]@{ name = 'files_exist'; pass = -not @($fileRows | Where-Object { -not $_.exists }).Count; detail = "$(@($fileRows | Where-Object exists).Count)/$expectedCount" })
    $checks.Add([pscustomobject]@{ name = 'dimensions_1200x1600'; pass = -not @($fileRows | Where-Object { -not $_.dimensions_pass }).Count; detail = "$(@($fileRows | Where-Object dimensions_pass).Count)/$expectedCount" })
    $checks.Add([pscustomobject]@{ name = 'sha256'; pass = -not @($fileRows | Where-Object { -not $_.sha256_pass }).Count; detail = "$(@($fileRows | Where-Object sha256_pass).Count)/$expectedCount" })
    $checks.Add([pscustomobject]@{ name = 'provenance'; pass = -not @($fileRows | Where-Object { -not $_.provenance_pass }).Count; detail = "$(@($fileRows | Where-Object provenance_pass).Count)/$expectedCount" })

    $projectPass = -not @($checks | Where-Object { -not $_.pass }).Count
    $projectName = [IO.Path]::GetFileNameWithoutExtension([string]$assignment.ppt).TrimEnd()
    $projectResults.Add([pscustomobject]@{
        order = [int]$assignment.order
        project = $projectName
        pass = $projectPass
        executor = [string]$record.executor
        slides = $slides
        layout = $layout
        expected_outputs = $expectedCount
        actual_outputs = $actualOutputs.Count
        checks = $checks
        files = $fileRows
    })
    $manifestProjects.Add([pscustomobject]@{
        order = [int]$assignment.order
        project = $projectName
        input = [string]$record.input
        input_sha256 = [string]$record.input_sha256
        executor = [string]$record.executor
        slides = $slides
        layout = $layout
        output_count = $actualOutputs.Count
        background_group = [int]$assignment.background_group
        background_sha256 = [string]$assignment.background_sha256
        background_source_page = [string]$assignment.background_source_page
        run_output = $outputDir
    })
}

$allPass = ($projectResults.Count -eq [int]$assignments.ppt_count) -and -not @($projectResults | Where-Object { -not $_.pass }).Count
$qaRecord = [ordered]@{
    generated_at_utc = (Get-Date).ToUniversalTime().ToString('o')
    status = if ($allPass) { 'PASS' } else { 'REVIEW' }
    project_count = $projectResults.Count
    passed_projects = @($projectResults | Where-Object pass).Count
    failed_projects = @($projectResults | Where-Object { -not $_.pass }).Count
    projects = $projectResults
}
$qaPath = Join-Path $runResolved 'qa-results.json'
$qaRecord | ConvertTo-Json -Depth 14 | Set-Content -LiteralPath $qaPath -Encoding utf8NoBOM

$manifest = [ordered]@{
    task_id = [string]$assignments.task_id
    created_at_utc = (Get-Date).ToUniversalTime().ToString('o')
    status = if ($allPass) { 'TECHNICAL_READY' } else { 'REVIEW' }
    executor = 'photocraft-local-auto-route-v1'
    project_count = $manifestProjects.Count
    backgrounds = @($assignments.background_groups)
    projects = $manifestProjects
    content_review = 'SKIPPED_BY_USER; ORIGINAL_COPYRIGHT_CONFIRMED'
    scope_note = '原创版权确认沿用；仅执行技术与封面匹配检查；未自动发布。'
}
$manifestPath = Join-Path $runResolved 'manifest.json'
$manifest | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $manifestPath -Encoding utf8NoBOM

if (-not $allPass) {
    $decision = [ordered]@{ decision = 'REVIEW'; pending_copy_performed = $false; reason = 'One or more deterministic QA checks failed.' }
    $decision | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath (Join-Path $runResolved 'decision.json') -Encoding utf8NoBOM
    throw 'Technical QA failed. See qa-results.json.'
}

if ($ValidateOnly) {
    $decisionPath = Join-Path $runResolved 'decision.json'
    [ordered]@{
        decision = 'TECHNICAL_READY'
        executor = 'photocraft-local-auto-route-v1'
        project_count = $manifestProjects.Count
        pending_copy_performed = $false
        publication_performed = $false
        reason = 'Validation-only mode; business directories were not modified.'
        content_review = 'SKIPPED_BY_USER; ORIGINAL_COPYRIGHT_CONFIRMED'
        scope_note = '仅完成技术验收；未入库。'
    } | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $decisionPath -Encoding utf8NoBOM

    $reportPath = Join-Path $runResolved 'run-report.md'
    @(
        '# 医护 PPT 批次技术验收报告',
        '',
        '- 状态：TECHNICAL_READY',
        '- 模式：ValidateOnly',
        "- 项目：$($manifestProjects.Count) 份",
        '- 业务目录写入：否',
        '- 自动发布：否',
        '',
        '原创版权确认沿用；本报告记录文件数量、尺寸、页码覆盖、哈希、可见成品标识和来源标签等技术检查。'
    ) | Set-Content -LiteralPath $reportPath -Encoding utf8NoBOM

    return [pscustomobject]@{
        status = 'TECHNICAL_READY'
        projects = $manifestProjects.Count
        manifest = $manifestPath
        qa = $qaPath
        decision = $decisionPath
        report = $reportPath
        pending_copy_performed = $false
    }
}

$pendingRows = [System.Collections.Generic.List[object]]::new()
foreach ($project in $manifestProjects) {
    $destination = Join-Path $pendingResolved ([string]$project.project)
    $sourcePngDir = Join-Path ([string]$project.run_output) 'outputs'
    $sourcePngs = @(Get-ChildItem -LiteralPath $sourcePngDir -File -Filter '*.png' | Sort-Object Name)
    if (Test-Path -LiteralPath $destination) {
        $existing = @(Get-ChildItem -LiteralPath $destination -Force)
        if ($existing.Count -gt 0) {
            # LINT_PENDING_IDENTICAL_RESUME: a prior successful install may
            # already occupy the project directory.  Verify every expected
            # collage by name and hash, then retain it rather than treating a
            # safe resume as an overwrite conflict.
            $identical = $sourcePngs.Count -gt 0
            foreach ($png in $sourcePngs) {
                $existingPng = Join-Path $destination $png.Name
                if (-not (Test-Path -LiteralPath $existingPng -PathType Leaf) -or
                    (Get-FileHash -LiteralPath $png.FullName -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $existingPng -Algorithm SHA256).Hash) {
                    $identical = $false
                    break
                }
            }
            if ($identical) {
                $pendingRows.Add([pscustomobject]@{
                    order = [int]$project.order
                    project = [string]$project.project
                    status = 'ALREADY_INSTALLED_IDENTICAL'
                    slides = [int]$project.slides
                    layout = [string]$project.layout
                    png_count = $sourcePngs.Count
                    pending_path = $destination
                    executor = [string]$project.executor
                    lint = 'LINT_PENDING_IDENTICAL_RESUME'
                })
                continue
            }
            throw "Pending destination is not empty; refusing to overwrite: $destination"
        }
    } else {
        New-Item -ItemType Directory -Path $destination | Out-Null
    }
    foreach ($png in $sourcePngs) {
        Copy-Item -LiteralPath $png.FullName -Destination (Join-Path $destination $png.Name)
    }
    $pendingRows.Add([pscustomobject]@{
        order = [int]$project.order
        project = [string]$project.project
        status = 'TECHNICAL_READY'
        slides = [int]$project.slides
        layout = [string]$project.layout
        png_count = $sourcePngs.Count
        pending_path = $destination
        executor = [string]$project.executor
    })
}

$dateTag = Get-Date -Format 'yyyyMMdd'
$markerJson = Join-Path $SourceRoot "【状态标记】${MarkerLabel}-${dateTag}.json"
$markerCsv = Join-Path $SourceRoot "【状态标记】${MarkerLabel}-${dateTag}.csv"
$pendingRows | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $markerJson -Encoding utf8NoBOM
$pendingRows | Export-Csv -LiteralPath $markerCsv -NoTypeInformation -Encoding utf8

$decisionRecord = [ordered]@{
    decision = 'TECHNICAL_READY'
    executor = 'photocraft-local-auto-route-v1'
    project_count = $pendingRows.Count
    pending_copy_performed = $true
    pending_root = $pendingResolved
    marker_json = $markerJson
    marker_csv = $markerCsv
    publication_performed = $false
    content_review = 'SKIPPED_BY_USER; ORIGINAL_COPYRIGHT_CONFIRMED'
    scope_note = '已完成技术验收和待发布入库。'
}
$decisionPath = Join-Path $runResolved 'decision.json'
$decisionRecord | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $decisionPath -Encoding utf8NoBOM

$totalPng = ($pendingRows | Measure-Object png_count -Sum).Sum
$backgroundLines = @($assignments.background_groups | ForEach-Object { "- [$($_.author)]($($_.source_page)) — $($_.license)" })
$report = @(
    '# 医护 PPT 批次技术交付报告',
    '',
    "- 状态：TECHNICAL_READY",
    "- 执行器：PhotoCraft CLI（photocraft-local-auto-route-v1）",
    "- 项目：$($pendingRows.Count) 份",
    "- 成品图：$totalPng 张（全部 1200×1600）",
    "- 待发布目录：$pendingResolved",
    "- 自动发布：否",
    '',
    '## 背景来源',
    ''
) + $backgroundLines + @(
    '',
    '## 审核边界',
    '',
    '原创版权确认沿用；本报告记录文件数量、尺寸、页码覆盖、哈希、可见成品标识和来源标签等技术检查。'
)
$reportPath = Join-Path $runResolved 'run-report.md'
$report | Set-Content -LiteralPath $reportPath -Encoding utf8NoBOM

[pscustomobject]@{
    status = 'TECHNICAL_READY'
    projects = $pendingRows.Count
    pngs = $totalPng
    manifest = $manifestPath
    qa = $qaPath
    decision = $decisionPath
    report = $reportPath
    marker_json = $markerJson
    marker_csv = $markerCsv
    pending_root = $pendingResolved
}
