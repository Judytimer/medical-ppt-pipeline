param(
    [Parameter(Mandatory = $true)] [string]$InputDir,
    [Parameter(Mandatory = $true)] [string]$BackgroundDir,
    [Parameter(Mandatory = $true)] [string]$OutputRoot,
    [Parameter(Mandatory = $true)] [string[]]$Accounts,
    [ValidateSet(5)] [int]$PptsPerBackground = 5,
    [string]$BackgroundSourceManifest,
    [string]$BackgroundHistoryPath = 'F:\医疗\_pipeline-state\background-history.json',
    [string]$TaskId,
    [string]$BadgeText = '成品',
    [switch]$DisableBadge,
    [switch]$DisableProvenanceTag,
    [switch]$EnvironmentValidated,
    [string]$PhotoCraftCli
)

$ErrorActionPreference = 'Stop'
$scriptRoot = Split-Path -Parent $MyInvocation.MyCommand.Path
$batchRunner = Join-Path $scriptRoot 'run-photocraft-batch.ps1'
if (-not (Test-Path -LiteralPath $batchRunner -PathType Leaf)) { throw "Missing batch runner: $batchRunner" }
if (-not (Test-Path -LiteralPath $InputDir -PathType Container)) { throw "Input directory does not exist: $InputDir" }
if (-not (Test-Path -LiteralPath $BackgroundDir -PathType Container)) { throw "Background directory does not exist: $BackgroundDir" }

$normalizedAccounts = [System.Collections.Generic.List[string]]::new()
$seenAccounts = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
$invalidChars = [IO.Path]::GetInvalidFileNameChars()
foreach ($rawAccount in $Accounts) {
    $account = ([string]$rawAccount).Trim()
    if ([string]::IsNullOrWhiteSpace($account)) { throw 'Account IDs must not be empty.' }
    if ($account.IndexOfAny($invalidChars) -ge 0) { throw "Account ID contains a filename-invalid character: $account" }
    if (-not $seenAccounts.Add($account)) { throw "Duplicate account ID: $account" }
    $normalizedAccounts.Add($account)
}
if ($normalizedAccounts.Count -lt 2) { throw 'Multi-account mode requires at least two unique account IDs.' }

if (-not $TaskId) {
    $TaskId = Split-Path -Leaf ([IO.Path]::GetFullPath($OutputRoot).TrimEnd('\'))
}
New-Item -ItemType Directory -Path $OutputRoot -Force | Out-Null
$startedAt = (Get-Date).ToUniversalTime().ToString('o')
$results = [System.Collections.Generic.List[object]]::new()
$failedAccounts = 0

foreach ($account in $normalizedAccounts) {
    $accountOutput = Join-Path $OutputRoot $account
    $accountTaskId = "$TaskId-$account"
    $accountStatus = 'PENDING'
    $errorMessage = $null
    try {
        $arguments = @{
            InputDir = $InputDir
            BackgroundDir = $BackgroundDir
            OutputRoot = $accountOutput
            PptsPerBackground = $PptsPerBackground
            BackgroundHistoryPath = $BackgroundHistoryPath
            TaskId = $accountTaskId
            BadgeText = $BadgeText
            AccountId = $account
            CompactOutput = $true
        }
        if ($BackgroundSourceManifest) { $arguments.BackgroundSourceManifest = $BackgroundSourceManifest }
        if ($DisableBadge) { $arguments.DisableBadge = $true }
        if ($DisableProvenanceTag) { $arguments.DisableProvenanceTag = $true }
        if ($EnvironmentValidated) { $arguments.EnvironmentValidated = $true }
        if ($PhotoCraftCli) { $arguments.PhotoCraftCli = $PhotoCraftCli }
        $result = & $batchRunner @arguments | Select-Object -Last 1
        $accountStatus = [string]$result.status
    }
    catch {
        $failedAccounts++
        $accountStatus = 'LOCAL_FALLBACK'
        $errorMessage = $_.Exception.Message
    }

    $localRuns = @(Get-ChildItem -LiteralPath $accountOutput -Filter 'local-run.json' -File -Recurse -ErrorAction SilentlyContinue)
    $outputCount = 0
    $variantPages = 0
    $minimumPsnr = $null
    $maximumDhash = $null
    foreach ($runFile in $localRuns) {
        $run = Get-Content -LiteralPath $runFile.FullName -Raw -Encoding UTF8 | ConvertFrom-Json
        $outputCount += @($run.outputs).Count
        if ($run.account_slide_variant.enabled -and (Test-Path -LiteralPath $run.account_slide_variant.manifest -PathType Leaf)) {
            $fingerprint = Get-Content -LiteralPath $run.account_slide_variant.manifest -Raw -Encoding UTF8 | ConvertFrom-Json
            $variantPages += [int]$fingerprint.count
            $runMinimum = ($fingerprint.items.qa.psnr_db | Measure-Object -Minimum).Minimum
            $runMaximum = ($fingerprint.items.qa.dhash256_distance | Measure-Object -Maximum).Maximum
            if ($null -eq $minimumPsnr -or $runMinimum -lt $minimumPsnr) { $minimumPsnr = $runMinimum }
            if ($null -eq $maximumDhash -or $runMaximum -gt $maximumDhash) { $maximumDhash = $runMaximum }
        }
    }

    $results.Add([pscustomobject]@{
        account_id = $account
        status = $accountStatus
        output_root = [IO.Path]::GetFullPath($accountOutput)
        project_count = $localRuns.Count
        output_count = $outputCount
        variant_pages = $variantPages
        minimum_psnr_db = $minimumPsnr
        maximum_dhash256_distance = $maximumDhash
        assignments = Join-Path $accountOutput 'background-assignments.json'
        error = $errorMessage
    })
}

$completedAt = (Get-Date).ToUniversalTime().ToString('o')
$overallStatus = if ($failedAccounts -eq 0) { 'TECHNICAL_READY' } else { 'PARTIAL_LOCAL_FALLBACK' }
$record = [ordered]@{
    schema = 'medical-ppt-multi-account-run-v1'
    status = $overallStatus
    task_id = $TaskId
    started_at_utc = $startedAt
    completed_at_utc = $completedAt
    account_count = $normalizedAccounts.Count
    failed_accounts = $failedAccounts
    input_dir = [IO.Path]::GetFullPath($InputDir)
    background_dir = [IO.Path]::GetFullPath($BackgroundDir)
    output_root = [IO.Path]::GetFullPath($OutputRoot)
    accounts = $results
    content_review = 'SKIPPED_BY_USER; ORIGINAL_COPYRIGHT_CONFIRMED'
    scope_note = '详细项目、图片和指纹证据保存在各账号目录；此文件用于低词元状态读取。'
}
$recordPath = Join-Path $OutputRoot 'multi-account-run.json'
$record | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $recordPath -Encoding UTF8

$compact = [pscustomobject]@{
    status = $overallStatus
    account_count = $normalizedAccounts.Count
    failed_accounts = $failedAccounts
    project_count = ($results.project_count | Measure-Object -Sum).Sum
    output_count = ($results.output_count | Measure-Object -Sum).Sum
    variant_pages = ($results.variant_pages | Measure-Object -Sum).Sum
    record = $recordPath
}
if ($failedAccounts -gt 0) {
    $compact | ConvertTo-Json -Compress | Write-Error
    throw "$failedAccounts account(s) require fallback. See $recordPath"
}
$compact
