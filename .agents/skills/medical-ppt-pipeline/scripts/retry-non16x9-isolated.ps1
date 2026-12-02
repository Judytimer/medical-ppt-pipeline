param(
    [Parameter(Mandatory = $true)] [string]$AssignmentsPath,
    [Parameter(Mandatory = $true)] [string]$AccountId,
    [string]$BadgeText = '成品',
    [string]$PhotoCraftCli
)

$ErrorActionPreference = 'Stop'
$scriptRoot = Split-Path -Parent $MyInvocation.MyCommand.Path
$runner = Join-Path $scriptRoot 'run-photocraft-two-up.ps1'
if (-not (Test-Path -LiteralPath $runner -PathType Leaf)) { throw "LINT_NON16X9_ADAPTER_BLOCKED: runner missing: $runner" }
$assignmentsFile = Get-Item -LiteralPath $AssignmentsPath -ErrorAction Stop
$record = Get-Content -LiteralPath $assignmentsFile.FullName -Raw -Encoding UTF8 | ConvertFrom-Json
$targets = @($record.assignments | Where-Object {
    [string]$_.status -eq 'LOCAL_FALLBACK' -and
    [string]$_.error -match 'slide aspect ratio [0-9.]+ is outside the calibrated 16:9 range'
})
$results = [Collections.Generic.List[object]]::new()

foreach ($item in $targets) {
    $previousError = [string]$item.error
    try {
        $outputDir = [string]$item.output
        if (Test-Path -LiteralPath $outputDir -PathType Container) {
            Move-Item -LiteralPath $outputDir -Destination "$outputDir.pre-non16x9-adapter-$(Get-Date -Format 'yyyyMMddHHmmss')"
        }
        $args = @{ InputPpt = [string]$item.ppt; Background = [string]$item.background; OutputDir = $outputDir; BadgeText = $BadgeText; AccountId = $AccountId; EnvironmentValidated = $true }
        if ($PhotoCraftCli) { $args.PhotoCraftCli = $PhotoCraftCli }
        $render = & $runner @args
        $manifestPath = Join-Path $outputDir 'local-run.json'
        if (-not (Test-Path -LiteralPath $manifestPath -PathType Leaf)) { throw 'LINT_NON16X9_ADAPTER_QA_FAIL: local run manifest missing.' }
        $manifest = Get-Content -LiteralPath $manifestPath -Raw -Encoding UTF8 | ConvertFrom-Json
        $valid = [string]$manifest.status -eq 'TECHNICAL_READY' -and
            [bool]$manifest.aspect_adapter.normalized_to_16x9 -and
            [string]$manifest.aspect_adapter.lint -eq 'LINT_NON16X9_LETTERBOX_ADAPTER' -and
            @($manifest.outputs).Count -gt 0 -and
            @($manifest.outputs | Where-Object { [string]$_.dimensions -ne '1200x1600' -or -not $_.provenance_tag.found }).Count -eq 0
        if (-not $valid) { throw 'LINT_NON16X9_ADAPTER_QA_FAIL: adapter provenance, output size, or output record validation failed.' }
        $item.status = 'TECHNICAL_READY'
        $item.error = $null
        $item | Add-Member -NotePropertyName resumed -NotePropertyValue $true -Force
        $item | Add-Member -NotePropertyName aspect_adapter -NotePropertyValue ([ordered]@{ lint='LINT_NON16X9_LETTERBOX_ADAPTER'; source_error=$previousError; mode=[string]$manifest.aspect_adapter.mode; verified_at=(Get-Date).ToString('o') }) -Force
        $results.Add([pscustomobject]@{ order=[int]$item.order; ppt=[IO.Path]::GetFileName([string]$item.ppt); status='TECHNICAL_READY'; lint='LINT_NON16X9_LETTERBOX_ADAPTER' })
    }
    catch {
        $item.error = "LINT_NON16X9_ADAPTER_FAILED: $($_.Exception.Message)"
        $results.Add([pscustomobject]@{ order=[int]$item.order; ppt=[IO.Path]::GetFileName([string]$item.ppt); status='LOCAL_FALLBACK'; lint='LINT_NON16X9_ADAPTER_FAILED'; error=$item.error })
    }
}

# Assignment checkpoints are shared by recovery/finalization.  Replace only
# after every target has an explicit per-project outcome, never mid-project.
$record.completed_at_utc = (Get-Date).ToUniversalTime().ToString('o')
$record.local_failures = @($record.assignments | Where-Object { [string]$_.status -ne 'TECHNICAL_READY' }).Count
$temporary = "$($assignmentsFile.FullName).non16x9.tmp"
$record | ConvertTo-Json -Depth 14 | Set-Content -LiteralPath $temporary -Encoding utf8NoBOM
Move-Item -LiteralPath $temporary -Destination $assignmentsFile.FullName -Force

[pscustomobject]@{ status=if(@($results | Where-Object status -ne 'TECHNICAL_READY').Count){'PARTIAL_LOCAL_FALLBACK'}else{'TECHNICAL_READY'}; account_id=$AccountId; attempted=$targets.Count; ready=@($results | Where-Object status -eq 'TECHNICAL_READY').Count; failed=@($results | Where-Object status -ne 'TECHNICAL_READY').Count; results=@($results) } | ConvertTo-Json -Depth 10
