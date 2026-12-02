param(
    [Parameter(Mandatory = $true)]
    [string[]]$InputPath,

    [Parameter(Mandatory = $true)]
    [string]$OutputJson
)

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.IO.Compression.FileSystem

$results = [System.Collections.Generic.List[object]]::new()

foreach ($path in $InputPath) {
    $resolved = (Resolve-Path -LiteralPath $path).Path
    $archive = $null
    try {
        $archive = [System.IO.Compression.ZipFile]::OpenRead($resolved)
        $slideEntries = @(
            $archive.Entries |
                Where-Object { $_.FullName -match '^ppt/slides/slide(\d+)\.xml$' } |
                Sort-Object { [int]([regex]::Match($_.FullName, 'slide(\d+)\.xml').Groups[1].Value) }
        )

        $slides = [System.Collections.Generic.List[object]]::new()
        foreach ($entry in $slideEntries) {
            $stream = $null
            $reader = $null
            try {
                $stream = $entry.Open()
                $reader = [System.IO.StreamReader]::new($stream)
                [xml]$xml = $reader.ReadToEnd()
            } finally {
                if ($reader) { $reader.Dispose() }
                elseif ($stream) { $stream.Dispose() }
            }

            $ns = [System.Xml.XmlNamespaceManager]::new($xml.NameTable)
            $ns.AddNamespace('p', 'http://schemas.openxmlformats.org/presentationml/2006/main')
            $ns.AddNamespace('a', 'http://schemas.openxmlformats.org/drawingml/2006/main')

            $texts = [System.Collections.Generic.List[string]]::new()
            $shapes = [System.Collections.Generic.List[object]]::new()
            $shapeIndex = 0
            foreach ($shape in $xml.SelectNodes('//p:sp', $ns)) {
                # 一个文本框里的每个段落单独成项：目录页的栏目往往就是同一个
                # 文本框里的多段文字，按段落切才能保留“一条一栏”。
                $paragraphs = @($shape.SelectNodes('./p:txBody/a:p', $ns))
                if ($paragraphs.Count -eq 0) { continue }
                $off = $shape.SelectSingleNode('./p:spPr/a:xfrm/a:off', $ns)
                $ext = $shape.SelectSingleNode('./p:spPr/a:xfrm/a:ext', $ns)
                $x = $(if ($off) { [int64]$off.x } else { -1 })
                $y = $(if ($off) { [int64]$off.y } else { -1 })
                $cx = $(if ($ext) { [int64]$ext.cx } else { -1 })
                $cy = $(if ($ext) { [int64]$ext.cy } else { -1 })
                $paraTexts = @($paragraphs | ForEach-Object {
                        $runs = @($_.SelectNodes('.//a:t', $ns) | ForEach-Object { [string]$_.InnerText })
                        (($runs -join '') -replace '\s+', ' ').Trim()
                    } | Where-Object { $_ })
                $splitMode = ($paraTexts.Count -ge 3 -and @($paraTexts | Where-Object { $_.Length -le 30 }).Count -eq $paraTexts.Count)
                if ($splitMode) {
                    # 目录条目常是同框多段，按段落各自成项
                    foreach ($para in $paraTexts) {
                        $texts.Add($para)
                        $shapes.Add([pscustomobject]@{ index = $shapeIndex; text = $para; x = $x; y = $y; cx = $cx; cy = $cy })
                        $shapeIndex++
                    }
                }
                elseif ($paraTexts.Count) {
                    # 两段以内的短语是同一句话被换行拆开，合并后才是完整栏目名；
                    # 中文直接拼接（“连续性”+“护理措施”），中英混排保留空格。
                    $joined = $paraTexts[0]
                    for ($k = 1; $k -lt $paraTexts.Count; $k++) {
                        $prevChar = $joined.Substring($joined.Length - 1)
                        $nextChar = $paraTexts[$k].Substring(0, 1)
                        $gap = if ($prevChar -match '[\u4e00-\u9fa5]' -and $nextChar -match '[\u4e00-\u9fa5]') { '' } else { ' ' }
                        $joined += $gap + $paraTexts[$k]
                    }
                    $joined = ($joined -replace '\s+', ' ').Trim()
                    $texts.Add($joined)
                    $shapes.Add([pscustomobject]@{ index = $shapeIndex; text = $joined; x = $x; y = $y; cx = $cx; cy = $cy })
                    $shapeIndex++
                }
            }

            $slideNumber = [int]([regex]::Match($entry.FullName, 'slide(\d+)\.xml').Groups[1].Value)
            $slides.Add([pscustomobject]@{
                slide = $slideNumber
                texts = @($texts)
                shapes = @($shapes)
            })
        }

        $results.Add([pscustomobject]@{
            path = $resolved
            slide_count = $slideEntries.Count
            slides = @($slides)
        })
    } finally {
        if ($archive) { $archive.Dispose() }
    }
}

$parent = Split-Path -Parent $OutputJson
if ($parent) { New-Item -ItemType Directory -Force -Path $parent | Out-Null }
$results | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $OutputJson -Encoding utf8
$results | Select-Object path, slide_count
