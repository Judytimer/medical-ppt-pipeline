param(
    [Parameter(Mandatory = $true)][string]$OutputDir,
    [string[]]$RunRoots = @('F:\医疗\医护资料\runs', 'F:\医疗\_runs'),
    [string]$BusinessRoot = 'F:\医疗\医疗拼图',
    [ValidateRange(1,3650)][int]$MinRunAgeDays = 7,
    [ValidateRange(1,3650)][int]$RetryRetentionDays = 3
)

$ErrorActionPreference = 'Stop'

function Read-JsonSafe {
    param([string]$Path)
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return $null }
    try { return (Get-Content -LiteralPath $Path -Raw -Encoding UTF8 | ConvertFrom-Json) } catch { return $null }
}

function Get-Category {
    param([string]$RelativePath)
    if ($RelativePath -match '(^|\\)retry-discarded\\') { return 'retry_discarded' }
    if ($RelativePath -match '(^|\\)input-snapshot\\.*\.pptx$') { return 'input_snapshot_pptx' }
    if ($RelativePath -match '^accounts\\[^\\]+\\collages\\') { return 'run_collage_copy' }
    if ($RelativePath -match '(^|\\)(covers|covers-portrait|covers-rebuild)\\') { return 'run_cover_copy' }
    if ($RelativePath -match '(^|\\)(backgrounds-raw|backgrounds-selected-raw|backgrounds-extra-raw[^\\]*)\\') { return 'raw_background' }
    if ($RelativePath -match '(^|\\)packages-final\\.*\.(zip|7z)$') { return 'transport_package' }
    if ($RelativePath -match '\.(json|jsonl|csv|md|txt|log|html|ps1|py|sqlite3)$') { return 'record' }
    return 'other'
}

function Get-GroupDecision {
    param([string]$Category, [bool]$AgeReady, [bool]$Installed, [bool]$RetryAgeReady)
    if (-not $AgeReady) { return 'HOLD_RETENTION_WINDOW' }
    if (-not $Installed) { return 'HOLD_UNVERIFIED_RUN' }
    switch ($Category) {
        'input_snapshot_pptx' { return 'SCRIPT_VERIFY_SOURCE_HASH' }
        'run_collage_copy' { return 'SCRIPT_VERIFY_BUSINESS_HASH' }
        'run_cover_copy' { return 'SCRIPT_VERIFY_BUSINESS_HASH' }
        'retry_discarded' { return $(if ($RetryAgeReady) { 'AI_REVIEW_REPLACEMENT_COMPLETE' } else { 'HOLD_RETRY_WINDOW' }) }
        'raw_background' { return 'SCRIPT_VERIFY_SOURCE_RECORD' }
        'transport_package' { return 'AI_REVIEW_DELIVERY_CONFIRMATION' }
        default { return 'KEEP' }
    }
}

$outputFull = [IO.Path]::GetFullPath($OutputDir)
New-Item -ItemType Directory -Path $outputFull -Force | Out-Null
$now = Get-Date
$runRows = [Collections.Generic.List[object]]::new()
$reviewRows = [Collections.Generic.List[object]]::new()

foreach ($runRoot in @($RunRoots | Sort-Object -Unique)) {
    if (-not (Test-Path -LiteralPath $runRoot -PathType Container)) { continue }
    $rootFull = (Resolve-Path -LiteralPath $runRoot).Path.TrimEnd('\')
    foreach ($runDir in @(Get-ChildItem -LiteralPath $rootFull -Directory -Force | Sort-Object FullName)) {
        if ($runDir.FullName.StartsWith($outputFull, [StringComparison]::OrdinalIgnoreCase)) { continue }
        $files = @(Get-ChildItem -LiteralPath $runDir.FullName -File -Recurse -Force -ErrorAction SilentlyContinue)
        if ($files.Count -eq 0) { continue }

        $summary = Read-JsonSafe (Join-Path $runDir.FullName 'six-account-run.json')
        $runner = Read-JsonSafe (Join-Path $runDir.FullName 'status.json')
        $summaryStatus = $(if ($summary) { [string]$summary.status } else { '' })
        $failedAccounts = $(if ($summary -and $null -ne $summary.failed_accounts) { [int]$summary.failed_accounts } else { -1 })
        $installed = $summaryStatus -eq 'INSTALLED' -and $failedAccounts -eq 0
        $ageDays = [math]::Floor(($now - $runDir.LastWriteTime).TotalDays)
        $ageReady = $ageDays -ge $MinRunAgeDays
        $retryAgeReady = $ageDays -ge $RetryRetentionDays

        $groups = [Collections.Generic.List[object]]::new()
        foreach ($group in @($files | Group-Object { Get-Category ($_.FullName.Substring($runDir.FullName.Length).TrimStart('\')) })) {
            $bytes = [int64](($group.Group | Measure-Object Length -Sum).Sum)
            $decision = Get-GroupDecision $group.Name $ageReady $installed $retryAgeReady
            $row = [pscustomobject]@{
                category = $group.Name
                decision = $decision
                file_count = $group.Count
                bytes = $bytes
                gb = [math]::Round($bytes / 1GB, 4)
            }
            $groups.Add($row)
            if ($decision -like 'AI_REVIEW_*') {
                $reviewRows.Add([pscustomobject]@{
                    run_id=$runDir.Name; run_dir=$runDir.FullName; category=$group.Name; decision=$decision
                    file_count=$group.Count; bytes=$bytes; summary_status=$summaryStatus; runner_state=$(if($runner){[string]$runner.task_state}else{''})
                })
            }
        }

        $candidateBytes = [int64](($groups | Where-Object { [string]$_.decision -in @('SCRIPT_VERIFY_SOURCE_HASH','SCRIPT_VERIFY_BUSINESS_HASH','SCRIPT_VERIFY_SOURCE_RECORD','AI_REVIEW_REPLACEMENT_COMPLETE','AI_REVIEW_DELIVERY_CONFIRMATION') } | Measure-Object bytes -Sum).Sum)
        $runnerState = $(if ($runner) { [string]$runner.task_state } else { '' })
        $runnerConflict = $installed -and -not [string]::IsNullOrWhiteSpace($runnerState) -and $runnerState -ne 'succeeded'
        if ($runnerConflict) {
            $reviewRows.Add([pscustomobject]@{
                run_id=$runDir.Name; run_dir=$runDir.FullName; category='run_state'; decision='AI_REVIEW_RUNNER_SUMMARY_CONFLICT'
                file_count=$files.Count; bytes=[int64](($files | Measure-Object Length -Sum).Sum); summary_status=$summaryStatus; runner_state=$runnerState
            })
        }
        $runRows.Add([pscustomobject]@{
            run_id=$runDir.Name; run_dir=$runDir.FullName; last_write_time=$runDir.LastWriteTime.ToString('o'); age_days=$ageDays
            summary_status=$summaryStatus; failed_accounts=$failedAccounts; runner_state=$runnerState; installed=$installed
            file_count=$files.Count; total_bytes=[int64](($files | Measure-Object Length -Sum).Sum)
            candidate_bytes=$candidateBytes; runner_summary_conflict=$runnerConflict; groups=@($groups | Sort-Object category)
        })
    }
}

$totalBytes = [int64](($runRows | Measure-Object total_bytes -Sum).Sum)
$candidateBytes = [int64](($runRows | Measure-Object candidate_bytes -Sum).Sum)
$plan = [ordered]@{
    schema='medical-ppt-storage-retention-plan-v1'; mode='READ_ONLY_PLAN'; generated_at=$now.ToUniversalTime().ToString('o')
    run_roots=@($RunRoots); business_root=[IO.Path]::GetFullPath($BusinessRoot); min_run_age_days=$MinRunAgeDays; retry_retention_days=$RetryRetentionDays
    run_count=$runRows.Count; total_bytes=$totalBytes; total_gb=[math]::Round($totalBytes/1GB,3)
    candidate_bytes=$candidateBytes; candidate_gb=[math]::Round($candidateBytes/1GB,3); ai_review_count=$reviewRows.Count
    safety='No source, business, run, or package file was modified or deleted.'; runs=@($runRows)
}
$planPath = Join-Path $outputFull 'storage-retention-plan.json'
$reviewPath = Join-Path $outputFull 'ai-review-items.json'
$plan | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $planPath -Encoding utf8NoBOM
([ordered]@{schema='medical-ppt-storage-retention-ai-review-v1'; generated_at=$plan.generated_at; item_count=$reviewRows.Count; items=@($reviewRows)}) | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $reviewPath -Encoding utf8NoBOM

$decisionTotals = @($runRows.groups | Group-Object decision | ForEach-Object {
    $bytes=[int64](($_.Group | Measure-Object bytes -Sum).Sum)
    [pscustomobject]@{decision=$_.Name; groups=$_.Count; gb=[math]::Round($bytes/1GB,3)}
} | Sort-Object decision)
$lines = [Collections.Generic.List[string]]::new()
$lines.Add('# 运行目录保留期预演')
$lines.Add('')
$lines.Add("- 模式：只读规划；没有移动、压缩或删除文件。")
$lines.Add("- 扫描运行目录：$($runRows.Count) 个，共 $([math]::Round($totalBytes/1GB,3))GB。")
$lines.Add("- 进入后续哈希复验/人工确认的候选：$([math]::Round($candidateBytes/1GB,3))GB。")
$lines.Add("- AI 定向审核项：$($reviewRows.Count) 个；AI 不参与文件枚举与哈希计算。")
$lines.Add('')
$lines.Add('| 决策 | 分组数 | 占用GB |')
$lines.Add('|---|---:|---:|')
foreach($item in $decisionTotals){$lines.Add("| $($item.decision) | $($item.groups) | $($item.gb) |")}
$lines.Add('')
$lines.Add('后续执行脚本必须重新核验源PPT或业务成品哈希，并要求显式批准；本预演文件本身不授权删除。')
$lines | Set-Content -LiteralPath (Join-Path $outputFull 'storage-retention-summary.md') -Encoding utf8NoBOM

[pscustomobject]@{status='PLAN_READY';run_count=$runRows.Count;total_gb=[math]::Round($totalBytes/1GB,3);candidate_gb=[math]::Round($candidateBytes/1GB,3);ai_review_items=$reviewRows.Count;plan=$planPath;review=$reviewPath}
