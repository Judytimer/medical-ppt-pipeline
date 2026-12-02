param(
    [Parameter(Mandatory = $true)]
    [string]$CoverPath,

    [Parameter(Mandatory = $true)]
    [string]$ProjectName,

    [string]$Account = 'ppt赶稿库',

    [string]$RunDir,

    [string]$PendingRoot = 'F:\医疗\医疗拼图\待发布',

    [string]$OutputName = '成品封面图.png'
)

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Drawing

$source = (Resolve-Path -LiteralPath $CoverPath).Path
$accountRoot = Join-Path $PendingRoot $Account
if (-not (Test-Path -LiteralPath $accountRoot -PathType Container)) {
    throw "Pending account directory does not exist: $accountRoot"
}

$candidates = @(
    Get-ChildItem -LiteralPath $accountRoot -Directory |
        Where-Object { $_.Name -ceq $ProjectName }
)
if ($candidates.Count -ne 1) {
    throw "Expected exactly one pending project named '$ProjectName' under '$accountRoot'; found $($candidates.Count)."
}

$image = [System.Drawing.Image]::FromFile($source)
try {
    $width = $image.Width
    $height = $image.Height
} finally {
    $image.Dispose()
}
if ($width -ne 1200 -or $height -ne 1600) {
    throw "Cover must be 1200x1600; got ${width}x${height}: $source"
}

$projectDir = $candidates[0].FullName
$destination = Join-Path $projectDir $OutputName
$sourceHash = (Get-FileHash -LiteralPath $source -Algorithm SHA256).Hash
$status = 'installed'
$backupPath = $null

if (Test-Path -LiteralPath $destination -PathType Leaf) {
    $existingHash = (Get-FileHash -LiteralPath $destination -Algorithm SHA256).Hash
    if ($existingHash -eq $sourceHash) {
        $status = 'skipped_same_hash'
    } else {
        if (-not $RunDir) {
            $RunDir = Split-Path -Parent $source
        }
        $backupDir = Join-Path $RunDir (Join-Path 'replaced-business-covers' $ProjectName)
        New-Item -ItemType Directory -Force -Path $backupDir | Out-Null
        $stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
        $backupPath = Join-Path $backupDir "成品封面图_旧版_$stamp.png"
        Copy-Item -LiteralPath $destination -Destination $backupPath
        Copy-Item -LiteralPath $source -Destination $destination -Force
        $status = 'replaced_with_backup'
    }
} else {
    Copy-Item -LiteralPath $source -Destination $destination
}

$destinationHash = (Get-FileHash -LiteralPath $destination -Algorithm SHA256).Hash
if ($destinationHash -ne $sourceHash) {
    throw "Cover hash mismatch after installation: $destination"
}

# Keep exactly one cover in the business project directory. Superseded named
# variants remain recoverable from the run directory; collage PNGs are untouched.
if (-not $RunDir) {
    $RunDir = Split-Path -Parent $source
}
$variantRecords = [System.Collections.Generic.List[object]]::new()
$variants = @(
    Get-ChildItem -LiteralPath $projectDir -File |
        Where-Object { $_.Name -match '^成品封面图_.+\.png$' }
)
foreach ($variant in $variants) {
    $variantBackupDir = Join-Path $RunDir (Join-Path 'superseded-business-cover-variants' $ProjectName)
    New-Item -ItemType Directory -Force -Path $variantBackupDir | Out-Null
    $variantBackup = Join-Path $variantBackupDir $variant.Name
    if (Test-Path -LiteralPath $variantBackup -PathType Leaf) {
        $existingBackupHash = (Get-FileHash -LiteralPath $variantBackup -Algorithm SHA256).Hash
        $variantHash = (Get-FileHash -LiteralPath $variant.FullName -Algorithm SHA256).Hash
        if ($existingBackupHash -ne $variantHash) {
            $variantBackup = Join-Path $variantBackupDir ("{0}_{1}{2}" -f $variant.BaseName, (Get-Date -Format 'yyyyMMdd-HHmmss'), $variant.Extension)
        }
    }
    Copy-Item -LiteralPath $variant.FullName -Destination $variantBackup -Force
    Remove-Item -LiteralPath $variant.FullName -Force
    $variantRecords.Add([pscustomobject]@{
        removed = $variant.FullName
        backup = $variantBackup
    })
}

[pscustomobject]@{
    status = $status
    account = $Account
    project = $ProjectName
    source = $source
    destination = $destination
    backup = $backupPath
    width = $width
    height = $height
    sha256 = $sourceHash
    superseded_variants = @($variantRecords)
} | ConvertTo-Json -Depth 4 -Compress
