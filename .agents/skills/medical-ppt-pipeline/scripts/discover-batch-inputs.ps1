param(
    [Parameter(Mandatory = $true)][ValidateRange(1, 1000)][int]$RequiredCount,
    [Parameter(Mandatory = $true)][string[]]$Accounts,
    [Parameter(Mandatory = $true)][string]$OutputManifest,
    [hashtable]$AccountQuotas,
    [string]$LibraryRoot = 'F:\医疗\10.14\1014更新\QQ新下载解压-20261022',
    [string]$RegistryDb = 'F:\医疗\_pipeline-state\account-material-registry.sqlite3',
    [string[]]$ExcludedSha256 = @(),
    [string]$CopyrightExclusionCatalog,
    [switch]$CompactOutput
)

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.IO.Compression.FileSystem
$registry = Join-Path $PSScriptRoot 'account-material-registry.py'
$copyrightHelper = Join-Path $PSScriptRoot 'copyright-exclusions.ps1'
if (-not (Test-Path -LiteralPath $copyrightHelper -PathType Leaf)) { throw "COPYRIGHT_EXCLUSION_CONFIG_MISSING: $copyrightHelper" }
. $copyrightHelper
if (-not $CopyrightExclusionCatalog) { $CopyrightExclusionCatalog = Get-DefaultCopyrightExclusionCatalogPath }
$copyrightCatalog = Import-CopyrightExclusionCatalog -Path $CopyrightExclusionCatalog
$excludedSegments = @('【已归档-勿重复加工】', '【重复文件备份-20261024】')
$configuredAccounts = @('ppt赶稿库', '星盏PPT', '莹点PPT', '小贴纸PPT', 'PPT救急包')
$businessRoot = 'F:\医疗\医疗拼图'
$explicitExclusions = @{}
foreach ($value in $ExcludedSha256) {
    $hash = ([string]$value).Trim().ToUpperInvariant()
    if ($hash -notmatch '^[0-9A-F]{64}$') { throw "INPUT_BLOCKED: invalid ExcludedSha256 value: $value" }
    $explicitExclusions[$hash] = $true
}

if ($Accounts.Count -eq 0 -or @($Accounts | Sort-Object -Unique).Count -ne $Accounts.Count) { throw 'INPUT_BLOCKED: Accounts must be a non-empty unique list.' }
$unknown = @($Accounts | Where-Object { $_ -notin $configuredAccounts })
if ($unknown.Count) { throw "INPUT_BLOCKED: unknown account(s): $($unknown -join ', ')" }
$quotaByAccount = [ordered]@{}
if ($null -ne $AccountQuotas -and $AccountQuotas.Count -gt 0) {
    $unknownQuotaAccounts = @($AccountQuotas.Keys | Where-Object { [string]$_ -notin $Accounts })
    $missingQuotaAccounts = @($Accounts | Where-Object { -not $AccountQuotas.ContainsKey($_) })
    if ($unknownQuotaAccounts.Count -or $missingQuotaAccounts.Count) {
        throw "INPUT_BLOCKED: AccountQuotas keys must exactly match Accounts. unknown=$($unknownQuotaAccounts -join ',') missing=$($missingQuotaAccounts -join ',')"
    }
    $quotaTotal = 0
    foreach ($account in $Accounts) {
        $quota = [int]$AccountQuotas[$account]
        if ($quota -lt 1) { throw "INPUT_BLOCKED: AccountQuotas[$account] must be at least 1." }
        $quotaByAccount[$account] = $quota
        $quotaTotal += $quota
    }
    if ($quotaTotal -ne $RequiredCount) { throw "INPUT_BLOCKED: AccountQuotas total $quotaTotal does not equal RequiredCount $RequiredCount." }
} else {
    if ($RequiredCount % $Accounts.Count -ne 0) { throw "INPUT_BLOCKED: RequiredCount $RequiredCount must divide evenly across $($Accounts.Count) account(s), or AccountQuotas must be provided." }
    $perAccountDefault = [int]($RequiredCount / $Accounts.Count)
    foreach ($account in $Accounts) { $quotaByAccount[$account] = $perAccountDefault }
}
if (-not (Test-Path -LiteralPath $LibraryRoot -PathType Container)) { throw "INPUT_BLOCKED: active source library not found: $LibraryRoot" }
if (-not (Test-Path -LiteralPath $registry -PathType Leaf) -or -not (Test-Path -LiteralPath $RegistryDb -PathType Leaf)) { throw 'INPUT_BLOCKED: registry resources are unavailable.' }

$library = (Resolve-Path -LiteralPath $LibraryRoot).Path.TrimEnd('\')
$usedHashesByAccount = @{}
$usedProjectNamesByAccount = @{}
foreach ($account in $Accounts) {
    $usedHashesByAccount[$account] = @{}
    $usedProjectNamesByAccount[$account] = @{}
    # Use a file handoff instead of parsing native stdout.  This avoids any
    # host encoding/banner noise corrupting a large registry JSON payload.
    $contextFile = [IO.Path]::GetTempFileName()
    try {
        & py $registry --db $RegistryDb context --account-id $account --output $contextFile | Out-Null
        if ($LASTEXITCODE -ne 0) { throw "REGISTRY_BLOCKED: cannot read account context for $account" }
        $context = Get-Content -LiteralPath $contextFile -Raw -Encoding UTF8 | ConvertFrom-Json
    } finally { Remove-Item -LiteralPath $contextFile -Force -ErrorAction SilentlyContinue }
    foreach ($assignment in @($context.assignments)) {
        # The registry's unique key is account + source hash.  A source used
        # by another account is not historical duplication for this account.
        # Every status, including RELEASED, remains historical evidence for
        # this account: archived materials must not be silently selected again.
        $usedHashesByAccount[$account][[string]$assignment.source_sha256] = $true
        $registeredName = [IO.Path]::GetFileNameWithoutExtension([string]$assignment.source_name)
        if ($registeredName) { $usedProjectNamesByAccount[$account][$registeredName] = $true }
        if ([string]$assignment.normalized_title) { $usedProjectNamesByAccount[$account][[string]$assignment.normalized_title] = $true }
    }
    # Registry claims are authoritative for hashes.  Scan only the two
    # account-local business queues for legacy material that predates a claim
    # or was manually archived, so the production folder name cannot collide.
    foreach ($queue in @('待发布', '归档')) {
        $accountRoot = Join-Path (Join-Path $businessRoot $queue) $account
        if (-not (Test-Path -LiteralPath $accountRoot -PathType Container)) { continue }
        foreach ($directory in @(Get-ChildItem -LiteralPath $accountRoot -Directory -Recurse -ErrorAction Stop)) {
            $usedProjectNamesByAccount[$account][$directory.Name] = $true
        }
    }
}

# The production preflight enforces same-day uniqueness across all configured
# accounts. Apply the same filter during discovery so timeout replacement does
# not repeatedly pick a candidate that preflight will deterministically reject.
$todayLocal = (Get-Date).Date
$claimedTodayHashes = @{}
foreach ($configuredAccount in $configuredAccounts) {
    $contextFile = [IO.Path]::GetTempFileName()
    try {
        & py $registry --db $RegistryDb context --account-id $configuredAccount --output $contextFile | Out-Null
        if ($LASTEXITCODE -ne 0) { throw "REGISTRY_BLOCKED: cannot read daily context for $configuredAccount" }
        $dailyContext = Get-Content -LiteralPath $contextFile -Raw -Encoding UTF8 | ConvertFrom-Json
    } finally { Remove-Item -LiteralPath $contextFile -Force -ErrorAction SilentlyContinue }
    foreach ($assignment in @($dailyContext.assignments)) {
        if (-not $assignment.claimed_at) { continue }
        $claimedAt = [datetimeoffset]::MinValue
        if (-not [datetimeoffset]::TryParse([string]$assignment.claimed_at, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::RoundtripKind, [ref]$claimedAt)) { continue }
        if ($claimedAt.ToLocalTime().Date -eq $todayLocal) {
            $claimedTodayHashes[([string]$assignment.source_sha256).ToUpperInvariant()] = $true
        }
    }
}

$all = @(Get-ChildItem -LiteralPath $library -Recurse -File -ErrorAction Stop |
    Where-Object { $_.Extension.ToLowerInvariant() -in @('.pptx', '.ppt') } |
    Where-Object {
        $relative = $_.FullName.Substring($library.Length).TrimStart('\')
        -not @($relative.Split('\') | Where-Object { $_ -in $excludedSegments }).Count
    } |
    Sort-Object FullName)
if ($all.Count -eq 0) { throw "INPUT_BLOCKED: no PPT/PPTX files found in active library: $library" }

$candidates = [Collections.Generic.List[object]]::new()
$seenHashes = @{}
$skippedAliases = 0
$skippedInvalidContainers = 0
$copyrightExclusions = [Collections.Generic.List[object]]::new()
foreach ($file in $all) {
    $copyrightMatch = Find-CopyrightExclusionMatch -Value $file.Name -Catalog $copyrightCatalog
    if ($null -ne $copyrightMatch) {
        $copyrightExclusions.Add([pscustomobject]@{
            name = $file.Name
            path = $file.FullName
            match_type = $copyrightMatch.match_type
            matched_titles = @($copyrightMatch.matched_titles)
        })
        continue
    }
    $hash = (Get-FileHash -LiteralPath $file.FullName -Algorithm SHA256).Hash.ToUpperInvariant()
    if ($seenHashes.ContainsKey($hash)) { $skippedAliases++; continue }
    $seenHashes[$hash] = $true
    if ($explicitExclusions.ContainsKey($hash)) { continue }
    # A .pptx is a ZIP container.  Validate its central directory before it
    # enters a batch so one damaged download cannot abort outline extraction.
    if ($file.Extension.ToLowerInvariant() -eq '.pptx') {
        try {
            $archive = [IO.Compression.ZipFile]::OpenRead($file.FullName)
            try {
                if (-not @($archive.Entries | Where-Object { $_.FullName -eq '[Content_Types].xml' }).Count) { throw 'missing content types' }
            } finally { $archive.Dispose() }
        } catch { $skippedInvalidContainers++; continue }
    }
    $candidates.Add([pscustomobject]@{ file = $file; sha256 = $hash })
}

$rows = [Collections.Generic.List[object]]::new()
$batchHashes = @{}
$skippedRegisteredByAccount = [ordered]@{}
foreach ($account in $Accounts) {
    $accountQuota = [int]$quotaByAccount[$account]
    $accountSelected = 0
    $skippedRegisteredByAccount[$account] = 0
    foreach ($choice in $candidates) {
        if ($accountSelected -ge $accountQuota) { break }
        if ($usedHashesByAccount[$account].ContainsKey($choice.sha256)) {
            $skippedRegisteredByAccount[$account]++
            continue
        }
        if ($claimedTodayHashes.ContainsKey($choice.sha256)) {
            $skippedRegisteredByAccount[$account]++
            continue
        }
        $projectName = [IO.Path]::GetFileNameWithoutExtension($choice.file.Name)
        if ($usedProjectNamesByAccount[$account].ContainsKey($projectName)) {
            $skippedRegisteredByAccount[$account]++
            continue
        }
        # Every account has its own historical namespace, but the user wants
        # the 100 new sources in this run to remain mutually distinct.
        if ($batchHashes.ContainsKey($choice.sha256)) { continue }
        $batchHashes[$choice.sha256] = $true
        $accountSelected++
        $rows.Add([ordered]@{
        order = $rows.Count + 1; account_id = $account; account_order = $accountSelected
        name = $choice.file.Name; path = $choice.file.FullName; bytes = $choice.file.Length; sha256 = $choice.sha256; identical_aliases = @()
    })
    }
    if ($accountSelected -ne $accountQuota) {
        throw "INPUT_BLOCKED: account '$account' has only $accountSelected eligible source PPT file(s) after copyright and archive/pending registry exclusion; $accountQuota are required. batch_selected=$($rows.Count) candidates=$($candidates.Count) copyright_excluded=$($copyrightExclusions.Count) account_registered=$($skippedRegisteredByAccount[$account]) aliases=$skippedAliases."
    }
}
$output = [IO.Path]::GetFullPath($OutputManifest)
if ($output.StartsWith($library + '\', [StringComparison]::OrdinalIgnoreCase)) { throw 'INPUT_BLOCKED: OutputManifest must be outside the source library.' }
$parent = Split-Path -Parent $output
if ($parent) { New-Item -ItemType Directory -Force -Path $parent | Out-Null }
$manifest = [ordered]@{
    schema_version = 2; status = 'INPUT_READY'; created_at_utc = (Get-Date).ToUniversalTime().ToString('o')
    input_root = $library; controlled_library_discovery = $true; selection_policy = 'copyright-title-gate-and-account-local-history-sha256-and-project-name-with-batch-unique-v2'
    excluded_directories = $excludedSegments; requested_accounts = @($Accounts); required_count = $RequiredCount; per_account = $quotaByAccount
    copyright_exclusion_catalog = [ordered]@{ catalog_id=[string]$copyrightCatalog.catalog_id; source_url=[string]$copyrightCatalog.source_url; path=[string]$copyrightCatalog.resolved_path; title_count=[int]$copyrightCatalog.title_count }
    skipped_copyright_count = $copyrightExclusions.Count; copyright_exclusions = @($copyrightExclusions)
    candidate_count = $candidates.Count; skipped_registered_by_account = $skippedRegisteredByAccount; skipped_alias_count = $skippedAliases; skipped_invalid_container_count = $skippedInvalidContainers; file_count = $rows.Count
    mutation_allowed = $false; create_ppt_allowed = $false; files = @($rows)
}
$manifest | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $output -Encoding utf8NoBOM
$summary = [pscustomobject]@{ status = 'INPUT_READY'; files = $rows.Count; accounts = $Accounts.Count; per_account = $quotaByAccount; copyright_excluded = $copyrightExclusions.Count; selected_root = $library; manifest = $output; model_calls = 0 }
if ($CompactOutput) { $summary } else { $manifest }
