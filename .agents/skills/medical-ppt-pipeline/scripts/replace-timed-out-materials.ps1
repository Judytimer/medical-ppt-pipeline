param(
    [Parameter(Mandatory = $true)] [string]$ParentRunDir,
    [string]$BusinessRoot = 'F:\医疗\医疗拼图',
    [string]$RegistryDb = 'F:\医疗\_pipeline-state\account-material-registry.sqlite3',
    [ValidateRange(60, 3600)] [int]$PerPptTimeoutSeconds = 600,
    [ValidateRange(1, 10)] [int]$MaxReplacementAttempts = 3,
    [switch]$Apply
)

$ErrorActionPreference = 'Stop'
if ([string]::IsNullOrWhiteSpace($env:MEDICAL_PIPELINE_RUNNER_TOKEN)) {
    throw 'UNSUPPORTED_DIRECT_LAUNCH: timeout replacement must run through start-production-run.ps1.'
}

$scriptRoot = $PSScriptRoot
$parent = (Resolve-Path -LiteralPath $ParentRunDir).Path
$parentSummaryPath = Join-Path $parent 'six-account-run.json'
$parentPlanPath = Join-Path $parent 'batch-plan.json'
$backgroundDir = Join-Path $parent 'backgrounds'
$discover = Join-Path $scriptRoot 'discover-batch-inputs.ps1'
$planBuilder = Join-Path $scriptRoot 'new-batch-plan-from-outline.ps1'
$batchRunner = Join-Path $scriptRoot 'run-six-account-batch.ps1'
$registry = Join-Path $scriptRoot 'account-material-registry.py'
foreach ($required in @($parentSummaryPath, $parentPlanPath, $discover, $planBuilder, $batchRunner, $registry)) {
    if (-not (Test-Path -LiteralPath $required -PathType Leaf)) { throw "TIMEOUT_REPLACEMENT_BLOCKED: missing file: $required" }
}
if (-not (Test-Path -LiteralPath $backgroundDir -PathType Container)) { throw "TIMEOUT_REPLACEMENT_BLOCKED: missing background pool: $backgroundDir" }

$parentSummary = Get-Content -LiteralPath $parentSummaryPath -Raw -Encoding UTF8 | ConvertFrom-Json
$parentPlan = Get-Content -LiteralPath $parentPlanPath -Raw -Encoding UTF8 | ConvertFrom-Json
$parentBatchId = [string]$parentSummary.batch_id
$batchSubfolder = [string]$parentSummary.batch_subfolder
$runRoot = Split-Path -Parent $parent
$replacementRoot = Join-Path $parent 'timeout-replacements'
New-Item -ItemType Directory -Force -Path $replacementRoot | Out-Null

# Only search roots already authorized by the input contract or actually used
# by this parent plan. Never broaden to F:\医疗 or another drive.
$libraryRoots = [Collections.Generic.List[string]]::new()
$defaultActiveRoot = 'F:\医疗\10.14\1014更新\QQ新下载解压-20261022'
$confirmedParentRoot = 'F:\医疗\10.14\1014更新'
foreach ($root in @($defaultActiveRoot, $confirmedParentRoot)) {
    if ((Test-Path -LiteralPath $root -PathType Container) -and -not $libraryRoots.Contains($root)) { $libraryRoots.Add($root) }
}
$knownSupplementalRoots = @('F:\医疗\内容素材\1126更新')
$parentSources = @($parentPlan.accounts | ForEach-Object { @($_.items) } | ForEach-Object { [string]$_.source_ppt })
foreach ($root in $knownSupplementalRoots) {
    $usedByParent = @($parentSources | Where-Object { $_.StartsWith($root + '\', [StringComparison]::OrdinalIgnoreCase) }).Count -gt 0
    if ($usedByParent -and (Test-Path -LiteralPath $root -PathType Container) -and -not $libraryRoots.Contains($root)) { $libraryRoots.Add($root) }
}

$timeoutCases = [Collections.Generic.List[object]]::new()
$nonTimeoutFailures = [Collections.Generic.List[object]]::new()
foreach ($account in @($parentSummary.accounts)) {
    foreach ($failure in @($account.failed_projects)) {
        if ([string]$failure.error -match 'per-PPT timeout after \d+ seconds') {
            $timeoutCases.Add([pscustomobject]@{ account_id = [string]$account.account_id; failure = $failure })
        } else {
            $nonTimeoutFailures.Add([pscustomobject]@{ account_id = [string]$account.account_id; failure = $failure })
        }
    }
}
if ($nonTimeoutFailures.Count -gt 0) { throw 'TIMEOUT_REPLACEMENT_BLOCKED: parent run also contains non-timeout failures; replacement is intentionally limited to bounded timeouts.' }
if ($timeoutCases.Count -eq 0) {
    [ordered]@{ status = 'NO_TIMEOUT_FAILURES'; count = 0; parent_run = $parent } | ConvertTo-Json -Compress
    return
}

$records = [Collections.Generic.List[object]]::new()
$replacementSummaries = [Collections.Generic.List[object]]::new()
$excludedHashes = [Collections.Generic.List[string]]::new()

foreach ($caseIndex in 0..($timeoutCases.Count - 1)) {
    $case = $timeoutCases[$caseIndex]
    $accountId = [string]$case.account_id
    $failedName = [IO.Path]::GetFileName([string]$case.failure.ppt)
    $accountBase = Join-Path $parent (Join-Path 'accounts' $accountId)
    $contextPath = Join-Path $accountBase 'account-context.json'
    if (-not (Test-Path -LiteralPath $contextPath -PathType Leaf)) { throw "TIMEOUT_REPLACEMENT_BLOCKED: missing account context: $contextPath" }
    $context = Get-Content -LiteralPath $contextPath -Raw -Encoding UTF8 | ConvertFrom-Json
    $failedClaim = @($context.claims | Where-Object { [string]$_.name -ceq $failedName } | Select-Object -First 1)[0]
    if ($null -eq $failedClaim) { throw "TIMEOUT_REPLACEMENT_BLOCKED: failed source claim not found: $accountId/$failedName" }
    $failedHash = ([string]$failedClaim.sha256).ToUpperInvariant()
    if (-not $excludedHashes.Contains($failedHash)) { $excludedHashes.Add($failedHash) }

    # A timed-out source is terminal for this account. Release the active claim
    # but retain its hash as historical evidence so discovery never chooses it
    # again under another filename.
    $parentAgentId = "local-$batchSubfolder-scheduler"
    $releaseOutput = @(& py $registry --db $RegistryDb set-status --account-id $accountId --sha256 $failedHash --agent-id $parentAgentId --claim-token ([string]$failedClaim.claim_token) --status RELEASED --output-path $accountBase --notes "超过单份时限，已释放并改取新素材。" 2>&1)
    if ($LASTEXITCODE -ne 0) {
        $releaseText = $releaseOutput -join [Environment]::NewLine
        if ($releaseText -notmatch 'invalid transition RELEASED -> RELEASED') { throw "TIMEOUT_REPLACEMENT_BLOCKED: cannot release timed-out source: $releaseText" }
    }

    $slotSucceeded = $false
    for ($attempt = 1; $attempt -le $MaxReplacementAttempts -and -not $slotSucceeded; $attempt++) {
        $attemptTag = '{0:D2}-{1:D2}' -f ($caseIndex + 1), $attempt
        $attemptDir = Join-Path $replacementRoot $attemptTag
        New-Item -ItemType Directory -Force -Path $attemptDir | Out-Null
        $sourceManifest = Join-Path $attemptDir 'input-manifest.json'
        $replacementBatchId = "$parentBatchId-timeout-replacement-$attemptTag"
        $replacementPlan = Join-Path $attemptDir 'batch-plan.json'

        $selectedLibrary = $null
        $discoveryErrors = [Collections.Generic.List[string]]::new()
        foreach ($libraryRoot in $libraryRoots) {
            try {
                $null = & $discover -RequiredCount 1 -Accounts @($accountId) -OutputManifest $sourceManifest -LibraryRoot $libraryRoot -RegistryDb $RegistryDb -ExcludedSha256 @($excludedHashes) -CompactOutput
                $selectedLibrary = $libraryRoot
                break
            } catch {
                $discoveryErrors.Add("${libraryRoot}: $($_.Exception.Message)")
            }
        }
        if (-not $selectedLibrary) {
            throw "MATERIAL_POOL_EXHAUSTED: no eligible replacement for $accountId in authorized roots. $($discoveryErrors -join ' | ')"
        }
        $candidateManifest = Get-Content -LiteralPath $sourceManifest -Raw -Encoding UTF8 | ConvertFrom-Json
        $candidate = @($candidateManifest.files)[0]
        $candidateHash = ([string]$candidate.sha256).ToUpperInvariant()
        if (-not $excludedHashes.Contains($candidateHash)) { $excludedHashes.Add($candidateHash) }

        $planOutput = @(& $planBuilder -SourceManifest $sourceManifest -BatchId $replacementBatchId -BatchSubfolder $batchSubfolder -OutputPlan $replacementPlan -NoCoverPerAccount 0 -CompactOutput 2>&1)
        if (-not (Test-Path -LiteralPath $replacementPlan -PathType Leaf)) {
            $records.Add([pscustomobject]@{ slot = $caseIndex + 1; attempt = $attempt; account_id = $accountId; source = [string]$candidate.path; sha256 = $candidateHash; status = 'SEMANTIC_REJECTED'; detail = ($planOutput -join [Environment]::NewLine) })
            continue
        }

        try {
            & $batchRunner -PlanPath $replacementPlan -BackgroundDir $backgroundDir -RunRoot $runRoot -BusinessRoot $BusinessRoot -AgentId "local-$batchSubfolder-timeout-replacement-$attemptTag" -PreflightOnly -PerPptTimeoutSeconds $PerPptTimeoutSeconds | Out-Null
            $runArgs = @{
                PlanPath = $replacementPlan
                BackgroundDir = $backgroundDir
                RunRoot = $runRoot
                BusinessRoot = $BusinessRoot
                AgentId = "local-$batchSubfolder-timeout-replacement-$attemptTag"
                PerPptTimeoutSeconds = $PerPptTimeoutSeconds
            }
            if ($Apply) { $runArgs.Apply = $true }
            & $batchRunner @runArgs | Out-Null
        } catch {
            $records.Add([pscustomobject]@{ slot = $caseIndex + 1; attempt = $attempt; account_id = $accountId; source = [string]$candidate.path; sha256 = $candidateHash; status = 'NON_TIMEOUT_FAILURE'; detail = $_.Exception.Message })
            throw
        }

        $replacementRunDir = Join-Path $runRoot $replacementBatchId
        $replacementSummaryPath = Join-Path $replacementRunDir 'six-account-run.json'
        if (-not (Test-Path -LiteralPath $replacementSummaryPath -PathType Leaf)) { throw "TIMEOUT_REPLACEMENT_BLOCKED: replacement summary missing: $replacementSummaryPath" }
        $replacementSummary = Get-Content -LiteralPath $replacementSummaryPath -Raw -Encoding UTF8 | ConvertFrom-Json
        $replacementAccount = @($replacementSummary.accounts | Select-Object -First 1)[0]
        if ([string]$replacementAccount.status -eq $(if ($Apply) { 'INSTALLED' } else { 'TECHNICAL_READY' })) {
            $slotSucceeded = $true
            $replacementSummaries.Add([pscustomobject]@{
                slot = $caseIndex + 1
                account_id = $accountId
                failed_source = $failedName
                failed_sha256 = $failedHash
                replacement_source = [string]$candidate.path
                source_library = $selectedLibrary
                replacement_sha256 = $candidateHash
                replacement_project = [IO.Path]::GetFileNameWithoutExtension([string]$candidate.path)
                replacement_batch_id = $replacementBatchId
                replacement_run = $replacementRunDir
                collage_count = [int]$replacementAccount.collage_count
                cover_count = [int]$replacementAccount.cover_count
                status = if ($Apply) { 'INSTALLED' } else { 'TECHNICAL_READY' }
            })
            $records.Add([pscustomobject]@{ slot = $caseIndex + 1; attempt = $attempt; account_id = $accountId; source = [string]$candidate.path; source_library = $selectedLibrary; sha256 = $candidateHash; status = if ($Apply) { 'INSTALLED' } else { 'TECHNICAL_READY' }; detail = $replacementRunDir })
            continue
        }

        $replacementFailures = @($replacementAccount.failed_projects)
        $onlyTimeouts = $replacementFailures.Count -gt 0 -and @($replacementFailures | Where-Object { [string]$_.error -notmatch 'per-PPT timeout after \d+ seconds' }).Count -eq 0
        $records.Add([pscustomobject]@{ slot = $caseIndex + 1; attempt = $attempt; account_id = $accountId; source = [string]$candidate.path; sha256 = $candidateHash; status = if ($onlyTimeouts) { 'TIMEOUT_REPLACED_AGAIN' } else { 'NON_TIMEOUT_FAILURE' }; detail = [string]$replacementAccount.error })
        if (-not $onlyTimeouts) { throw "TIMEOUT_REPLACEMENT_BLOCKED: replacement failed for a non-timeout reason: $($replacementAccount.error)" }
    }
    if (-not $slotSucceeded) { throw "TIMEOUT_REPLACEMENT_EXHAUSTED: slot $($caseIndex + 1) exceeded $MaxReplacementAttempts new materials." }
}

$allInstalled = $Apply -and $replacementSummaries.Count -eq $timeoutCases.Count
if ($allInstalled) {
    foreach ($account in @($parentSummary.accounts)) {
        $accountReplacements = @($replacementSummaries | Where-Object account_id -eq ([string]$account.account_id))
        if ($accountReplacements.Count -eq 0) { continue }
        $oldFailures = @($account.failed_projects)
        $account.project_count = [int]$account.project_count + $accountReplacements.Count
        $account.failed_project_count = [Math]::Max(0, [int]$account.failed_project_count - $accountReplacements.Count)
        $account.collage_count = [int]$account.collage_count + (($accountReplacements.collage_count | Measure-Object -Sum).Sum)
        $account.cover_count = [int]$account.cover_count + (($accountReplacements.cover_count | Measure-Object -Sum).Sum)
        $account.status = if ([int]$account.failed_project_count -eq 0) { 'INSTALLED' } else { [string]$account.status }
        $account.error = if ([int]$account.failed_project_count -eq 0) { $null } else { [string]$account.error }
        $account.failed_projects = @()
        $account | Add-Member -NotePropertyName replaced_timeout_projects -NotePropertyValue $oldFailures -Force
        $account | Add-Member -NotePropertyName timeout_replacements -NotePropertyValue @($accountReplacements) -Force
    }
    $parentSummary.project_count = ($parentSummary.accounts.project_count | Measure-Object -Sum).Sum
    $parentSummary.isolated_project_count = ($parentSummary.accounts.failed_project_count | Measure-Object -Sum).Sum
    $parentSummary.collage_count = ($parentSummary.accounts.collage_count | Measure-Object -Sum).Sum
    $parentSummary.cover_count = ($parentSummary.accounts.cover_count | Measure-Object -Sum).Sum
    $parentSummary.failed_accounts = @($parentSummary.accounts | Where-Object status -ne 'INSTALLED').Count
    $parentSummary.accounts_needing_intervention = $parentSummary.failed_accounts
    $parentSummary.status = if ([int]$parentSummary.failed_accounts -eq 0) { 'INSTALLED' } else { 'REVIEW' }
    $parentSummary.cover_account_theme_status = if ([int]$parentSummary.failed_accounts -eq 0) { 'PASS' } else { 'PARTIAL_OR_REVIEW' }
    $parentSummary | Add-Member -NotePropertyName timeout_replacement -NotePropertyValue ([pscustomobject]@{ status = 'PASS'; replaced = $replacementSummaries.Count; policy = 'bounded-timeout-then-new-material-v1'; runs = @($replacementSummaries) }) -Force
    $tempSummary = "$parentSummaryPath.tmp-$PID"
    $parentSummary | ConvertTo-Json -Depth 16 | Set-Content -LiteralPath $tempSummary -Encoding utf8NoBOM
    Move-Item -LiteralPath $tempSummary -Destination $parentSummaryPath -Force
}

$reportPath = Join-Path $parent 'timeout-replacement-summary.json'
$report = [ordered]@{
    schema = 'medical-ppt-timeout-replacement-v1'
    status = if ($replacementSummaries.Count -eq $timeoutCases.Count) { if ($Apply) { 'INSTALLED' } else { 'TECHNICAL_READY' } } else { 'REVIEW' }
    parent_batch_id = $parentBatchId
    timeout_seconds = $PerPptTimeoutSeconds
    max_replacement_attempts = $MaxReplacementAttempts
    timeout_count = $timeoutCases.Count
    replacement_count = $replacementSummaries.Count
    replacements = @($replacementSummaries)
    attempts = @($records)
}
$report | ConvertTo-Json -Depth 12 | Set-Content -LiteralPath $reportPath -Encoding utf8NoBOM
[ordered]@{ status = $report.status; timeouts = $report.timeout_count; replacements = $report.replacement_count; report = $reportPath } | ConvertTo-Json -Compress
