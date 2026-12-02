param(
    [Parameter(Mandatory = $true)]
    [string]$RunDir,

    [string]$BusinessRoot = 'F:\医疗\医疗拼图'
)

$ErrorActionPreference = 'Stop'

function Write-JsonAtomic {
    param([Parameter(Mandatory = $true)]$Value, [Parameter(Mandatory = $true)][string]$Path)
    $temporary = "$Path.tmp"
    $Value | ConvertTo-Json -Depth 16 | Set-Content -LiteralPath $temporary -Encoding utf8NoBOM
    Move-Item -LiteralPath $temporary -Destination $Path -Force
}

function Html([object]$Value) {
    return [System.Net.WebUtility]::HtmlEncode([string]$Value)
}

$run = (Resolve-Path -LiteralPath $RunDir).Path.TrimEnd('\')
$planPath = Join-Path $run 'batch-plan.json'
$batchPath = Join-Path $run 'six-account-run.json'
if (-not (Test-Path -LiteralPath $planPath -PathType Leaf)) { throw "REPORT_BLOCKED: batch-plan.json not found: $run" }
if (-not (Test-Path -LiteralPath $batchPath -PathType Leaf)) { throw "REPORT_BLOCKED: six-account-run.json not found: $run" }

$plan = Get-Content -LiteralPath $planPath -Raw -Encoding UTF8 | ConvertFrom-Json
$batch = Get-Content -LiteralPath $batchPath -Raw -Encoding UTF8 | ConvertFrom-Json
$resultByAccount = @{}
foreach ($result in @($batch.accounts)) { $resultByAccount[[string]$result.account_id] = $result }
$batchSubfolder = if ($plan.batch_subfolder) { [string]$plan.batch_subfolder } else { $null }
$rows = [Collections.Generic.List[object]]::new()
$exceptions = [Collections.Generic.List[object]]::new()

foreach ($planAccount in @($plan.accounts)) {
    $account = [string]$planAccount.account_id
    $expected = @($planAccount.items).Count
    $result = $resultByAccount[$account]
    $accountDir = Join-Path (Join-Path $run 'accounts') $account
    $assignmentPath = Join-Path (Join-Path $accountDir 'collages') 'background-assignments.json'
    $assignmentRows = @()
    if (Test-Path -LiteralPath $assignmentPath -PathType Leaf) {
        try { $assignmentRows = @(Get-Content -LiteralPath $assignmentPath -Raw -Encoding UTF8 | ConvertFrom-Json | Select-Object -ExpandProperty assignments) } catch { }
    }
    $isolated = @($assignmentRows | Where-Object { [string]$_.status -ne 'TECHNICAL_READY' })
    # PowerShell variables are case-insensitive: do not overwrite the
    # BusinessRoot parameter inside the account loop.
    $pendingBatchRoot = Join-Path (Join-Path $BusinessRoot '待发布') $account
    if ($batchSubfolder) { $pendingBatchRoot = Join-Path $pendingBatchRoot $batchSubfolder }
    $businessProjects = if (Test-Path -LiteralPath $pendingBatchRoot -PathType Container) { @(Get-ChildItem -LiteralPath $pendingBatchRoot -Directory).Count } else { 0 }
    $businessCovers = if (Test-Path -LiteralPath $pendingBatchRoot -PathType Container) { @(Get-ChildItem -LiteralPath $pendingBatchRoot -Recurse -File -Filter '成品封面图.png').Count } else { 0 }
    $qaPath = Join-Path $accountDir 'qa-results.json'
    $qaStatus = if (Test-Path -LiteralPath $qaPath -PathType Leaf) { try { [string](Get-Content -LiteralPath $qaPath -Raw -Encoding UTF8 | ConvertFrom-Json).status } catch { 'UNREADABLE' } } else { 'NOT_WRITTEN' }
    $status = if ($result) { [string]$result.status } else { 'NOT_STARTED' }
    $ready = if ($assignmentRows.Count) { @($assignmentRows | Where-Object { [string]$_.status -eq 'TECHNICAL_READY' }).Count } elseif ($result -and $null -ne $result.project_count) { [int]$result.project_count } else { 0 }
    $row = [ordered]@{
        account_id = $account
        status = $status
        expected_projects = $expected
        technically_ready_projects = $ready
        isolated_projects = $isolated.Count
        business_projects = $businessProjects
        business_covers = $businessCovers
        business_no_cover = [math]::Max(0, $businessProjects - $businessCovers)
        qa_status = $qaStatus
        account_record = if ($result) { Join-Path $accountDir 'account-result.json' } else { $null }
    }
    $rows.Add([pscustomobject]$row)
    if ($status -notin @('TECHNICAL_READY', 'INSTALLED') -or $isolated.Count -gt 0) {
        $exceptionItems = if ($isolated.Count) {
            @($isolated | ForEach-Object { [ordered]@{ order = [int]$_.order; source_ppt = [string]$_.ppt; error = [string]$_.error; status = [string]$_.status } })
        } elseif ($result -and $result.failed_projects) { @($result.failed_projects) } else { @() }
        $exceptions.Add([pscustomobject]@{
            account_id = $account
            status = $status
            error = if ($result) { [string]$result.error } else { 'No account checkpoint was written.' }
            isolated_projects = $exceptionItems
            action = '保留通过项目；仅对异常项目人工或 AI 介入，不自动重做整账号。'
        })
    }
}

$completed = @($rows | ForEach-Object technically_ready_projects | Measure-Object -Sum).Sum
$expectedTotal = @($rows | ForEach-Object expected_projects | Measure-Object -Sum).Sum
$report = [ordered]@{
    schema = 'medical-ppt-local-production-summary-v1'
    generated_at = (Get-Date).ToString('o')
    batch_id = [string]$plan.batch_id
    batch_date = [string]$plan.batch_date
    batch_subfolder = $batchSubfolder
    status = [string]$batch.status
    local_execution_only = $true
    codex_required_for_normal_production = $false
    planned_projects = $expectedTotal
    technically_ready_projects = $completed
    isolated_projects = @($exceptions | ForEach-Object { @($_.isolated_projects).Count } | Measure-Object -Sum).Sum
    accounts = @($rows)
    exception_count = $exceptions.Count
    exceptions_path = (Join-Path $run 'exceptions.json')
    dashboard_path = (Join-Path $run 'qa-dashboard.html')
    source_summary = $batchPath
}

$exceptionPath = Join-Path $run 'exceptions.json'
$summaryPath = Join-Path $run 'summary.json'
Write-JsonAtomic -Value ([ordered]@{ generated_at = (Get-Date).ToString('o'); batch_id = [string]$plan.batch_id; exceptions = @($exceptions) }) -Path $exceptionPath
Write-JsonAtomic -Value $report -Path $summaryPath

$percent = if ($expectedTotal) { [math]::Round(100 * [double]$completed / $expectedTotal, 1) } else { 0 }
$tableRows = @($rows | ForEach-Object {
    $class = if ($_.status -in @('INSTALLED', 'TECHNICAL_READY')) { 'ok' } elseif ($_.status -like 'PARTIAL*') { 'partial' } else { 'review' }
    "<tr class='$class'><td>$(Html $_.account_id)</td><td>$(Html $_.status)</td><td>$($_.technically_ready_projects) / $($_.expected_projects)</td><td>$($_.isolated_projects)</td><td>$($_.business_projects)</td><td>$($_.business_covers)</td><td>$(Html $_.qa_status)</td></tr>"
}) -join [Environment]::NewLine
$exceptionHtml = if ($exceptions.Count) {
    @($exceptions | ForEach-Object { "<li><strong>$(Html $_.account_id)</strong>：$(Html $_.error)</li>" }) -join [Environment]::NewLine
} else { '<li>无异常项目。</li>' }
$html = @"
<!doctype html><html lang="zh-CN"><meta charset="utf-8"><title>六账号生产 QA 看板</title>
<style>body{font:15px/1.5 system-ui,"Microsoft YaHei",sans-serif;margin:32px;color:#1f2937}h1{margin:0 0 6px}.muted{color:#64748b}.bar{height:18px;background:#e2e8f0;border-radius:9px;overflow:hidden;max-width:720px}.bar i{display:block;height:100%;background:#16a34a}table{border-collapse:collapse;width:100%;margin-top:24px}th,td{padding:9px;border-bottom:1px solid #e2e8f0;text-align:left}.ok{background:#f0fdf4}.partial{background:#fffbeb}.review{background:#fef2f2}code{background:#f1f5f9;padding:2px 5px;border-radius:3px}</style>
<h1>六账号生产 QA 看板</h1><p class="muted">批次：$(Html $plan.batch_id)　生成：$(Html $report.generated_at)　全程为本地脚本执行，无需 Codex 轮询。</p>
<p><strong>$completed / $expectedTotal</strong> 个项目已技术就绪（$percent%）</p><div class="bar"><i style="width:$percent%"></i></div>
<table><thead><tr><th>账号</th><th>状态</th><th>技术就绪</th><th>隔离异常</th><th>已入库</th><th>封面</th><th>QA</th></tr></thead><tbody>$tableRows</tbody></table>
<h2>异常摘要</h2><ul>$exceptionHtml</ul><p class="muted">异常项目保留在运行目录并写入 exceptions.json；其余通过项目不重做。</p>
</html>
"@
$html | Set-Content -LiteralPath (Join-Path $run 'qa-dashboard.html') -Encoding utf8NoBOM

[pscustomobject]@{ status = [string]$report.status; projects_ready = $completed; projects_planned = $expectedTotal; exceptions = $exceptions.Count; summary = $summaryPath; dashboard = (Join-Path $run 'qa-dashboard.html') } | ConvertTo-Json -Compress
