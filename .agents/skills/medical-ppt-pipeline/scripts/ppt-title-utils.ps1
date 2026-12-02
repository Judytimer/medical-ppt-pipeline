# 标题清洗与校验工具（医护 PPT 流水线）
# 用途：把 PPT 标题页/文件名里混入的日期、年份、色值、类型后缀、尾部序号剥掉，
#       并对最终要上屏的标题做一次硬校验，不通过就走 REVIEW，不静默出图。
# 用法：. (Join-Path $PSScriptRoot 'ppt-title-utils.ps1')

function ConvertTo-CleanPptTitle {
    param([string]$Text, [switch]$IsFileName)

    $t = [string]$Text
    if ([string]::IsNullOrWhiteSpace($t)) { return '' }

    # 1) 去前缀标签：【医护PPT】、（XX）、[XX]
    $t = $t -replace '^\s*[【\[（(][^】\]）)]{1,14}[】\]）)]\s*', ''

    # 2) 去开头日期（完整日期总是噪音，文件名与标题页都去）
    $t = $t -replace '^\s*(19|20)\d{2}\s*[\.\-/年]\s*\d{1,2}\s*([\.\-/月]\s*\d{1,2}\s*日?)?\s*', ''
    $t = $t -replace '^\s*(19|20)\d{6}\s*', ''
    # 结尾的“2026年度”只剥到主题仍可辨认；纯年份由校验环节兜底回退文件名

    # 3) 去结尾：长数字后缀、类型词、尾部序号（只在序号紧贴汉字时剥）
    $t = $t -replace '[_\-]+\d{1,3}\s*页', ''
    $t = $t -replace '[_\-]+[0-9a-fA-F]{6,}', ''
    $t = $t -replace '[_\-]+\d{8,}\s*$', ''
    $t = $t -replace '([\u4e00-\u9fa5])[_\-]+\d{1,4}\s*$', '$1'
    $t = $t -replace '\s*[【\[（(](最新|最全|最终版|无水印|可编辑)[】\]）)]\s*', ''
    $t = $t -replace '\s*[（(]\s*\d{1,3}\s*页\s*[）)]\s*$', ''
    $t = $t -replace '([\u4e00-\u9fa5])\s*\d{1,3}\s*页\s*$', '$1'
    # “【30页】/【62页】”是页数标注，不是标题内容，封面上一律不显示。
    $t = $t -replace '【\s*\d{1,3}\s*页\s*】', ''
    $t = $t -replace '\[\s*\d{1,3}\s*页\s*\]', ''
    # “PPT模板”“终稿副本”这类叠在一起的类型词要反复剥
    do { $prevType = $t; $t = $t -replace '\s*(PPT|pptx?|课件|模板|副本|终稿|定稿)\s*$', '' } while ($t -ne $prevType -and $t.Length -gt 0)
    $t = $t -replace '([\u4e00-\u9fa5])\s*\d{1,3}\s*$', '$1'
    # 尾部数字剥掉后可能才露出“PPT模板”，需要再剥一轮类型词，
    # 否则“护士长竞聘PPT模板4”会停在“护士长竞聘PPT模板”并被判 TITLE_TYPE_SUFFIX。
    do { $prevType = $t; $t = $t -replace '\s*(PPT|pptx?|课件|模板|副本|终稿|定稿)\s*$', '' } while ($t -ne $prevType -and $t.Length -gt 0)

    # 4) 去尾部标点与空白
    $t = $t.Trim([char[]]@(' ', '　', '_', '-', '.', '·', '、', '，', ',', '：', ':'))

    return $t
}

function Assert-PptTitle {
    param([string]$Title)

    $fail = { param($code, $detail)
        return [pscustomobject]@{ status = 'FAIL'; ok = $false; code = $code; detail = $detail; title = $Title }
    }

    if ([string]::IsNullOrWhiteSpace($Title)) { return (& $fail 'TITLE_EMPTY' 'title is empty') }

    $len = $Title.Length
    if ($len -gt 30) { return (& $fail 'TITLE_TOO_LONG' "length=$len") }

    # 只有“光秃秃的年份/日期”才算违规；带上年度+具体主题的标题是合法业务标题
    $suffixAfterYear = ($Title -replace '^\s*(19|20)\d{2}\s*年[度]?\s*', '')
    if ($suffixAfterYear -ne $Title) {
        $cjkAfter = ([regex]::Matches($suffixAfterYear, '[\u4e00-\u9fa5]')).Count
        if ($cjkAfter -lt 4) { return (& $fail 'TITLE_YEAR_ONLY' $Title) }
    }
    elseif ($Title -match '^\s*(19|20)\d{2}\s*$') { return (& $fail 'TITLE_STARTS_WITH_YEAR' $Title) }
    if ($Title -match '\d{4}\s*[\.\-/年]\s*\d{1,2}') { return (& $fail 'TITLE_CONTAINS_DATE' $Title) }
    if ($Title -match '#[0-9A-Fa-f]{6}') { return (& $fail 'TITLE_CONTAINS_COLOR' $Title) }
    if ($Title -match '(PPT|pptx?|课件|模板)\s*$') { return (& $fail 'TITLE_TYPE_SUFFIX' $Title) }
    if ($Title -match '^[\d\s\.\-/:]+$') { return (& $fail 'TITLE_ALL_DIGITS' $Title) }
    if ($Title -match '^(目录|contents?|主讲人|汇报人|授课人|报告人|制作人|答辩人)\s*[：:]?\s*$') { return (& $fail 'TITLE_ROLE_OR_TOC' $Title) }

    $cjk = ([regex]::Matches($Title, '[\u4e00-\u9fa5]')).Count
    # 年份（19xx/20xx）是合法信息，不计入“数字过多”的判定
    $ratioBase = ($Title -replace '(19|20)\d{2}', '')
    $dig = ([regex]::Matches($ratioBase, '\d')).Count
    if ($cjk -lt 2) { return (& $fail 'TITLE_NOT_ENOUGH_CJK' "cjk=$cjk") }
    if ($dig -gt 0 -and ([Math]::Max($ratioBase.Length, 1) -gt 0) -and (($dig / [double][Math]::Max($ratioBase.Length, 1)) -gt 0.3)) {
        return (& $fail 'TITLE_DIGIT_RATIO' "digits=$dig length=$($ratioBase.Length)")
    }

    return [pscustomobject]@{ status = 'PASS'; ok = $true; code = 'PASS'; detail = ''; title = $Title }
}

function Get-TitleOverlapRatio {
    param([string]$Left, [string]$Right)

    $l = ($Left -replace '[\p{P}\p{S}\s]', '')
    $r = ($Right -replace '[\p{P}\p{S}\s]', '')
    if (-not $l -or -not $r) { return 0.0 }
    $common = 0
    $rightChars = @{}
    foreach ($ch in $r.ToCharArray()) { $rightChars[[string]$ch] = $true }
    foreach ($ch in $l.ToCharArray()) { if ($rightChars.ContainsKey([string]$ch)) { $common++ } }
    return ($common / [double]$l.Length)
}

function Normalize-PptTitle {
    param([string]$Raw, [string]$Fallback)

    $fallbackClean = ConvertTo-CleanPptTitle $Fallback -IsFileName
    $clean = ConvertTo-CleanPptTitle $Raw
    $verdict = Assert-PptTitle $clean

    if ($verdict.ok) {
        # 标题页常残留上一份模板的套话（如“工作效果测评汇报”），与文件名几乎无重合时以文件名为准
        # 阈值 0.35：只在明显“两套内容”时才替换，避免把完整标题换成简写文件名
        $cjkFile = ([regex]::Matches($fallbackClean, '[\u4e00-\u9fa5]')).Count
        # 门槛从 6/4 收到 4/3：短文件名（如“护士长竞聘”5 字）此前会被跳过比对，
        # 于是“一身白衣承使命一腔热忱写担当”这类口号标题被直接采信上屏。
        if ($fallbackClean.Length -ge 4 -and $cjkFile -ge 3) {
            $ratio = Get-TitleOverlapRatio $clean $fallbackClean
            if ($ratio -lt 0.35) { return $fallbackClean }
            # 标题页只写了主干（如“中心静脉置管”），文件名补全了“案例护理方案总结”时取文件名
            $cleanKey = ($clean -replace '[\p{P}\p{S}\s]', '')
            $fileKey = ($fallbackClean -replace '[\p{P}\p{S}\s]', '')
            if ($cleanKey -and $fileKey.StartsWith($cleanKey) -and ($fileKey.Length - $cleanKey.Length) -ge 3) {
                return $fallbackClean
            }
        }
        return $clean
    }
    if (-not [string]::IsNullOrWhiteSpace($fallbackClean)) { return $fallbackClean }
    return ([string]$Fallback).Trim()
}
