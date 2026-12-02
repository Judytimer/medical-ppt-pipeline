param(
    [string]$PendingRoot = 'F:\医疗\医疗拼图\待发布\ppt赶稿库',
    [string]$ArchiveRoot = 'F:\医疗\医疗拼图\归档\ppt赶稿库',
    [string]$ReportPath = 'F:\医疗\_pipeline-state\pending-archive-reconcile-latest.json',
    [switch]$Apply
)

$ErrorActionPreference = 'Stop'

foreach ($path in @($PendingRoot, $ArchiveRoot)) {
    if (-not (Test-Path -LiteralPath $path -PathType Container)) {
        throw "Required directory does not exist: $path"
    }
}

$pendingResolved = (Resolve-Path -LiteralPath $PendingRoot).Path.TrimEnd('\')
$archiveResolved = (Resolve-Path -LiteralPath $ArchiveRoot).Path.TrimEnd('\')
$pendingParent = Split-Path -Parent $pendingResolved
$archiveParent = Split-Path -Parent $archiveResolved
$archiveAccount = Split-Path -Leaf $archiveResolved
$pendingAccountRoot = $null
$pendingBatchSubfolder = $null

if ((Split-Path -Leaf $pendingParent) -eq '待发布') {
    # Legacy layout: 待发布\<账号>
    $pendingAccountRoot = $pendingResolved
} else {
    # Isolated batch layout: 待发布\<账号>\<批次子目录>
    $candidateAccountRoot = $pendingParent
    $candidatePendingRoot = Split-Path -Parent $candidateAccountRoot
    if ((Split-Path -Leaf $candidatePendingRoot) -eq '待发布') {
        $pendingAccountRoot = $candidateAccountRoot
        $pendingBatchSubfolder = Split-Path -Leaf $pendingResolved
    }
}

if (-not $pendingAccountRoot -or (Split-Path -Leaf $archiveParent) -ne '归档') {
    throw 'Safety check failed: pending root must be 待发布\账号 or 待发布\账号\批次子目录; archive root must be 归档\账号.'
}
if ((Split-Path -Leaf $pendingAccountRoot) -ne $archiveAccount) {
    throw 'Safety check failed: pending and archive account names differ.'
}

$pendingDirs = @(Get-ChildItem -LiteralPath $pendingResolved -Directory)
$archiveDirs = @(Get-ChildItem -LiteralPath $archiveResolved -Directory)
$rows = [System.Collections.Generic.List[object]]::new()

foreach ($archive in $archiveDirs) {
    $archivePngs = @(Get-ChildItem -LiteralPath $archive.FullName -File -Filter '*.png')
    if ($archivePngs.Count -eq 0) {
        $rows.Add([pscustomobject]@{
            archive = $archive.FullName
            pending = $null
            status = 'SKIP_ARCHIVE_HAS_NO_PNG'
            applied = $false
        })
        continue
    }

    # LINT_ISOLATED_BATCH_NEVER_AUTO_DELETE: a dated/batch pending folder is
    # an explicit delivery scope.  A same-named archive project is evidence
    # for review, never authority to delete the newly prepared batch output.
    # Legacy account-root reconciliation retains its established behaviour.
    if ($pendingBatchSubfolder) {
        $rows.Add([pscustomobject]@{
            archive = $archive.FullName
            archive_pngs = $archivePngs.Count
            pending = $null
            batch_subfolder = $pendingBatchSubfolder
            status = 'SKIP_ISOLATED_BATCH_DUPLICATE'
            applied = $false
        })
        continue
    }

    $matches = @($pendingDirs | Where-Object {
        $archive.Name -eq $_.Name -or $archive.Name.StartsWith($_.Name + '_', [System.StringComparison]::OrdinalIgnoreCase)
    } | Sort-Object { $_.Name.Length } -Descending)

    if ($matches.Count -eq 0) {
        $rows.Add([pscustomobject]@{
            archive = $archive.FullName
            pending = $null
            status = 'NO_PENDING_DUPLICATE'
            applied = $false
        })
        continue
    }

    $match = $matches[0]
    if ($matches.Count -gt 1 -and $matches[0].Name.Length -eq $matches[1].Name.Length) {
        $rows.Add([pscustomobject]@{
            archive = $archive.FullName
            pending = $null
            status = 'AMBIGUOUS_PENDING_MATCH'
            applied = $false
        })
        continue
    }

    $pendingPath = (Resolve-Path -LiteralPath $match.FullName).Path
    $requiredPrefix = $pendingResolved + [IO.Path]::DirectorySeparatorChar
    if (-not $pendingPath.StartsWith($requiredPrefix, [System.StringComparison]::OrdinalIgnoreCase)) {
        throw "Safety check failed: pending target escaped account root: $pendingPath"
    }

    $status = 'WOULD_DELETE_PENDING_DUPLICATE'
    $applied = $false
    if ($Apply) {
        Remove-Item -LiteralPath $pendingPath -Recurse -Force
        if (Test-Path -LiteralPath $pendingPath) {
            throw "Failed to delete pending duplicate: $pendingPath"
        }
        $status = 'DELETED_PENDING_DUPLICATE'
        $applied = $true
    }

    $rows.Add([pscustomobject]@{
        archive = $archive.FullName
        archive_pngs = $archivePngs.Count
        pending = $pendingPath
        pending_name = $match.Name
        match = if ($archive.Name -eq $match.Name) { 'exact' } else { 'archive_name_has_pending_prefix' }
        status = $status
        applied = $applied
    })
}

$report = [ordered]@{
    version = 1
    checked_at = (Get-Date).ToString('o')
    mode = if ($Apply) { 'apply' } else { 'dry-run' }
    account = $archiveAccount
    batch_subfolder = $pendingBatchSubfolder
    pending_root = $pendingResolved
    archive_root = $archiveResolved
    rows = $rows
    deleted_count = @($rows | Where-Object applied).Count
    pending_remaining = @(Get-ChildItem -LiteralPath $pendingResolved -Directory).Count
}

$reportDir = Split-Path -Parent $ReportPath
if ($reportDir) { New-Item -ItemType Directory -Force -Path $reportDir | Out-Null }
$report | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $ReportPath -Encoding UTF8
$report
