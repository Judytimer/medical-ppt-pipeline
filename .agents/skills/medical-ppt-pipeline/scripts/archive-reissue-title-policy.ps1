function Get-ArchiveReissueTitleUnits {
    param([string]$Text)
    $units = 0.0
    foreach ($character in ([string]$Text).ToCharArray()) {
        if ([char]::IsWhiteSpace($character)) { continue }
        if ([int]$character -le 127 -and [char]::IsLetterOrDigit($character)) { $units += 0.58 }
        elseif ([int]$character -le 127) { $units += 0.5 }
        else { $units += 1.0 }
    }
    return $units
}

function ConvertTo-ArchiveReissueCleanTitle {
    param([string]$Text)
    $clean = ([string]$Text -replace '(?i)\.pptx?$','' -replace '(?i)PPT','' -replace '[\x00-\x1F<>:"/\\|?*]','·' -replace '\s+',' ').Trim(' ','_','-','·')
    $clean = ($clean -replace '^(?:\d{1,3}[-_.、 ]+)+','' -replace '(?:带参考文献|含参考文献)$','' -replace '[_ -]*(?:20\d{6}|20\d{4}|20\d{2}|\d{6})$','' -replace '(?<!\d)[123]$','').Trim(' ','_','-','·')
    return $clean
}

function Get-ArchiveReissueTopicKey {
    param([Parameter(Mandatory = $true)][string]$Text)

    $topic = ConvertTo-ArchiveReissueCleanTitle $Text
    $topic = ($topic -replace '(?i)pptx?','' `
        -replace '课件$','' `
        -replace '[（(]\d+[）)]$','' `
        -replace '[_ -]*\d+页(?:[_ -]*\d+)?(?:[_ -]*[0-9a-fA-F]{6,64})?$','' `
        -replace '[（(](?:红|绿|蓝|紫|黄|橙|黑|白|粉|灰)(?:色)?[）)]$','' `
        -replace '(?:红|绿色?|蓝色?|紫色?|黄色?|橙色?|粉色?|灰色?)$','' `
        -replace '^(?:20\d{2}年度?|20\d{2}年)','' `
        -replace '^一例','' `
        -replace '^一病一品','').Trim(' ','_','-','·')

    $topic = ($topic -replace '(?:患者|病人|患儿)的?(?=(?:护理教学查房|护理查房|疾病查房|个案护理|护理个案|病例讨论|疑难病例讨论)$)','' `
        -replace '(?:专科护士)?(?:进修|结业|进修结业)*(?:工作|年度|年中)?汇报$','' `
        -replace '(?:护理教学查房|护理查房|疾病查房|个案护理|护理个案|护理小讲课|护理讲课|疑难病例讨论|病例讨论|健康宣教|宣教|预防与护理|指南解读|共识解读)$','' `
        -replace '(?:专科护理进阶课|病例复盘|个案精讲|病例研讨|护理精讲课|健康课堂|防护要点课|护理精要|实践复盘|临床解读|要点精讲)$','' `
        -replace '(?:与|及|和|的)?护理$','' `
        -replace '(?:患者|病人|患儿)的?$','' `
        -replace '的$','' `
        -replace '[\s_·，,：:；;、（）()《》【】\[\]”“"''-]+','').Trim()

    if ([string]::IsNullOrWhiteSpace($topic)) {
        $topic = (ConvertTo-ArchiveReissueCleanTitle $Text) -replace '[\s_·，,：:；;、（）()《》【】\[\]”“"''-]+',''
    }
    return $topic.ToLowerInvariant()
}

function Test-ArchiveReissueTopicOverlap {
    param(
        [Parameter(Mandatory = $true)][string]$LeftKey,
        [Parameter(Mandatory = $true)][string]$RightKey
    )

    $left = ([string]$LeftKey).Trim().ToLowerInvariant()
    $right = ([string]$RightKey).Trim().ToLowerInvariant()
    if ([string]::IsNullOrWhiteSpace($left) -or [string]::IsNullOrWhiteSpace($right)) { return $false }
    if ($left -ceq $right) { return $true }

    $shorter = $(if ($left.Length -le $right.Length) { $left } else { $right })
    $longer = $(if ($left.Length -le $right.Length) { $right } else { $left })
    if ($shorter.Length -ge 4 -and $longer.Contains($shorter)) { return $true }
    return $false
}

function Get-ArchiveReissuePrefixByUnits {
    param([string]$Text, [double]$MaximumUnits)
    $builder = [Text.StringBuilder]::new()
    $units = 0.0
    foreach ($character in ([string]$Text).ToCharArray()) {
        if ([char]::IsWhiteSpace($character)) { continue }
        $next = $(if ([int]$character -le 127 -and [char]::IsLetterOrDigit($character)) { 0.58 } elseif ([int]$character -le 127) { 0.5 } else { 1.0 })
        if (($units + $next) -gt $MaximumUnits) { break }
        [void]$builder.Append($character)
        $units += $next
    }
    return $builder.ToString().Trim(' ','_','-','·')
}

function New-ArchiveReissueTitlePlan {
    param([Parameter(Mandatory = $true)][string]$SourceTitle)

    $clean = ConvertTo-ArchiveReissueCleanTitle $SourceTitle
    if ([string]::IsNullOrWhiteSpace($clean)) { return $null }

    $category = 'general'
    $suffix = '要点精讲'
    $core = $clean
    if ($clean -match '专科护士(?:进修|结业|进修结业)?汇报$') {
        $category = 'specialty'; $suffix = '专科护理进阶课'
        $core = ($clean -replace '专科护士(?:进修|结业|进修结业)?汇报$','').Trim()
    } elseif ($clean -match '护理(?:教学)?查房$|疾病查房$') {
        $category = 'round'; $suffix = '病例复盘'
        $core = ($clean -replace '护理(?:教学)?查房$|疾病查房$','').Trim()
    } elseif ($clean -match '个案护理$|护理个案$') {
        $category = 'case'; $suffix = '个案精讲'
        $core = ($clean -replace '个案护理$|护理个案$','').Trim()
    } elseif ($clean -match '病例讨论$|疑难病例讨论$') {
        $category = 'discussion'; $suffix = '病例研讨'
        $core = ($clean -replace '疑难病例讨论$|病例讨论$','').Trim()
    } elseif ($clean -match '护理小讲课$|护理讲课$') {
        $category = 'lesson'; $suffix = '护理精讲课'
        $core = ($clean -replace '护理小讲课$|护理讲课$','').Trim()
    } elseif ($clean -match '健康宣教$|宣教$') {
        $category = 'education'; $suffix = '健康课堂'
        $core = ($clean -replace '健康宣教$|宣教$','').Trim()
    } elseif ($clean -match '预防与护理$') {
        $category = 'prevention'; $suffix = '防护要点课'
        $core = ($clean -replace '的?预防与护理$','').Trim()
    } elseif ($clean -match '护理$') {
        $category = 'nursing'; $suffix = '护理精要'
        $core = ($clean -replace '的?护理$','').Trim()
    } elseif ($clean -match '(?:工作|结业|进修|年中|年度)?汇报$|总结(?:及.*计划)?$') {
        $category = 'report'; $suffix = '实践复盘'
        $core = ($clean -replace '(?:工作|结业|进修|年中|年度)?汇报$|总结(?:及.*计划)?$','').Trim()
    } elseif ($clean -match '指南解读$|共识解读$') {
        $category = 'guideline'; $suffix = '临床解读'
        $core = ($clean -replace '指南解读$|共识解读$','').Trim()
    }
    $core = ($core -replace '^一例','' -replace '^一病一品','' -replace '(?:患者|病人|患儿)的?$','').Trim(' ','_','-','·')
    if ([string]::IsNullOrWhiteSpace($core)) { $core = $clean }

    $displayTitle = "$core$suffix"
    if ($displayTitle -ceq $clean) { $displayTitle = "$clean·新编" }
    if ($displayTitle.IndexOfAny([IO.Path]::GetInvalidFileNameChars()) -ge 0) { return $null }

    if ((Get-ArchiveReissueTitleUnits $displayTitle) -le 12.0) {
        return [pscustomobject]@{
            source_title = $clean; display_title = $displayTitle; cover_short_title = $displayTitle
            category = $category; policy = 'expanded-deterministic-v2'; short_title_policy = 'full_title_fits'
        }
    }

    $candidateTopics = [Collections.Generic.List[string]]::new()
    function Add-TopicCandidate([string]$Value) {
        $valueClean = (([string]$Value -replace '^一例','' -replace '^一病一品','' -replace '(?:患者|病人|患儿)的?$','' -replace '的$','' -replace '^(?:基于|应用)','').Trim(' ','_','-','·'))
        if (-not [string]::IsNullOrWhiteSpace($valueClean) -and -not $candidateTopics.Contains($valueClean)) { [void]$candidateTopics.Add($valueClean) }
    }

    if ($core -match '^(?<primary>.+?)(?:合并|并发|继发|术后|患者|病人|患儿)') { Add-TopicCandidate $Matches.primary }
    if ($core -match '(?:干预|防治|改善|守护)(?<target>.+)$') { Add-TopicCandidate $Matches.target }
    if ($core -match '基于.+?下(?<target>.+)$') {
        $basedTarget = [string]$Matches.target
        if ($basedTarget -match '^(?<focus>.+?)管理') { Add-TopicCandidate $Matches.focus }
        Add-TopicCandidate $basedTarget
    }
    Add-TopicCandidate $core
    foreach ($segment in @($core -split '[·，,：:（）()、]|合并|并发|继发|术后|患者|病人|患儿|干预|防治|改善|管理|的')) { Add-TopicCandidate $segment }

    $shortTitle = $null
    $shortPolicy = $null
    foreach ($topic in $candidateTopics) {
        $compact = ($topic -replace '^(?:高龄|重症|疑难)','').Trim()
        foreach ($candidate in @("$topic$suffix", $topic, "$compact$suffix", $compact)) {
            $units = Get-ArchiveReissueTitleUnits $candidate
            if ($units -ge 3.0 -and $units -le 12.0) {
                $shortTitle = $candidate
                $shortPolicy = 'topic_segment_plus_category'
                break
            }
        }
        if ($shortTitle) { break }
    }
    if (-not $shortTitle) {
        $prefix = Get-ArchiveReissuePrefixByUnits $core 8.0
        if ([string]::IsNullOrWhiteSpace($prefix)) { return $null }
        $shortTitle = "$prefix·精讲"
        $shortPolicy = 'explicit_prefix_abbreviation'
    }
    if ((Get-ArchiveReissueTitleUnits $shortTitle) -gt 12.0 -or $shortTitle.IndexOfAny([IO.Path]::GetInvalidFileNameChars()) -ge 0) { return $null }

    return [pscustomobject]@{
        source_title = $clean; display_title = $displayTitle; cover_short_title = $shortTitle
        category = $category; policy = 'expanded-deterministic-v2'; short_title_policy = $shortPolicy
    }
}
