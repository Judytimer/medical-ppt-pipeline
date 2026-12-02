param([Parameter(Mandatory=$true)][string]$RunDir,[string]$OutputPath,[int]$RefreshSeconds=60)

# A derived view only. It never starts work and never assigns task success.
$ErrorActionPreference='Stop'
$run=(Resolve-Path -LiteralPath $RunDir).Path
if(-not $OutputPath){$OutputPath=Join-Path $run 'summary.html'}
Add-Type -AssemblyName System.Web
function HtmlEncode($v){[System.Web.HttpUtility]::HtmlEncode([string]$v)}
function Read-Json([string]$path){if(Test-Path -LiteralPath $path -PathType Leaf){try{return Get-Content -LiteralPath $path -Raw -Encoding UTF8|ConvertFrom-Json}catch{return $null}}}

$progress=& (Join-Path $PSScriptRoot 'get-production-progress.ps1') -RunDir $run|ConvertFrom-Json
$status=Read-Json (Join-Path $run 'status.json')
$legacy=Read-Json (Join-Path $run 'local-scheduler-state.json')
$now=Get-Date
$alert='';$level='ok';$state='未启动'
if($status){
  $runner=Get-Process -Id ([int]$status.runner_pid) -ErrorAction SilentlyContinue
  if([string]$status.task_state -eq 'running' -and -not $runner){$level='critical';$alert='生产已停止：Runner 进程不存在，且任务未完成。';$state='running / unknown'}
  elseif([string]$status.task_state -eq 'running'){
    $age=($now.ToUniversalTime()-[datetime]$status.last_heartbeat_at).TotalSeconds
    if($age -gt 1200){$level='critical';$alert='生产疑似停滞：Runner 心跳超时。';$state='running / suspect'}else{$state='running / healthy'}
  } elseif([string]$status.task_state -eq 'succeeded'){$state='succeeded / healthy'}
  else {$level='critical';$alert='生产未完成且 Runner 已退出：' + [string]$status.detail;$state=([string]$status.task_state)+' / '+[string]$status.health}
} elseif($legacy -and [string]$legacy.status -eq 'PAUSED_BY_USER'){
  $level='critical';$alert='生产已停止：旧调度器记录为 PAUSED_BY_USER，且尚未由权威 Runner 接管。';$state='legacy paused / no runner'
} elseif($progress.total -gt 0){$level='critical';$alert='生产未启动：计划存在，但没有权威 Runner 状态。';$state='no runner'}
if($progress.total -gt 0 -and $progress.technical_ready -lt $progress.total -and -not $alert){$level='critical';$alert='生产未完成，但当前状态没有足够的运行证据。'}

$cards=(@(
  @{label='计划总数';value=$progress.total},@{label='技术完成';value=$progress.technical_ready},@{label='首批待确认';value=$progress.first_batch_ready},
  @{label='本地回退';value=$progress.local_fallback},@{label='待审核/异常';value=$progress.review},@{label='未启动';value=$progress.not_started}
)|ForEach-Object{'<div class="card"><b>'+$_.value+'</b><span>'+ $_.label+'</span></div>'}) -join ''
$rows=@($progress.accounts|ForEach-Object{$c=$_.counts;'<tr><td>'+$(HtmlEncode $_.account_id)+'</td><td>'+$c.technical_ready+'/'+$c.total+'</td><td>'+$c.first_batch_ready+'</td><td>'+$c.local_fallback+'</td><td>'+$c.review+'</td><td>'+$c.not_started+'</td></tr>'})-join ''
$refresh=[Math]::Max(5,$RefreshSeconds)
$alertHtml=if($alert){'<div class="alert '+$level+'"><b>需处理</b> '+$(HtmlEncode $alert)+'</div>'}else{'<div class="alert ok"><b>正常</b> 当前无停止或异常告警。</div>'}
$meta='<div class="meta">运行：'+$(HtmlEncode (Split-Path $run -Leaf))+'<br>权威状态：'+$(HtmlEncode $state)+'<br>数据更新时间：'+$now.ToString('yyyy-MM-dd HH:mm:ss')+'<br><button onclick="location.reload()">手动刷新</button> <span class="hint">自动刷新：每 '+$refresh+' 秒。完成仅计 TECHNICAL_READY；看板不会把文件存在误报为完成。</span></div>'
$html=@(
  '<!doctype html><meta charset="utf-8">',('<meta http-equiv="refresh" content="'+$refresh+'">'),'<title>PPT 生产看板</title>',
  '<style>body{font:16px Segoe UI,Microsoft YaHei,sans-serif;margin:32px;color:#172033;max-width:1200px}.meta{color:#596579;margin:12px 0 20px}.cards{display:flex;gap:12px;flex-wrap:wrap}.card{min-width:125px;padding:15px;background:#f4f7fb;border-radius:9px}.card b{display:block;font-size:28px}.card span{font-size:13px;color:#596579}.alert{margin:18px 0;padding:14px;border-radius:8px}.alert.critical{background:#fff0f0;color:#9a1d1d;border:1px solid #f0b9b9}.alert.ok{background:#effaf3;color:#17663b;border:1px solid #b9e1c8}table{border-collapse:collapse;width:100%;margin-top:22px}th,td{text-align:left;padding:12px;border-bottom:1px solid #dce2ea}th{background:#f4f7fb}.hint{font-size:13px;color:#7b8798}button{padding:7px 12px}</style>',
  '<h1>PPT 生产看板</h1>',$meta,$alertHtml,'<div class="cards">',$cards,'</div>',
  '<table><thead><tr><th>账号</th><th>技术完成</th><th>首批待确认</th><th>本地回退</th><th>待审核/异常</th><th>未启动</th></tr></thead><tbody>',$rows,'</tbody></table>'
) -join [Environment]::NewLine
$html|Set-Content -LiteralPath $OutputPath -Encoding utf8NoBOM
[pscustomobject]@{status='WRITTEN';output=[IO.Path]::GetFullPath($OutputPath);task_state=$state;alert=$alert;progress=$progress}|ConvertTo-Json -Depth 12
