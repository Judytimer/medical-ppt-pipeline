param(
    [Parameter(Mandatory = $true)] [string]$InputPpt,
    [Parameter(Mandatory = $true)] [string]$OutputJson,
    [Parameter(Mandatory = $true)] [string]$MediaDir
)

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.IO.Compression.FileSystem

function Read-ZipText([System.IO.Compression.ZipArchiveEntry]$Entry) {
    $stream = $Entry.Open()
    $reader = [System.IO.StreamReader]::new($stream)
    try { return $reader.ReadToEnd() }
    finally { $reader.Dispose() }
}

function Get-Text([System.Xml.XmlNode]$Node, [System.Xml.XmlNamespaceManager]$Ns) {
    return ((@($Node.SelectNodes('.//a:t', $Ns) | ForEach-Object { [string]$_.InnerText }) -join '') -replace '\s+', ' ').Trim()
}

$input = (Resolve-Path -LiteralPath $InputPpt).Path
$outputFull = [IO.Path]::GetFullPath($OutputJson)
$mediaFull = [IO.Path]::GetFullPath($MediaDir)
New-Item -ItemType Directory -Force -Path (Split-Path -Parent $outputFull), $mediaFull | Out-Null

$archive = [System.IO.Compression.ZipFile]::OpenRead($input)
try {
    $entryByName = @{}
    foreach ($entry in $archive.Entries) { $entryByName[$entry.FullName] = $entry }

    $mediaRows = [Collections.Generic.List[object]]::new()
    foreach ($entry in @($archive.Entries | Where-Object { $_.FullName -like 'ppt/media/*' -and $_.Name } | Sort-Object FullName)) {
        $name = Split-Path -Leaf $entry.FullName
        $target = Join-Path $mediaFull $name
        $source = $entry.Open()
        $dest = [IO.File]::Create($target)
        try { $source.CopyTo($dest) }
        finally { $source.Dispose(); $dest.Dispose() }
        $mediaRows.Add([pscustomobject]@{
            package_path = $entry.FullName
            extracted_path = $target
            bytes = (Get-Item -LiteralPath $target).Length
            sha256 = (Get-FileHash -LiteralPath $target -Algorithm SHA256).Hash
        })
    }

    $slides = [Collections.Generic.List[object]]::new()
    $slideEntries = @($archive.Entries | Where-Object { $_.FullName -match '^ppt/slides/slide(\d+)\.xml$' } |
        Sort-Object { [int]([regex]::Match($_.FullName, 'slide(\d+)\.xml').Groups[1].Value) })

    foreach ($entry in $slideEntries) {
        $slideNumber = [int]([regex]::Match($entry.FullName, 'slide(\d+)\.xml').Groups[1].Value)
        [xml]$xml = Read-ZipText $entry
        $ns = [Xml.XmlNamespaceManager]::new($xml.NameTable)
        $ns.AddNamespace('p', 'http://schemas.openxmlformats.org/presentationml/2006/main')
        $ns.AddNamespace('a', 'http://schemas.openxmlformats.org/drawingml/2006/main')
        $ns.AddNamespace('r', 'http://schemas.openxmlformats.org/officeDocument/2006/relationships')

        $rels = @{}
        $relsName = "ppt/slides/_rels/slide$slideNumber.xml.rels"
        if ($entryByName.ContainsKey($relsName)) {
            [xml]$relsXml = Read-ZipText $entryByName[$relsName]
            foreach ($rel in @($relsXml.Relationships.Relationship)) { $rels[[string]$rel.Id] = [string]$rel.Target }
        }

        $textRows = [Collections.Generic.List[object]]::new()
        $title = $null
        foreach ($shape in @($xml.SelectNodes('//p:sp', $ns))) {
            $text = Get-Text $shape $ns
            if (-not $text) { continue }
            $off = $shape.SelectSingleNode('./p:spPr/a:xfrm/a:off', $ns)
            $ext = $shape.SelectSingleNode('./p:spPr/a:xfrm/a:ext', $ns)
            $ph = $shape.SelectSingleNode('./p:nvSpPr/p:nvPr/p:ph', $ns)
            $placeholder = if ($ph) { [string]$ph.type } else { $null }
            if (-not $title -and $placeholder -in @('title', 'ctrTitle')) { $title = $text }
            $textRows.Add([pscustomobject]@{
                text = $text
                placeholder = $placeholder
                x = if ($off) { [int64]$off.x } else { $null }
                y = if ($off) { [int64]$off.y } else { $null }
                cx = if ($ext) { [int64]$ext.cx } else { $null }
                cy = if ($ext) { [int64]$ext.cy } else { $null }
            })
        }
        if (-not $title -and $textRows.Count) { $title = [string]$textRows[0].text }

        $tables = [Collections.Generic.List[object]]::new()
        foreach ($table in @($xml.SelectNodes('//a:tbl', $ns))) {
            $rows = [Collections.Generic.List[object]]::new()
            foreach ($row in @($table.SelectNodes('./a:tr', $ns))) {
                $rows.Add(@($row.SelectNodes('./a:tc', $ns) | ForEach-Object { Get-Text $_ $ns }))
            }
            $tables.Add([pscustomobject]@{ row_count = $rows.Count; column_count = if ($rows.Count) { $rows[0].Count } else { 0 }; rows = @($rows) })
        }

        $pictures = [Collections.Generic.List[object]]::new()
        foreach ($pic in @($xml.SelectNodes('//p:pic', $ns))) {
            $blip = $pic.SelectSingleNode('./p:blipFill/a:blip', $ns)
            $rid = if ($blip) { [string]$blip.GetAttribute('embed', 'http://schemas.openxmlformats.org/officeDocument/2006/relationships') } else { $null }
            $target = if ($rid -and $rels.ContainsKey($rid)) { [string]$rels[$rid] } else { $null }
            $packagePath = if ($target) { 'ppt/' + (($target -replace '^\.\./', '') -replace '\\', '/') } else { $null }
            $off = $pic.SelectSingleNode('./p:spPr/a:xfrm/a:off', $ns)
            $ext = $pic.SelectSingleNode('./p:spPr/a:xfrm/a:ext', $ns)
            $cNvPr = $pic.SelectSingleNode('./p:nvPicPr/p:cNvPr', $ns)
            $pictures.Add([pscustomobject]@{
                relationship_id = $rid
                package_path = $packagePath
                extracted_path = if ($packagePath) { Join-Path $mediaFull (Split-Path -Leaf $packagePath) } else { $null }
                name = if ($cNvPr) { [string]$cNvPr.name } else { $null }
                description = if ($cNvPr) { [string]$cNvPr.descr } else { $null }
                x = if ($off) { [int64]$off.x } else { $null }
                y = if ($off) { [int64]$off.y } else { $null }
                cx = if ($ext) { [int64]$ext.cx } else { $null }
                cy = if ($ext) { [int64]$ext.cy } else { $null }
            })
        }

        $slides.Add([pscustomobject]@{
            page = $slideNumber
            title = $title
            texts = @($textRows)
            tables = @($tables)
            pictures = @($pictures)
            ocr = [pscustomobject]@{ used = $false; reason = 'Editable text was present; OCR was not required for the MVP.' }
        })
    }

    $result = [ordered]@{
        schema_version = '1.0'
        extracted_at_utc = (Get-Date).ToUniversalTime().ToString('o')
        source = [ordered]@{
            path = $input
            bytes = (Get-Item -LiteralPath $input).Length
            sha256 = (Get-FileHash -LiteralPath $input -Algorithm SHA256).Hash
            slide_count = $slides.Count
        }
        slides = @($slides)
        media = @($mediaRows)
    }
    $result | ConvertTo-Json -Depth 12 | Set-Content -LiteralPath $outputFull -Encoding utf8NoBOM
    [pscustomobject]@{ status = 'EXTRACTED'; slides = $slides.Count; media = $mediaRows.Count; output = $outputFull }
}
finally { $archive.Dispose() }
