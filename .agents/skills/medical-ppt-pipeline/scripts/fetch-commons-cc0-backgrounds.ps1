param(
    [Parameter(Mandatory = $true)][string]$OutputDir,
    [int]$Count = 8,
    [int]$MinimumPixels = 1600,
    [int]$MaxAttempts = 12
)

# Fixed-rule source fetcher for the background staging area.  It records the
# Commons file page, author, license and original URL beside every download;
# selection and resizing remain the responsibility of bg_select.py.
$ErrorActionPreference = 'Stop'
if ($Count -lt 1) { throw 'Count must be positive.' }
New-Item -ItemType Directory -Force -Path $OutputDir | Out-Null
$existing = @(Get-ChildItem -LiteralPath $OutputDir -File -ErrorAction SilentlyContinue | Where-Object { $_.Extension -match '^\.(jpg|jpeg|png)$' }).Count

$api = 'https://commons.wikimedia.org/w/api.php'
$searchTerms = @(
    'incategory:Landscapes filetype:bitmap',
    'incategory:Mountains filetype:bitmap',
    'incategory:Lakes filetype:bitmap',
    'incategory:Forests filetype:bitmap',
    'incategory:Seascapes filetype:bitmap',
    'incategory:Sunsets filetype:bitmap'
)
$written = 0
$seen = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
# Resume safely: do not re-download a Commons original that was staged by an
# earlier interrupted invocation.
Get-ChildItem -LiteralPath $OutputDir -File -Filter '*.license.json' -ErrorAction SilentlyContinue | ForEach-Object {
    try {
        $known = Get-Content -LiteralPath $_.FullName -Raw -Encoding UTF8 | ConvertFrom-Json
        if ($known.original_file_url) { [void]$seen.Add([string]$known.original_file_url) }
    } catch { }
}
for ($attempt = 1; $attempt -le $MaxAttempts -and $written -lt $Count; $attempt++) {
    $search = [uri]::EscapeDataString($searchTerms[($attempt - 1) % $searchTerms.Count])
    # Braces are required: PowerShell treats a trailing ? as part of an
    # unbraced variable name (for example $api?), which silently dropped the
    # hostname and produced an invalid relative URI.
    # Ask Commons for a 2000px derivative.  Downloading original camera files
    # made the autonomous job look stalled and could exceed process timeouts.
    $uri = "${api}?action=query&format=json&generator=search&gsrnamespace=6&gsrsearch=$search&gsrlimit=50&prop=imageinfo&iiprop=url%7Csize%7Cextmetadata&iiurlwidth=2000"
    $response = Invoke-RestMethod -Uri $uri -TimeoutSec 60
    foreach ($page in @($response.query.pages.PSObject.Properties.Value)) {
        if ($written -ge $Count) { break }
        $info = @($page.imageinfo)[0]
        if ($null -eq $info) { continue }
        $url = [string]$info.url
        $downloadUrl = if ($info.thumburl) { [string]$info.thumburl } else { $url }
        $width = [int]$info.width; $height = [int]$info.height
        $meta = $info.extmetadata
        $license = [string]$meta.LicenseShortName.value
        $title = [string]$page.title
        $extension = [IO.Path]::GetExtension(($url -split '\?')[0]).ToLowerInvariant()
        if ($extension -notin @('.jpg', '.jpeg', '.png') -or [Math]::Min($width,$height) -lt $MinimumPixels) { continue }
        if ($license -notmatch '(?i)CC0|CC BY|Public domain') { continue }
        if (-not $seen.Add($url)) { continue }
        $name = 'commons_{0:D3}{1}' -f ($existing + $written + 1), $extension
        $file = Join-Path $OutputDir $name
        try {
            Invoke-WebRequest -Uri $downloadUrl -OutFile $file -TimeoutSec 60
            if ((Get-Item -LiteralPath $file).Length -lt 10240) { Remove-Item -LiteralPath $file -Force; continue }
            $pageTitle = [uri]::EscapeDataString($title.Replace(' ', '_'))
            $sidecar = [ordered]@{
                usable = $true; editable = $true
                source_page = "https://commons.wikimedia.org/wiki/$pageTitle"
                original_file_url = $url
                author = [string]$meta.Artist.value
                license = $license
            }
            $sidecar | ConvertTo-Json -Depth 4 | Set-Content -LiteralPath ($file + '.license.json') -Encoding utf8NoBOM
            $written++
        } catch { if (Test-Path -LiteralPath $file) { Remove-Item -LiteralPath $file -Force } }
    }
}
if ($written -lt $Count) { throw "BACKGROUND_FETCH_INCOMPLETE: downloaded $written of $Count requested candidates." }
[pscustomobject]@{ status = 'BACKGROUND_SOURCE_READY'; downloaded = $written; output = (Resolve-Path -LiteralPath $OutputDir).Path } | ConvertTo-Json -Compress
