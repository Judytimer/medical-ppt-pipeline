param(
    [Parameter(Mandatory = $true)] [string]$RunDir,
    [string]$BusinessRoot = 'F:\医疗\医疗拼图',
    [string]$AgentId = 'codex-root',
    [switch]$Apply,
    [switch]$RepairCoverMappings
)

$ErrorActionPreference = 'Stop'
$workspace = Split-Path -Parent $PSScriptRoot
$skillScripts = Join-Path $workspace '.agents\skills\medical-ppt-pipeline\scripts'
$skillRoot = Split-Path -Parent $skillScripts
$finalizer = Join-Path $skillScripts 'finalize-technical-run.ps1'
$coverBuilder = Join-Path $skillScripts 'build_medical_covers.py'
$coverInstaller = Join-Path $skillScripts 'install-cover-batch.ps1'
$coverAuditor = Join-Path $skillScripts 'audit-cover-account-theme.py'
$reconciler = Join-Path $skillScripts 'reconcile-pending-archive.ps1'
$registry = Join-Path $skillScripts 'account-material-registry.py'
$registryDb = 'F:\医疗\_pipeline-state\account-material-registry.sqlite3'
$profilesPath = Join-Path $skillRoot 'assets\account-profiles\six-accounts-v1.json'
$reporter = Join-Path $PSScriptRoot 'write-six-account-report.ps1'

foreach ($required in @($finalizer, $coverBuilder, $coverInstaller, $coverAuditor, $reconciler, $registry, $profilesPath, $reporter)) {
    if (-not (Test-Path -LiteralPath $required -PathType Leaf)) { throw "RECOVERY_BLOCKED: missing required resource: $required" }
}

function Write-Json([object]$Value, [string]$Path, [int]$Depth = 14) {
    $Value | ConvertTo-Json -Depth $Depth | Set-Content -LiteralPath $Path -Encoding utf8NoBOM
}
function Invoke-Registry([string[]]$Arguments) {
    $result = @(& py $registry --db $registryDb @Arguments 2>&1)
    if ($LASTEXITCODE -ne 0) { throw "REGISTRY_RECOVERY_BLOCKED: $($result -join [Environment]::NewLine)" }
}

$run = (Resolve-Path -LiteralPath $RunDir).Path.TrimEnd('\')
$planPath = Join-Path $run 'batch-plan.json'
$summaryPath = Join-Path $run 'six-account-run.json'
if (-not (Test-Path -LiteralPath $planPath -PathType Leaf) -or -not (Test-Path -LiteralPath $summaryPath -PathType Leaf)) { throw 'RECOVERY_BLOCKED: run plan or summary is missing.' }
$plan = Get-Content -LiteralPath $planPath -Raw -Encoding UTF8 | ConvertFrom-Json
$summary = Get-Content -LiteralPath $summaryPath -Raw -Encoding UTF8 | ConvertFrom-Json
$profiles = Get-Content -LiteralPath $profilesPath -Raw -Encoding UTF8 | ConvertFrom-Json
$policyPath = [IO.Path]::GetFullPath([string]$profiles.theme_policy)
if (-not (Test-Path -LiteralPath $policyPath -PathType Leaf)) { throw "RECOVERY_BLOCKED: cover policy is missing: $policyPath" }
$batchSubfolder = if ($plan.batch_subfolder) { [string]$plan.batch_subfolder } else { $null }
$recoveryRows = [Collections.Generic.List[object]]::new()

foreach ($planAccount in @($plan.accounts)) {
    $account = [string]$planAccount.account_id
    $accountBase = Join-Path (Join-Path $run 'accounts') $account
    $assignmentPath = Join-Path (Join-Path $accountBase 'collages') 'background-assignments.json'
    $checkpointPath = Join-Path $accountBase 'account-result.json'
    if (-not (Test-Path -LiteralPath $assignmentPath -PathType Leaf) -or -not (Test-Path -LiteralPath $checkpointPath -PathType Leaf)) { continue }
    $checkpoint = Get-Content -LiteralPath $checkpointPath -Raw -Encoding UTF8 | ConvertFrom-Json
    $recoverableStatuses = @('REVIEW', 'PARTIAL_INSTALLED', 'PARTIAL_TECHNICAL_READY', 'RECOVERY_REVIEW')
    if ($RepairCoverMappings) { $recoverableStatuses += 'INSTALLED' }
    if ([string]$checkpoint.status -notin $recoverableStatuses) { continue }
    $assignments = Get-Content -LiteralPath $assignmentPath -Raw -Encoding UTF8 | ConvertFrom-Json
    $ready = @($assignments.assignments | Where-Object { [string]$_.status -eq 'TECHNICAL_READY' })
    $failed = @($assignments.assignments | Where-Object { [string]$_.status -ne 'TECHNICAL_READY' })
    $indexedItems = [Collections.Generic.List[object]]::new()
    for ($itemIndex = 0; $itemIndex -lt @($planAccount.items).Count; $itemIndex++) {
        $planItem = $planAccount.items[$itemIndex]
        $planItem | Add-Member -NotePropertyName order -NotePropertyValue ($itemIndex + 1) -Force
        $indexedItems.Add($planItem)
    }
    if ($ready.Count -eq 0) {
        $recoveryRows.Add([pscustomobject]@{ account_id = $account; status = 'NEEDS_INTERVENTION'; ready_projects = 0; isolated_projects = $failed.Count; error = 'No ready project is available to recover.' })
        continue
    }
    try {
        # Rendering order follows the snapshot-directory filename order, while
        # plan order is semantic only.  Reconnect the two by source filename.
        $itemBySourceName = @{}
        foreach ($candidateItem in $indexedItems) {
            $sourceName = [IO.Path]::GetFileName([string]$candidateItem.source_ppt).ToLowerInvariant()
            if ($itemBySourceName.ContainsKey($sourceName)) { throw "Duplicate planned source filename: $sourceName" }
            $itemBySourceName[$sourceName] = $candidateItem
        }
        $readyPairs = [Collections.Generic.List[object]]::new()
        foreach ($assignment in $ready) {
            $sourceName = [IO.Path]::GetFileName([string]$assignment.ppt).ToLowerInvariant()
            if (-not $itemBySourceName.ContainsKey($sourceName)) { throw "Assignment has no planned source match: $sourceName" }
            $readyPairs.Add([pscustomobject]@{ item = $itemBySourceName[$sourceName]; assignment = $assignment })
        }
        $readyItems = @($readyPairs | ForEach-Object { $_.item })
        $readyAssignmentRecord = [ordered]@{}
        foreach ($property in $assignments.PSObject.Properties) { $readyAssignmentRecord[$property.Name] = $property.Value }
        $readyAssignmentRecord.assignments = @($ready)
        $readyAssignmentRecord.ppt_count = $ready.Count
        $readyAssignmentRecord.local_failures = $failed.Count
        $readyAssignmentPath = Join-Path (Join-Path $accountBase 'collages') 'ready-background-assignments.json'
        Write-Json $readyAssignmentRecord $readyAssignmentPath

        $pendingRoot = Join-Path (Join-Path $BusinessRoot '待发布') $account
        if ($batchSubfolder) { $pendingRoot = Join-Path $pendingRoot $batchSubfolder }
        if ($Apply -and -not (Test-Path -LiteralPath $pendingRoot -PathType Container)) { New-Item -ItemType Directory -Path $pendingRoot -Force | Out-Null }

        $profile = @($profiles.accounts | Where-Object { [string]$_.account_id -eq $account } | Select-Object -First 1)[0]
        if ($null -eq $profile) { throw "Account profile is missing: $account" }
        $coverItems = [Collections.Generic.List[object]]::new()
        foreach ($pair in @($readyPairs | Where-Object { $_.item.include_cover -ne $false })) {
            $item = $pair.item
            $source = $pair.assignment
            $filename = '{0:D2}_成品封面.png' -f [int]$source.order
            $coverItems.Add([ordered]@{
                account_id = $account; project_name = [IO.Path]::GetFileNameWithoutExtension([string]$source.ppt); display_title = [string]$item.display_title;
                source_ppt = [string]$source.ppt; background = (Join-Path ([string]$profile.cover_root) ([string]$item.cover_theme));
                points = @($item.points); filename = $filename; cover_path = "covers/$filename"; business_state = 'pending'
            })
        }
        $coverManifest = Join-Path $accountBase 'cover-manifest.json'
        Write-Json ([ordered]@{ items = @($coverItems) }) $coverManifest

        $collagesInstalled = if (Test-Path -LiteralPath $pendingRoot -PathType Container) { @(Get-ChildItem -LiteralPath $pendingRoot -Directory).Count -ge $ready.Count } else { $false }
        $coversInstalled = if ($RepairCoverMappings) { $false } elseif ($coverItems.Count -eq 0) { $true } elseif (Test-Path -LiteralPath $pendingRoot -PathType Container) { @(Get-ChildItem -LiteralPath $pendingRoot -Recurse -File -Filter '成品封面图.png').Count -ge $coverItems.Count } else { $false }

        if ($coverItems.Count -and -not $coversInstalled) {
            $build = @(& py $coverBuilder $coverManifest --out-dir (Join-Path $accountBase 'covers') 2>&1)
            if ($LASTEXITCODE -ne 0) { throw "Cover build failed: $($build -join [Environment]::NewLine)" }
            $coverAudit = Join-Path $accountBase 'cover-account-theme-audit.json'
            $audit = @(& py $coverAuditor --profiles $profilesPath --policy $policyPath --account-id $account --cover-manifest $coverManifest --require-account-field --require-generated --output $coverAudit --compact-summary 2>&1)
            if ($LASTEXITCODE -ne 0) { throw "Cover QA failed: $($audit -join [Environment]::NewLine)" }
        }
        if (-not $collagesInstalled) {
            $finalizeArgs = @{ RunRoot = $accountBase; OutputsRoot = (Join-Path $accountBase 'collages'); AssignmentsPath = $readyAssignmentPath; PendingRoot = $pendingRoot; SourceRoot = $accountBase; MarkerLabel = "recovery-$($plan.batch_id)-$account" }
            if (-not $Apply) { $finalizeArgs.ValidateOnly = $true }
            & $finalizer @finalizeArgs | Out-Null
        }
        if ($Apply -and $coverItems.Count -and -not $coversInstalled) {
            & $coverInstaller -ManifestPath $coverManifest -BusinessRoot $BusinessRoot -Account $account -PendingRootOverride $pendingRoot -RunDir $accountBase | Out-Null
            & $coverInstaller -ManifestPath $coverManifest -BusinessRoot $BusinessRoot -Account $account -PendingRootOverride $pendingRoot -RunDir $accountBase -Apply | Out-Null
            if ($RepairCoverMappings) {
                foreach ($pair in @($readyPairs | Where-Object { $_.item.include_cover -eq $false })) {
                    $projectRoot = Join-Path $pendingRoot ([IO.Path]::GetFileNameWithoutExtension([string]$pair.assignment.ppt))
                    $unexpectedCover = Join-Path $projectRoot '成品封面图.png'
                    if (Test-Path -LiteralPath $unexpectedCover -PathType Leaf) { Remove-Item -LiteralPath $unexpectedCover -Force }
                }
            }
            $installedAudit = Join-Path $accountBase 'cover-account-theme-install-audit.json'
            $audit = @(& py $coverAuditor --profiles $profilesPath --policy $policyPath --account-id $account --cover-manifest $coverManifest --require-account-field --require-generated --business-root $BusinessRoot --pending-account-root $pendingRoot --require-installed --output $installedAudit --compact-summary 2>&1)
            if ($LASTEXITCODE -ne 0) { throw "Installed cover QA failed: $($audit -join [Environment]::NewLine)" }
        }
        if ($Apply -and (-not $collagesInstalled -or -not $coversInstalled)) {
            $archiveRoot = Join-Path (Join-Path $BusinessRoot '归档') $account
            & $reconciler -PendingRoot $pendingRoot -ArchiveRoot $archiveRoot -ReportPath (Join-Path $accountBase 'pending-archive-reconcile-dry-run.json') | Out-Null
            & $reconciler -PendingRoot $pendingRoot -ArchiveRoot $archiveRoot -ReportPath (Join-Path $accountBase 'pending-archive-reconcile.json') -Apply | Out-Null
        }

        # A cover-map repair does not alter a rendered PPT or its registry
        # lifecycle.  Skip the expensive registry-context read in this mode;
        # that avoids coupling asset repair to unrelated historic assignments.
        if (-not $RepairCoverMappings) {
            $contextPath = Join-Path $accountBase 'account-context.json'
            if (-not (Test-Path -LiteralPath $contextPath -PathType Leaf)) { throw 'Account claim context is missing.' }
            $context = Get-Content -LiteralPath $contextPath -Raw -Encoding UTF8 | ConvertFrom-Json
            $registryText = @(& py $registry --db $registryDb context --account-id $account 2>&1)
            if ($LASTEXITCODE -ne 0) { throw "REGISTRY_RECOVERY_BLOCKED: $($registryText -join [Environment]::NewLine)" }
            $registryContext = ($registryText | Select-Object -Last 1) | ConvertFrom-Json
            $registryByHash = @{}
            foreach ($assignment in @($registryContext.assignments | Where-Object { [string]$_.run_id -eq [string]$plan.batch_id })) { $registryByHash[[string]$assignment.source_sha256] = [string]$assignment.status }
            foreach ($claim in @($context.claims)) {
                $item = @($indexedItems | Where-Object { [IO.Path]::GetFileName([string]$_.source_ppt) -eq [string]$claim.name } | Select-Object -First 1)[0]
                if ($null -eq $item) { throw "Claim is not in plan: $($claim.name)" }
                $isReady = @($readyPairs | Where-Object { [string]$_.item.source_sha256 -eq [string]$claim.sha256 }).Count -gt 0
                if (-not $isReady) { continue }
                $currentStatus = $registryByHash[[string]$claim.sha256]
                if ($currentStatus -eq 'INSTALLED') { continue }
                if ($currentStatus -notin @('PROCESSING', 'TECHNICAL_READY')) {
                    Invoke-Registry @('set-status', '--account-id', $account, '--sha256', [string]$claim.sha256, '--agent-id', $AgentId, '--claim-token', [string]$claim.claim_token, '--status', 'PROCESSING')
                    $currentStatus = 'PROCESSING'
                }
                if ($currentStatus -eq 'PROCESSING') {
                    Invoke-Registry @('set-status', '--account-id', $account, '--sha256', [string]$claim.sha256, '--agent-id', $AgentId, '--claim-token', [string]$claim.claim_token, '--status', 'TECHNICAL_READY', '--output-path', $accountBase, '--executor', 'photocraft-local-auto-route-v1', '--notes', '本地恢复已复核技术 QA。')
                }
                if ($Apply) { Invoke-Registry @('set-status', '--account-id', $account, '--sha256', [string]$claim.sha256, '--agent-id', $AgentId, '--claim-token', [string]$claim.claim_token, '--status', 'INSTALLED', '--output-path', $accountBase, '--executor', 'photocraft-local-auto-route-v1', '--notes', '本地恢复已入库。') }
            }
        }
        $status = if ($failed.Count) { if ($Apply) { 'PARTIAL_INSTALLED' } else { 'PARTIAL_TECHNICAL_READY' } } elseif ($Apply) { 'INSTALLED' } else { 'TECHNICAL_READY' }
        $recovered = [ordered]@{
            account_id = $account; status = $status; project_count = $ready.Count; planned_project_count = $indexedItems.Count; failed_project_count = $failed.Count;
            collage_count = @(Get-ChildItem -LiteralPath (Join-Path $accountBase 'collages') -Recurse -File -Filter '拼图_*.png').Count;
            cover_count = @(Get-ChildItem -LiteralPath (Join-Path $accountBase 'covers') -File -Filter '*.png' -ErrorAction SilentlyContinue).Count;
            no_cover_count = @($readyPairs | Where-Object { $_.item.include_cover -eq $false }).Count;
            output_root = $accountBase; error = $(if ($failed.Count) { "PARTIAL_LOCAL_FALLBACK: $($failed.Count) project(s) isolated." } else { $null });
            failed_projects = @($failed | ForEach-Object { [ordered]@{ order = [int]$_.order; ppt = [string]$_.ppt; error = [string]$_.error } }); recovered_at = (Get-Date).ToString('o')
        }
        Write-Json $recovered $checkpointPath
        $recoveryRows.Add([pscustomobject]$recovered)
    } catch {
        $recoveryError = $_.Exception.Message
        $checkpoint | Add-Member -NotePropertyName status -NotePropertyValue 'RECOVERY_REVIEW' -Force
        $checkpoint | Add-Member -NotePropertyName error -NotePropertyValue $recoveryError -Force
        $checkpoint | Add-Member -NotePropertyName recovery_checked_at -NotePropertyValue (Get-Date).ToString('o') -Force
        Write-Json $checkpoint $checkpointPath
        $recoveryRows.Add([pscustomobject]@{ account_id = $account; status = 'RECOVERY_REVIEW'; ready_projects = $ready.Count; isolated_projects = $failed.Count; error = $recoveryError })
    }
}

$updated = @()
foreach ($account in @($plan.accounts | ForEach-Object { [string]$_.account_id })) {
    $checkpointPath = Join-Path (Join-Path (Join-Path $run 'accounts') $account) 'account-result.json'
    if (Test-Path -LiteralPath $checkpointPath -PathType Leaf) { $updated += Get-Content -LiteralPath $checkpointPath -Raw -Encoding UTF8 | ConvertFrom-Json }
}
$summary | Add-Member -NotePropertyName accounts -NotePropertyValue @($updated) -Force
$summary | Add-Member -NotePropertyName project_count -NotePropertyValue (($updated.project_count | Measure-Object -Sum).Sum) -Force
$summary | Add-Member -NotePropertyName planned_project_count -NotePropertyValue (($plan.accounts | ForEach-Object { @($_.items).Count } | Measure-Object -Sum).Sum) -Force
$summary | Add-Member -NotePropertyName isolated_project_count -NotePropertyValue (($updated | ForEach-Object { if ($null -ne $_.failed_project_count) { [int]$_.failed_project_count } else { 0 } } | Measure-Object -Sum).Sum) -Force
$summary | Add-Member -NotePropertyName failed_accounts -NotePropertyValue (@($updated | Where-Object { [string]$_.status -notin @('INSTALLED', 'TECHNICAL_READY') }).Count) -Force
$summary | Add-Member -NotePropertyName accounts_needing_intervention -NotePropertyValue ([int]$summary.failed_accounts) -Force
$summary | Add-Member -NotePropertyName status -NotePropertyValue $(if ($summary.failed_accounts) { 'REVIEW' } else { if ($Apply) { 'INSTALLED' } else { 'TECHNICAL_READY' } }) -Force
$summary | Add-Member -NotePropertyName recovery -NotePropertyValue ([ordered]@{ recovered_at = (Get-Date).ToString('o'); rows = @($recoveryRows) }) -Force
Write-Json $summary $summaryPath
Write-Json ([ordered]@{ batch_id = [string]$plan.batch_id; recovered_at = (Get-Date).ToString('o'); accounts = @($recoveryRows) }) (Join-Path $run 'recovery-summary.json')
& $reporter -RunDir $run -BusinessRoot $BusinessRoot
