param(
    [Parameter(Mandatory = $true)] [string]$InputManifest,
    [Parameter(Mandatory = $true)] [string]$RunRoot,
    [switch]$CompactOutput
)

$ErrorActionPreference = 'Stop'

if (-not (Test-Path -LiteralPath $InputManifest -PathType Leaf)) {
    throw "PPT_OUTPUT_REVIEW: input manifest does not exist: $InputManifest"
}
if (-not (Test-Path -LiteralPath $RunRoot -PathType Container)) {
    throw "PPT_OUTPUT_REVIEW: run root does not exist: $RunRoot"
}
$runResolved = (Resolve-Path -LiteralPath $RunRoot).Path.TrimEnd('\')
$manifest = Get-Content -LiteralPath $InputManifest -Raw -Encoding UTF8 | ConvertFrom-Json
if ([string]$manifest.status -ne 'INPUT_READY') {
    throw "PPT_OUTPUT_REVIEW: input manifest status is not INPUT_READY: $($manifest.status)"
}

$sourceHashes = @{}
foreach ($file in @($manifest.files)) {
    $hash = ([string]$file.sha256).ToUpperInvariant()
    if ($hash) { $sourceHashes[$hash] = [string]$file.name }
}

$pptFiles = @(Get-ChildItem -LiteralPath $runResolved -Recurse -File |
    Where-Object Extension -in @('.pptx', '.ppt'))
$violations = [System.Collections.Generic.List[object]]::new()
$snapshots = [System.Collections.Generic.List[object]]::new()
foreach ($file in $pptFiles) {
    $relative = $file.FullName.Substring($runResolved.Length).TrimStart('\')
    $segments = @($relative -split '[\\/]')
    $underSnapshot = $segments -contains 'input-snapshot'
    $hash = (Get-FileHash -LiteralPath $file.FullName -Algorithm SHA256).Hash.ToUpperInvariant()
    $hashMatches = $sourceHashes.ContainsKey($hash)
    if ($underSnapshot -and $hashMatches) {
        $snapshots.Add([pscustomobject]@{
            path = $file.FullName
            sha256 = $hash
            source_name = $sourceHashes[$hash]
        })
    } else {
        $violations.Add([pscustomobject]@{
            path = $file.FullName
            under_input_snapshot = $underSnapshot
            hash_matches_input = $hashMatches
            reason = if (-not $underSnapshot) { 'PPT exists outside input-snapshot' } else { 'Snapshot hash does not match any declared input' }
        })
    }
}

$result = [ordered]@{
    status = if ($violations.Count -eq 0) { 'PASS' } else { 'REVIEW' }
    run_root = $runResolved
    ppt_files_found = $pptFiles.Count
    valid_readonly_snapshots = $snapshots.Count
    generated_or_modified_ppt_count = $violations.Count
    snapshots = $snapshots
    violations = $violations
}
if ($violations.Count -gt 0) {
    $detail = @($violations | ForEach-Object path) -join '; '
    throw "PPT_OUTPUT_REVIEW: generated, modified, or misplaced PPT file(s) found: $detail"
}
if ($CompactOutput) {
    [pscustomobject]@{
        status = 'PASS'
        ppt_files_found = $pptFiles.Count
        valid_readonly_snapshots = $snapshots.Count
        generated_or_modified_ppt_count = 0
    }
} else {
    $result
}
