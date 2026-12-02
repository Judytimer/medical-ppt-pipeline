param(
    [Parameter(Mandatory = $true)] [string]$InputDir,
    [Parameter(Mandatory = $true)] [string]$BackgroundDir,
    [Parameter(Mandatory = $true)] [string]$OutputRoot,
    [ValidateSet(5)] [int]$PptsPerBackground = 5,
    [string]$BackgroundSourceManifest,
    [string]$BackgroundHistoryPath = 'F:\医疗\_pipeline-state\background-history.json',
    [string]$TaskId,
    [string]$BadgeText = '成品',
    [switch]$DisableBadge,
    [switch]$DisableProvenanceTag,
    [switch]$EnvironmentValidated,
    [switch]$CompactOutput,
    # Continue the account after an isolated PPT error.  The caller receives a
    # compact partial result and can finalize only the technically-ready
    # projects; the failed projects remain explicitly marked for intervention.
    [switch]$AllowPartial,
    [string]$AccountId,
    [string]$PhotoCraftCli,
    [string]$TitleOverridesPath,
    [string]$CopyrightExclusionCatalog,
    [ValidateRange(60, 3600)] [int]$PerPptTimeoutSeconds = 600
)

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Drawing
$scriptRoot = Split-Path -Parent $MyInvocation.MyCommand.Path
$singleRunner = Join-Path $scriptRoot 'run-photocraft-two-up.ps1'
$copyrightHelper = Join-Path $scriptRoot 'copyright-exclusions.ps1'
if (-not (Test-Path -LiteralPath $copyrightHelper -PathType Leaf)) { throw "COPYRIGHT_EXCLUSION_CONFIG_MISSING: $copyrightHelper" }
. $copyrightHelper
if (-not $CopyrightExclusionCatalog) { $CopyrightExclusionCatalog = Get-DefaultCopyrightExclusionCatalogPath }
$copyrightCatalog = Import-CopyrightExclusionCatalog -Path $CopyrightExclusionCatalog

foreach ($path in @($InputDir, $BackgroundDir)) {
    if (-not (Test-Path -LiteralPath $path -PathType Container)) {
        throw "LOCAL_FALLBACK: required directory does not exist: $path"
    }
}

if (-not $TaskId) {
    $TaskId = Split-Path -Leaf ([IO.Path]::GetFullPath($OutputRoot).TrimEnd('\'))
}
if (-not $BackgroundSourceManifest) {
    $BackgroundSourceManifest = Join-Path $BackgroundDir 'background-sources.json'
}
if (-not (Test-Path -LiteralPath $BackgroundSourceManifest -PathType Leaf)) {
    throw "BACKGROUND_SOURCE_REQUIRED: background source manifest does not exist: $BackgroundSourceManifest"
}

$ppts = @(Get-ChildItem -LiteralPath $InputDir -File |
    Where-Object Extension -in @('.pptx', '.ppt') |
    Sort-Object Name)
foreach ($ppt in $ppts) { Assert-NotCopyrightExcluded -Value $ppt.Name -Catalog $copyrightCatalog -Context 'PhotoCraft input filename' | Out-Null }
$titleOverrides = @{}
if (-not [string]::IsNullOrWhiteSpace($TitleOverridesPath)) {
    $titleOverrideResolved = (Resolve-Path -LiteralPath $TitleOverridesPath).Path
    $titleOverridePayload = Get-Content -LiteralPath $titleOverrideResolved -Raw -Encoding UTF8 | ConvertFrom-Json
    foreach ($row in @($titleOverridePayload.items)) {
        $sha = ([string]$row.source_sha256).Trim().ToUpperInvariant()
        $value = ([string]$row.title).Trim()
        if (-not $sha -or -not $value) { throw 'TITLE_OVERRIDE_BLOCKED: every item requires source_sha256 and title.' }
        Assert-NotCopyrightExcluded -Value $value -Catalog $copyrightCatalog -Context 'PhotoCraft title override' | Out-Null
        if ($titleOverrides.ContainsKey($sha)) { throw "TITLE_OVERRIDE_BLOCKED: duplicate source_sha256 $sha" }
        $titleOverrides[$sha] = $value
    }
}
$backgroundFiles = @(Get-ChildItem -LiteralPath $BackgroundDir -File |
    Where-Object Extension -match '^\.(png|jpg|jpeg)$' |
    Sort-Object Name)

if ($ppts.Count -eq 0) { throw 'LOCAL_FALLBACK: no PowerPoint files were found.' }
$requiredBackgrounds = [int][math]::Ceiling($ppts.Count / $PptsPerBackground)

$manifestObject = Get-Content -LiteralPath $BackgroundSourceManifest -Raw -Encoding UTF8 | ConvertFrom-Json
$manifestRows = if ($null -ne $manifestObject.backgrounds) { @($manifestObject.backgrounds) } else { @($manifestObject) }
if ($manifestRows.Count -eq 0) {
    throw "BACKGROUND_SOURCE_REQUIRED: no background entries were found in $BackgroundSourceManifest"
}

$manifestByName = @{}
foreach ($row in $manifestRows) {
    $name = if ($row.filename) { [string]$row.filename } elseif ($row.output) { [string]$row.output } else { '' }
    if ($name) { $manifestByName[[IO.Path]::GetFileName($name).ToLowerInvariant()] = $row }
}

$candidates = [System.Collections.Generic.List[object]]::new()
foreach ($file in $backgroundFiles) {
    $key = $file.Name.ToLowerInvariant()
    if (-not $manifestByName.ContainsKey($key)) {
        throw "BACKGROUND_SOURCE_REQUIRED: no source record for $($file.Name) in $BackgroundSourceManifest"
    }
    $source = $manifestByName[$key]
    $userProvided = [bool]$source.user_provided
    $sourcePage = [string]$source.source_page
    $sourceAddress = if ($sourcePage) { $sourcePage } elseif ($userProvided -and $source.source_address) { [string]$source.source_address } else { '' }
    if (-not $sourceAddress) {
        throw "BACKGROUND_SOURCE_REQUIRED: $($file.Name) has no source_page; user-provided files must set user_provided=true and source_address."
    }
    if (-not $userProvided -and $sourceAddress -notmatch '^https?://') {
        throw "BACKGROUND_SOURCE_REQUIRED: online background $($file.Name) must have an http(s) source_page."
    }
    $actualHash = (Get-FileHash -Algorithm SHA256 -LiteralPath $file.FullName).Hash
    if ($source.prepared_sha256 -and ([string]$source.prepared_sha256).ToUpperInvariant() -ne $actualHash) {
        throw "BACKGROUND_SOURCE_REQUIRED: prepared SHA256 does not match the source manifest for $($file.Name)."
    }
    $candidates.Add([pscustomobject]@{
        file = $file
        path = $file.FullName
        sha256 = $actualHash
        source_page = $sourcePage
        source_address = $sourceAddress
        original_file_url = [string]$source.original_file_url
        author = [string]$source.author
        license = [string]$source.license
        user_provided = $userProvided
    })
}

$candidateDuplicates = @($candidates | Group-Object sha256 | Where-Object Count -gt 1)
if ($candidateDuplicates.Count -gt 0) {
    throw 'BACKGROUND_FETCH_REQUIRED: two candidate backgrounds resolve to the same SHA256. Renamed or copied files do not count as rotation.'
}

$history = $null
$previousLast = $null
if (Test-Path -LiteralPath $BackgroundHistoryPath -PathType Leaf) {
    $history = Get-Content -LiteralPath $BackgroundHistoryPath -Raw -Encoding UTF8 | ConvertFrom-Json
    if ($history.last_task -and $history.last_task.last_background) {
        $previousLast = $history.last_task.last_background
    }
}

$orderedCandidates = @($candidates)
if ($previousLast -and $previousLast.sha256) {
    $differentFirst = @($orderedCandidates | Where-Object { $_.sha256 -ne [string]$previousLast.sha256 })
    if ($differentFirst.Count -eq 0) {
        $previousSource = if ($previousLast.source_address) { $previousLast.source_address } else { $previousLast.source_page }
        throw "BACKGROUND_FETCH_REQUIRED: every task must start with a different background. The only candidate matches the previous task's final background ($previousSource)."
    }
    $first = $differentFirst[0]
    $orderedCandidates = @($first) + @($orderedCandidates | Where-Object { $_.sha256 -ne $first.sha256 })
}

if ($orderedCandidates.Count -lt $requiredBackgrounds) {
    throw "BACKGROUND_FETCH_REQUIRED: $($ppts.Count) PPTs require $requiredBackgrounds traceable backgrounds at five PPTs per background, but only $($orderedCandidates.Count) were found."
}

$selectedBackgrounds = @($orderedCandidates | Select-Object -First $requiredBackgrounds)
$selectedDuplicates = @($selectedBackgrounds | Group-Object sha256 | Where-Object Count -gt 1)
if ($selectedDuplicates.Count -gt 0) {
    throw 'BACKGROUND_FETCH_REQUIRED: selected background groups are not unique by SHA256.'
}

$boundaryRotationVerified = if ($previousLast -and $previousLast.sha256) {
    $selectedBackgrounds[0].sha256 -ne [string]$previousLast.sha256
} else { $true }
if (-not $boundaryRotationVerified) {
    throw 'BACKGROUND_FETCH_REQUIRED: the first background repeats the previous task final background.'
}

New-Item -ItemType Directory -Path $OutputRoot -Force | Out-Null
$assignments = [System.Collections.Generic.List[object]]::new()
$failures = 0
$startedAt = (Get-Date).ToUniversalTime().ToString('o')

function Test-VerifiedProjectOutput {
    param([string]$ProjectDir, [string]$PptPath, [string]$ExpectedBackgroundHash, [string]$ExpectedTitleBase)
    $recordPath = Join-Path $ProjectDir 'local-run.json'
    if (-not (Test-Path -LiteralPath $recordPath -PathType Leaf)) { return $false }
    try {
        $record = Get-Content -LiteralPath $recordPath -Raw -Encoding UTF8 | ConvertFrom-Json
        if ([string]$record.status -ne 'TECHNICAL_READY') { return $false }
        if ([string]$record.input_sha256 -ne (Get-FileHash -LiteralPath $PptPath -Algorithm SHA256).Hash) { return $false }
        if ([string]$record.background_sha256 -ne $ExpectedBackgroundHash) { return $false }
        if (-not [string]::IsNullOrWhiteSpace($ExpectedTitleBase) -and [string]$record.title_base -cne $ExpectedTitleBase) { return $false }
        $records = @($record.outputs)
        if ($records.Count -eq 0) { return $false }
        foreach ($item in $records) {
            $path = Join-Path (Join-Path $ProjectDir 'outputs') ([string]$item.file)
            if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { return $false }
            if ((Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash -ne [string]$item.sha256) { return $false }
            $image = [Drawing.Image]::FromFile($path)
            try { if ($image.Width -ne 1200 -or $image.Height -ne 1600) { return $false } }
            finally { $image.Dispose() }
        }
        return $true
    } catch { return $false }
}

for ($index = 0; $index -lt $ppts.Count; $index++) {
    $pptNumber = $index + 1
    $backgroundIndex = [int][math]::Floor($index / $PptsPerBackground)
    $ppt = $ppts[$index]
    $background = $selectedBackgrounds[$backgroundIndex]
    $pptHash = (Get-FileHash -LiteralPath $ppt.FullName -Algorithm SHA256).Hash
    $titleOverride = if ($titleOverrides.ContainsKey($pptHash)) { [string]$titleOverrides[$pptHash] } else { $null }
    # Windows removes trailing spaces from directory names. Normalize only the
    # output label so a valid source such as "title .pptx" remains addressable.
    $outputBaseName = $ppt.BaseName.TrimEnd()
    if ([string]::IsNullOrWhiteSpace($outputBaseName)) {
        $outputBaseName = 'untitled'
    }
    $pptOutput = Join-Path $OutputRoot ('{0:D3}-{1}' -f $pptNumber, $outputBaseName)
    $status = 'PENDING'
    $errorMessage = $null

    if (Test-VerifiedProjectOutput -ProjectDir $pptOutput -PptPath $ppt.FullName -ExpectedBackgroundHash $background.sha256 -ExpectedTitleBase $titleOverride) {
        $assignments.Add([pscustomobject]@{ order=$pptNumber; ppt=$ppt.FullName; background_group=$backgroundIndex+1; background=$background.path; background_sha256=$background.sha256; background_source_page=$background.source_page; background_source_address=$background.source_address; background_original_file_url=$background.original_file_url; background_author=$background.author; background_license=$background.license; output=$pptOutput; status='TECHNICAL_READY'; error=$null; resumed=$true })
        continue
    }
    if (Test-Path -LiteralPath $pptOutput -PathType Container) {
        $quarantine = "$pptOutput.incomplete-$(Get-Date -Format 'yyyyMMddHHmmss')"
        Move-Item -LiteralPath $pptOutput -Destination $quarantine
    }

    try {
        $arguments = @{
            InputPpt = $ppt.FullName
            Background = $background.path
            OutputDir = $pptOutput
            BadgeText = $BadgeText
            CopyrightExclusionCatalog = $CopyrightExclusionCatalog
        }
        if ($DisableBadge) { $arguments.DisableBadge = $true }
        if ($DisableProvenanceTag) { $arguments.DisableProvenanceTag = $true }
        if ($EnvironmentValidated) { $arguments.EnvironmentValidated = $true }
        if ($CompactOutput) { $arguments.CompactOutput = $true }
        if (-not [string]::IsNullOrWhiteSpace($AccountId)) { $arguments.AccountId = $AccountId }
        if ($PhotoCraftCli) { $arguments.PhotoCraftCli = $PhotoCraftCli }
        if (-not [string]::IsNullOrWhiteSpace($titleOverride)) { $arguments.TitleOverride = $titleOverride }
        # Isolate each PPT so a rejected or hung Office COM call cannot block
        # the whole account indefinitely. Normal results remain compact; only
        # the timed-out file is marked for fallback.
        $jobStartedAt = Get-Date
        $job = Start-Job -ScriptBlock {
            param($Runner, $RunnerArguments)
            & $Runner @RunnerArguments | Select-Object -Last 1
        } -ArgumentList $singleRunner, $arguments
        try {
            $completedJob = Wait-Job -Job $job -Timeout $PerPptTimeoutSeconds
            if ($null -eq $completedJob) {
                Stop-Job -Job $job -ErrorAction SilentlyContinue
                $automationIds = @(
                    Get-CimInstance Win32_Process -ErrorAction SilentlyContinue |
                        Where-Object {
                            $_.Name -in @('wps.exe', 'wpp.exe') -and
                            $_.CommandLine -match 'Automation|prome-pipe-token' -and
                            $_.CreationDate -ge $jobStartedAt.AddSeconds(-2)
                        } |
                        ForEach-Object ProcessId
                )
                if ($automationIds.Count) {
                    Get-Process -Id $automationIds -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
                }
                throw "LOCAL_FALLBACK: per-PPT timeout after $PerPptTimeoutSeconds seconds: $($ppt.FullName)"
            }
            $result = Receive-Job -Job $job -ErrorAction Stop | Select-Object -Last 1
            $status = $result.status
        }
        finally {
            Remove-Job -Job $job -Force -ErrorAction SilentlyContinue
        }
    }
    catch {
        $failures++
        $status = 'LOCAL_FALLBACK'
        $errorMessage = $_.Exception.Message
    }

    $assignments.Add([pscustomobject]@{
        order = $pptNumber
        ppt = $ppt.FullName
        background_group = $backgroundIndex + 1
        background = $background.path
        background_sha256 = $background.sha256
        background_source_page = $background.source_page
        background_source_address = $background.source_address
        background_original_file_url = $background.original_file_url
        background_author = $background.author
        background_license = $background.license
        output = $pptOutput
        status = $status
        error = $errorMessage
    })
}

$completedAt = (Get-Date).ToUniversalTime().ToString('o')
$backgroundGroups = @($selectedBackgrounds | ForEach-Object {
    [ordered]@{
        path = $_.path
        sha256 = $_.sha256
        source_page = $_.source_page
        source_address = $_.source_address
        original_file_url = $_.original_file_url
        author = $_.author
        license = $_.license
        user_provided = $_.user_provided
    }
})
$assignmentRecord = [ordered]@{
    task_id = $TaskId
    started_at_utc = $startedAt
    completed_at_utc = $completedAt
    ppts_per_background = $PptsPerBackground
    ppt_count = $ppts.Count
    required_backgrounds = $requiredBackgrounds
    previous_task_last_background = $previousLast
    boundary_rotation_verified = $boundaryRotationVerified
    account_slide_variant = if ([string]::IsNullOrWhiteSpace($AccountId)) {
        [ordered]@{ enabled = $false; reason = 'single_account_or_not_requested' }
    } else {
        [ordered]@{ enabled = $true; account_id = $AccountId; scheme = 'medical-ppt-account-slide-fingerprint-v1' }
    }
    background_source_manifest = (Get-Item -LiteralPath $BackgroundSourceManifest).FullName
    background_groups = $backgroundGroups
    assignments = $assignments
    local_failures = $failures
}
$assignmentPath = Join-Path $OutputRoot 'background-assignments.json'
$assignmentRecord | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $assignmentPath -Encoding UTF8

$lastBackground = $selectedBackgrounds[-1]
$taskHistoryRecord = [ordered]@{
    task_id = $TaskId
    output_root = [IO.Path]::GetFullPath($OutputRoot)
    started_at_utc = $startedAt
    completed_at_utc = $completedAt
    first_background = $backgroundGroups[0]
    last_background = $backgroundGroups[-1]
    ppt_count = $ppts.Count
    local_failures = $failures
}
$oldTasks = if ($history -and $history.tasks) { @($history.tasks) } else { @() }
$combinedTasks = @($oldTasks) + @([pscustomobject]$taskHistoryRecord)
$newTasks = @($combinedTasks | Select-Object -Last 100)
$historyRecord = [ordered]@{
    version = 1
    updated_at_utc = $completedAt
    last_task = $taskHistoryRecord
    tasks = $newTasks
}
$historyParent = Split-Path -Parent ([IO.Path]::GetFullPath($BackgroundHistoryPath))
if ($historyParent) { New-Item -ItemType Directory -Path $historyParent -Force | Out-Null }
$historyTemporary = "$BackgroundHistoryPath.tmp"
$historyRecord | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $historyTemporary -Encoding UTF8
Move-Item -LiteralPath $historyTemporary -Destination $BackgroundHistoryPath -Force

if ($failures -gt 0 -and -not $AllowPartial) {
    throw "LOCAL_FALLBACK: $failures PPT(s) require Computer Use fallback. See $assignmentPath"
}

if ($CompactOutput) {
    [pscustomobject]@{
        status = if ($failures -gt 0) { 'PARTIAL_LOCAL_FALLBACK' } else { 'TECHNICAL_READY' }
        task_id = $TaskId
        account_id = if ([string]::IsNullOrWhiteSpace($AccountId)) { $null } else { $AccountId }
        ppt_count = $ppts.Count
        local_failures = $failures
        output_root = [IO.Path]::GetFullPath($OutputRoot)
        record = $assignmentPath
    }
} else {
    $assignmentRecord
}
