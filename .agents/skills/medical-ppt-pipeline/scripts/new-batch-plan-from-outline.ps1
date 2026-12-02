param(
    [Parameter(Mandatory = $true)][string]$SourceManifest,
    [Parameter(Mandatory = $true)][string]$BatchId,
    [Parameter(Mandatory = $true)][string]$BatchSubfolder,
    [Parameter(Mandatory = $true)][string]$OutputPlan,
    [ValidateRange(0, 100)][int]$NoCoverPerAccount = 4,
    [string]$BatchDate = (Get-Date).ToString('yyyy-MM-dd'),
    [string]$CopyrightExclusionCatalog,
    [switch]$CompactOutput
)

$ErrorActionPreference = 'Stop'
$skillRoot = Split-Path -Parent $PSScriptRoot
$profilesPath = Join-Path $skillRoot 'assets\account-profiles\six-accounts-v1.json'
$outlineScript = Join-Path $PSScriptRoot 'extract-ppt-outline.ps1'
$titleUtils = Join-Path $PSScriptRoot 'ppt-title-utils.ps1'
$copyrightHelper = Join-Path $PSScriptRoot 'copyright-exclusions.ps1'
if (-not (Test-Path -LiteralPath $titleUtils -PathType Leaf)) { throw 'PLAN_BLOCKED: ppt-title-utils.ps1 is missing.' }
if (-not (Test-Path -LiteralPath $copyrightHelper -PathType Leaf)) { throw 'PLAN_BLOCKED: copyright-exclusions.ps1 is missing.' }
. $titleUtils
. $copyrightHelper
if (-not $CopyrightExclusionCatalog) { $CopyrightExclusionCatalog = Get-DefaultCopyrightExclusionCatalogPath }
$copyrightCatalog = Import-CopyrightExclusionCatalog -Path $CopyrightExclusionCatalog
function Text-Key([string]$Text) { return (($Text -replace '\s+', '' -replace '[\p{P}\p{S}]', '').ToLowerInvariant()) }
function Select-Title($Slides, [string]$Fallback) {
    $texts = @($Slides | Where-Object { $_.slide -le 2 } | ForEach-Object { $_.texts } | Where-Object { $_ })
    $candidate = @($texts | Where-Object { $_.Length -ge 4 -and $_.Length -le 80 -and $_ -notmatch '^(目录|contents?)$' } | Select-Object -First 1)[0]
    # 标题页常把日期、年份、主题色值排在最前面；统一清洗后若不合格则回退文件名。
    if ($candidate) { return (Normalize-PptTitle ([string]$candidate).Trim() $Fallback) }
    return (Normalize-PptTitle '' $Fallback)
}
function Select-PointsByScan($Slides, [string]$Title) {
    $points = [Collections.Generic.List[string]]::new(); $seen = @{}
    foreach ($text in @($Slides | Where-Object { $_.slide -ge 2 } | ForEach-Object { $_.texts })) {
        $value = ([string]$text -replace '\s+', ' ').Trim()
        $key = Text-Key $value
        if (-not $value -or $value.Length -lt 3 -or $value.Length -gt 42 -or $key -eq (Text-Key $Title) -or $value -match '^(目录|contents?|谢谢|致谢|thank)' -or $seen.ContainsKey($key)) { continue }
        $seen[$key] = $true; $points.Add($value)
        if ($points.Count -eq 6) { break }
    }
    return @($points)
}

# ---- 目录识别：按“编号—标题”的真实结构分段，栏数由课件决定（3—9）----
function ConvertFrom-SectionNumber([string]$Text) {
    if ([string]::IsNullOrWhiteSpace($Text)) { return 0 }
    $t = ($Text -replace '[\s、.．:：]', '')
    if ($t -match '^\d{1,2}$') { return [int]$t }
    $map = @{
        '一' = 1; '二' = 2; '三' = 3; '四' = 4; '五' = 5; '六' = 6; '七' = 7; '八' = 8; '九' = 9
        '壹' = 1; '贰' = 2; '叁' = 3; '肆' = 4; '伍' = 5; '陆' = 6; '柒' = 7; '捌' = 8; '玖' = 9; '拾' = 10
    }
    if ($t.Length -eq 1 -and $map.ContainsKey($t)) { return [int]$map[$t] }
    if ($t -match '^十([一二三四五六七八九])$') { return 10 + [int]$map[$matches[1]] }
    return 0
}

function Test-TocLabel([string]$Text, [string]$Title) {
    if ([string]::IsNullOrWhiteSpace($Text)) { return $false }
    $v = $Text.Trim()
    if ($v.Length -lt 2 -or $v.Length -gt 30) { return $false }
    if (([regex]::Matches($v, '[\u4e00-\u9fa5]')).Count -lt 2) { return $false }
    $compact = ($v -replace '\s+', '')
    if ($compact -match '^(目录|contents?)$') { return $false }
    if ($compact -match 'http|www\.|模板|公众号|微信') { return $false }
    if ((ConvertFrom-SectionNumber $v) -gt 0) { return $false }
    if ($v -match '^\d') { return $false }
    # 正文段落常以句号/分号收尾；口号句带逗号，两者都不是目录条目
    if ($v -match '[。；！？，]') { return $false }
    if ((Text-Key $v) -eq (Text-Key $Title)) { return $false }
    return $true
}

function Get-TocLabel([string]$Text, [string]$Title) {
    $v = ([string]$Text).Trim()
    # 去掉“第一部分：”这类前缀，封面导航栏只留栏目名
    $v = $v -replace '^第[一二三四五六七八九十0-9]{1,3}部分\s*[：:]\s*', ''
    $v = $v -replace '^第[一二三四五六七八九十0-9]{1,3}章\s*[：:]\s*', ''
    if (-not (Test-TocLabel $v $Title)) { return '' }
    return $v
}

function Test-TocMarker([string]$Text) {
    return ($Text -match '^(目\s*录|CONTENTS?)$')
}

function Sort-ShapesByLayout($Items) {
    $list = @($Items)
    if ($list.Count -eq 0) { return @() }
    $xs = @($list | ForEach-Object { [double]$_.x })
    $ys = @($list | ForEach-Object { [double]$_.y })
    $xSpread = ($xs | Measure-Object -Maximum).Maximum - ($xs | Measure-Object -Minimum).Minimum
    $ySpread = ($ys | Measure-Object -Maximum).Maximum - ($ys | Measure-Object -Minimum).Minimum
    if ($xSpread -gt 0 -and $xSpread -ge $ySpread) { return @($list | Sort-Object x) }
    if ($ySpread -gt 0) { return @($list | Sort-Object y) }
    return @($list | Sort-Object index)
}

function Test-SequentialNumbers($Numbers) {
    $values = @($Numbers | ForEach-Object { ConvertFrom-SectionNumber ([string]$_.text) } | Sort-Object)
    if ($values.Count -lt 3) { return $false }
    for ($i = 0; $i -lt $values.Count; $i++) { if ($values[$i] -ne ($i + 1)) { return $false } }
    return $true
}

function Get-TocPointsFromSlide($Slide, [string]$Title, [bool]$HasMarker, [bool]$AllowUnmarked) {
    $shapes = @($Slide.shapes)
    if ($shapes.Count -lt 3) { return [pscustomobject]@{ points = @(); source = '' } }

    $numbers = @($shapes | Where-Object {
            $n = ConvertFrom-SectionNumber ([string]$_.text); $n -ge 1 -and $n -le 12
        })

    # 没有“目录”字样时，只认第 2 页且编号必须从 1 连续，避免把正文编号清单当目录
    $numbersOk = ($numbers.Count -ge 3 -and $numbers.Count -le 9 -and (Test-SequentialNumbers $numbers) -and ($HasMarker -or $AllowUnmarked))

    # 情况一：编号与标题在同一个文本框（如 "01 概述"）——只在确认是目录页时使用，
    # 否则正文里的 "1.颈内动脉系统" 会被误当成栏目
    if ($HasMarker) {
        $combined = [Collections.Generic.List[object]]::new()
        foreach ($s in $shapes) {
            $m = [regex]::Match([string]$s.text, '^(0?[1-9]|1[0-9]|[一二三四五六七八九十]{1,2}|[壹贰叁肆伍陆柒捌玖拾]{1,2})[、.．:：\s]+(.{2,30})$')
            if (-not $m.Success) { continue }
            $label = Get-TocLabel $m.Groups[2].Value $Title
            if (-not $label) { continue }
            $combined.Add([pscustomobject]@{ order = (ConvertFrom-SectionNumber $m.Groups[1].Value); label = $label; index = $s.index })
        }
        if ($combined.Count -ge 3 -and $combined.Count -le 9) {
            $ordered = @($combined | Sort-Object order, index)
            $labels = @($ordered | ForEach-Object { $_.label })
            if (@($labels | Sort-Object -Unique).Count -eq $labels.Count) {
                return [pscustomobject]@{ points = $labels; source = 'toc_combined' }
            }
        }
    }

    # 情况二：编号是独立文本框，按“文本顺序相邻”配对
    if ($numbersOk) {
        $byIndex = @{}
        foreach ($s in $shapes) { $byIndex[[int]$s.index] = $s }
        $pairs = [Collections.Generic.List[object]]::new()
        foreach ($n in $numbers) {
            foreach ($delta in @(-1, 1)) {
                $cand = $byIndex[[int]$n.index + $delta]
                if ($null -eq $cand) { continue }
                $label = Get-TocLabel ([string]$cand.text) $Title
                if ($label) {
                    $pairs.Add([pscustomobject]@{ order = (ConvertFrom-SectionNumber ([string]$n.text)); label = $label; index = $cand.index })
                    break
                }
            }
        }
        $ordered = @($pairs | Sort-Object order, index)
        $labels = @($ordered | ForEach-Object { $_.label })
        if ($labels.Count -eq $numbers.Count -and @($labels | Sort-Object -Unique).Count -eq $labels.Count) {
            return [pscustomobject]@{ points = $labels; source = 'toc_adjacent' }
        }

        # 情况三：编号与标题分处两行/两列，按“最近距离”配对（双列目录也不会串行）
        $titles = @($shapes | ForEach-Object {
                $label = Get-TocLabel ([string]$_.text) $Title
                if ($label) { [pscustomobject]@{ label = $label; x = $_.x; y = $_.y; index = $_.index } }
            })
        if ($titles.Count -eq $numbers.Count) {
            $hasGeometry = (@($numbers | Where-Object { [double]$_.x -ge 0 -and [double]$_.y -ge 0 }).Count -eq $numbers.Count) -and
                           (@($titles | Where-Object { [double]$_.x -ge 0 -and [double]$_.y -ge 0 }).Count -eq $titles.Count)
            if ($hasGeometry) {
                $usedTitles = @{}
                $pairs2 = [Collections.Generic.List[object]]::new()
                foreach ($n in @($numbers | Sort-Object { ConvertFrom-SectionNumber ([string]$_.text) })) {
                    $best = $null; $bestD = [double]::MaxValue
                    foreach ($t in $titles) {
                        if ($usedTitles.ContainsKey([int]$t.index)) { continue }
                        $d = [Math]::Abs([double]$n.x - [double]$t.x) + [Math]::Abs([double]$n.y - [double]$t.y)
                        if ($d -lt $bestD) { $bestD = $d; $best = $t }
                    }
                    if ($null -eq $best) { break }
                    $usedTitles[[int]$best.index] = $true
                    $pairs2.Add([pscustomobject]@{ order = (ConvertFrom-SectionNumber ([string]$n.text)); label = [string]$best.label })
                }
                $ordered = @($pairs2 | Sort-Object order)
                $labels = @($ordered | ForEach-Object { $_.label })
                if ($labels.Count -eq $numbers.Count -and @($labels | Sort-Object -Unique).Count -eq $labels.Count) {
                    return [pscustomobject]@{ points = $labels; source = 'toc_nearest' }
                }
            }

            $titleOrdered = @(Sort-ShapesByLayout $titles)
            $labels = @($titleOrdered | ForEach-Object { $_.label })
            if (@($labels | Sort-Object -Unique).Count -eq $labels.Count) {
                return [pscustomobject]@{ points = $labels; source = 'toc_layout' }
            }
        }
    }

    # 情况四：目录页没有编号，只有一列/一组栏目名（很多课件把目录写成一个文本框的多段）
    if ($HasMarker) {
        $loose = @($shapes | Where-Object {
                $label = Get-TocLabel ([string]$_.text) $Title
                $label -and $label.Length -ge 4 -and $label.Length -le 22
            })
        if ($loose.Count -ge 3 -and $loose.Count -le 9) {
            $ordered = @(Sort-ShapesByLayout $loose)
            $labels = @($ordered | ForEach-Object { Get-TocLabel ([string]$_.text) $Title })
            if (@($labels | Sort-Object -Unique).Count -eq $labels.Count) {
                return [pscustomobject]@{ points = $labels; source = 'toc_list' }
            }
        }
    }
    return [pscustomobject]@{ points = @(); source = '' }
}

function Get-NavPointsFromSlides($Slides, [string]$Title) {
    # 有些课件没有独立目录页，而是把栏目做成每页顶部的导航条。
    # 判据：同一批短标签在多页顶部带（上 10% 版面）重复出现，位置稳定。
    $probe = @($Slides | Where-Object { $_.slide -ge 1 -and $_.slide -le 8 })
    if ($probe.Count -lt 3) { return [pscustomobject]@{ points = @(); source = '' } }
    $map = @{}
    foreach ($slide in $probe) {
        foreach ($s in @($slide.shapes)) {
            $v = ([string]$s.text).Trim()
            $compact = ($v -replace '\s+', '')
            if ($compact.Length -lt 2 -or $compact.Length -gt 18) { continue }
            if ([double]$s.y -lt 0 -or [double]$s.y -gt 700000) { continue }
            if ($compact -match '^第?\d+页?$' -or $compact -match '^[\d.．%]+$') { continue }
            if (-not (Test-TocLabel $v $Title)) { continue }
            $key = Text-Key $v
            if (-not $map.ContainsKey($key)) {
                $map[$key] = [pscustomobject]@{ label = $v; x = [double]$s.x; y = [double]$s.y; slides = [Collections.Generic.HashSet[int]]::new() }
            }
            $null = $map[$key].slides.Add([int]$slide.slide)
        }
    }
    $nav = @($map.Values | Where-Object { $_.slides.Count -ge 3 })
    if ($nav.Count -lt 3 -or $nav.Count -gt 9) { return [pscustomobject]@{ points = @(); source = '' } }
    $ordered = @(Sort-ShapesByLayout $nav)
    $points = @($ordered | ForEach-Object { $_.label })
    if (@($points | Sort-Object -Unique).Count -ne $points.Count) { return [pscustomobject]@{ points = @(); source = '' } }
    return [pscustomobject]@{ points = $points; source = 'toc_navbar' }
}

function ConvertTo-HeadingLabel([string]$Text) {
    # 教学内容型课件的页标题常写成“主词：解释句”“[A]主词：解释句”这类宣传句式。
    # 封面上只保留主词，否则 7—9 栏时每格只剩 4 个字并被截成省略号。
    $v = (([string]$Text) -replace '\s+', ' ').Trim()
    $v = $v -replace '^[\[【（(][^\]】）)]{1,6}[\]】）)]\s*', ''
    $v = $v -replace '^[0-9一二三四五六七八九十]{1,3}\s*[、.．]\s*', ''
    if ($v -match '^(.{2,10})[：:]') { $v = $matches[1].Trim() }
    # “脑 卒 中”这类逐字加空格排版的标题页文字，压掉空格才是真栏目名。
    if ($v -match '^[\u4e00-\u9fa5\s]+$') { $v = ($v -replace '\s+', '') }
    return ($v -replace '[，。；！？]', '').Trim()
}

function Get-HeadingPointsFromSlides($Slides, [string]$Title) {
    # 既没有目录页也没有导航条时，用每页左上角/上部的标题当作章节名兜底，
    # 比从正文里随便抓短句更接近课件的真实结构。
    $candidates = [Collections.Generic.List[string]]::new()
    $seen = @{}
    foreach ($slide in @($Slides | Where-Object { $_.slide -ge 3 } | Sort-Object slide)) {
        $shape = @($slide.shapes | Where-Object {
                [double]$_.y -ge 0 -and [double]$_.y -le 1714500 -and [double]$_.x -ge 0 -and [double]$_.x -le 3429000
            } | Sort-Object y, x)[0]
        if (-not $shape) { continue }
        $label = ConvertTo-HeadingLabel ([string]$shape.text)
        if (-not (Test-TocLabel $label $Title)) { continue }
        # LINT_HEADING_SCAN_SHORT_NAV: 页标题兜底只用于真正的短栏目名；
        # 长句、口号句说明这页不是章节分隔，直接放弃以免污染封面导航栏。
        if ($label.Length -lt 2 -or $label.Length -gt 10) { continue }
        $key = Text-Key $label
        if ($seen.ContainsKey($key)) { continue }
        $seen[$key] = $true
        $candidates.Add($label)
        # 页标题型课件极少真有 9 个章节；上限收到 6，避免封面硬凑到 9 栏。
        if ($candidates.Count -ge 6) { break }
    }
    if ($candidates.Count -lt 3) { return [pscustomobject]@{ points = @(); source = '' } }
    return [pscustomobject]@{ points = @($candidates); source = 'heading_scan' }
}

function Select-Points($Slides, [string]$Title) {
    $tocSlides = @($Slides | Where-Object { $_.slide -ge 2 -and $_.slide -le 4 } | Sort-Object slide)
    # 先找真正带“目录/CONTENTS”字样的一页
    foreach ($slide in $tocSlides) {
        $hasMarker = @($slide.texts | Where-Object { Test-TocMarker $_ }).Count -gt 0
        if (-not $hasMarker) { continue }
        $result = Get-TocPointsFromSlide $slide $Title $true $true
        if ($result.points.Count -ge 3) { return $result }
    }
    # 没有目录字样时只允许第 2 页、且编号 1..N 连续
    foreach ($slide in @($tocSlides | Where-Object { $_.slide -eq 2 })) {
        $result = Get-TocPointsFromSlide $slide $Title $false $true
        if ($result.points.Count -ge 3) { return $result }
    }
    $nav = Get-NavPointsFromSlides $Slides $Title
    if ($nav.points.Count -ge 3) { return $nav }
    $heading = Get-HeadingPointsFromSlides $Slides $Title
    if ($heading.points.Count -ge 3) { return $heading }
    return [pscustomobject]@{ points = @(Select-PointsByScan $Slides $Title); source = 'legacy_scan' }
}
function Resolve-Theme([string]$Text, $Policy) {
    $lower = $Text.ToLowerInvariant()
    foreach ($rule in @($Policy.rules)) {
        foreach ($keyword in @($rule.keywords)) { if ($lower.Contains(([string]$keyword).ToLowerInvariant())) { return [string]$rule.theme } }
    }
    return [string]$Policy.default_theme
}

if ([IO.Path]::GetFileName($BatchId) -cne $BatchId -or [IO.Path]::GetFileName($BatchSubfolder) -cne $BatchSubfolder) { throw 'PLAN_BLOCKED: batch identifiers must be leaf names.' }
$sourcePath = (Resolve-Path -LiteralPath $SourceManifest).Path
$source = Get-Content -LiteralPath $sourcePath -Raw -Encoding UTF8 | ConvertFrom-Json
if ([string]$source.status -ne 'INPUT_READY') { throw 'PLAN_BLOCKED: source manifest is not INPUT_READY.' }
$rows = @($source.files)
if ($rows.Count -eq 0 -or @($rows | Where-Object { -not $_.account_id }).Count) { throw 'PLAN_BLOCKED: source manifest must contain allocated account_id values.' }
foreach ($row in $rows) {
    $sourceName = if ($row.name) { [string]$row.name } else { [IO.Path]::GetFileName([string]$row.path) }
    Assert-NotCopyrightExcluded -Value $sourceName -Catalog $copyrightCatalog -Context 'batch plan source' | Out-Null
}
$accounts = @($rows.account_id | Sort-Object -Unique)
foreach ($account in $accounts) {
    $count = @($rows | Where-Object { $_.account_id -eq $account }).Count
    if ($count -le $NoCoverPerAccount) { throw "PLAN_BLOCKED: $account has $count item(s), insufficient for $NoCoverPerAccount no-cover items." }
}
$planOutput = [IO.Path]::GetFullPath($OutputPlan); $planDir = Split-Path -Parent $planOutput
if ($planDir) { New-Item -ItemType Directory -Force -Path $planDir | Out-Null }
$outlinePath = Join-Path $planDir 'source-outlines.json'
& $outlineScript -InputPath @($rows.path) -OutputJson $outlinePath | Out-Null
if (-not $?) { throw 'PLAN_BLOCKED: outline extraction failed.' }
$outlines = Get-Content -LiteralPath $outlinePath -Raw -Encoding UTF8 | ConvertFrom-Json
$outlineByPath = @{}; foreach ($outline in @($outlines)) { $outlineByPath[[IO.Path]::GetFullPath([string]$outline.path)] = $outline }
$profiles = Get-Content -LiteralPath $profilesPath -Raw -Encoding UTF8 | ConvertFrom-Json
$policyPath = [IO.Path]::GetFullPath([string]$profiles.theme_policy)
$policy = Get-Content -LiteralPath $policyPath -Raw -Encoding UTF8 | ConvertFrom-Json
$reviewRows = [Collections.Generic.List[object]]::new(); $accountsOut = [Collections.Generic.List[object]]::new()
foreach ($account in $accounts) {
    $items = [Collections.Generic.List[object]]::new()
    foreach ($row in @($rows | Where-Object { $_.account_id -eq $account } | Sort-Object account_order)) {
        $path = [IO.Path]::GetFullPath([string]$row.path); $stem = [IO.Path]::GetFileNameWithoutExtension($path)
        $outline = $outlineByPath[$path]
        if ($null -eq $outline) { $reviewRows.Add([pscustomobject]@{ account_id=$account; path=$path; code='OUTLINE_NOT_FOUND' }); continue }
        $title = Select-Title $outline.slides $stem
        Assert-NotCopyrightExcluded -Value $title -Catalog $copyrightCatalog -Context 'batch plan extracted title' | Out-Null
        $pointResult = Select-Points $outline.slides $title
        $points = @($pointResult.points)
        if ($points.Count -lt 3) { $reviewRows.Add([pscustomobject]@{ account_id=$account; path=$path; source_name=$row.name; code='SEMANTIC_POINTS_REQUIRED'; extracted_point_count=$points.Count }); continue }
        $items.Add([ordered]@{
            source_ppt=$path; project_name=$stem; display_title=$title
            cover_theme=(Resolve-Theme "$title $stem" $policy); points=@($points)
            points_source=[string]$pointResult.source
            business_state='pending'
            include_cover=([int]$row.account_order -le (@($rows | Where-Object { $_.account_id -eq $account }).Count - $NoCoverPerAccount))
        })
    }
    $accountsOut.Add([ordered]@{ account_id=$account; items=@($items) })
}
$reviewPath = Join-Path $planDir 'semantic-review.json'
if ($reviewRows.Count) {
    [ordered]@{ schema='medical-ppt-semantic-review-v1'; status='SEMANTIC_REVIEW_REQUIRED'; source_manifest=$sourcePath; cases=@($reviewRows) } | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $reviewPath -Encoding utf8NoBOM
    [pscustomobject]@{ status='SEMANTIC_REVIEW_REQUIRED'; cases=$reviewRows.Count; review=$reviewPath; model_calls_required='only these cases' } | ConvertTo-Json -Compress
    return
}
$plan = [ordered]@{ schema='medical-ppt-six-account-plan-v1'; batch_id=$BatchId; batch_date=$BatchDate; batch_subfolder=$BatchSubfolder; source_manifest=$sourcePath; accounts=@($accountsOut) }
$plan | ConvertTo-Json -Depth 12 | Set-Content -LiteralPath $planOutput -Encoding utf8NoBOM
$coverTotal = 0; foreach ($account in $accounts) { $coverTotal += @($rows | Where-Object { $_.account_id -eq $account }).Count - $NoCoverPerAccount }
[pscustomobject]@{ status='PLAN_READY'; accounts=$accounts.Count; projects=$rows.Count; covers=$coverTotal; plan=$planOutput; model_calls=0 } | ConvertTo-Json -Compress
