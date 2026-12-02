param([Parameter(Mandatory = $true)][string]$ConfigPath,[int]$MaxRequests=0)

# A tiny localhost-only control bridge for a pre-registered production run.
# It deliberately exposes only dashboard, status and one authenticated start
# action. It never accepts a command, path or arguments from HTTP.
$ErrorActionPreference='Stop'
$configPath=(Resolve-Path -LiteralPath $ConfigPath).Path
$config=Get-Content -LiteralPath $configPath -Raw -Encoding UTF8|ConvertFrom-Json
if([string]$config.schema -ne 'medical-ppt-local-control-v1'){throw 'CONTROL_SERVER_BLOCKED: unsupported config schema.'}
$run=(Resolve-Path -LiteralPath ([string]$config.run_dir)).Path
$command=(Resolve-Path -LiteralPath ([string]$config.command_path)).Path
$scriptRoot=(Resolve-Path -LiteralPath $PSScriptRoot).Path.TrimEnd('\')+'\'
if(-not $command.StartsWith($scriptRoot,[StringComparison]::OrdinalIgnoreCase)){throw 'CONTROL_SERVER_BLOCKED: command is outside pipeline scripts.'}
$port=[int]$config.port
$lockPath=Join-Path $run '.production-control-server.lock'
$lock=$null
function Add-Response([System.Net.HttpListenerResponse]$Response,[int]$Code,[string]$ContentType,[string]$Body){
  $bytes=[Text.Encoding]::UTF8.GetBytes($Body);$Response.StatusCode=$Code;$Response.ContentType=$ContentType+'; charset=utf-8';$Response.ContentLength64=$bytes.Length;$Response.Headers.Add('Cache-Control','no-store');$Response.OutputStream.Write($bytes,0,$bytes.Length);$Response.Close()
}
function Read-OptionalJson([string]$Path){if(Test-Path -LiteralPath $Path -PathType Leaf){try{return Get-Content -LiteralPath $Path -Raw -Encoding UTF8|ConvertFrom-Json}catch{return $null}}}
function Get-ControlStatus {
  $status=Read-OptionalJson (Join-Path $run 'status.json')
  $progress=& (Join-Path $PSScriptRoot 'get-production-progress.ps1') -RunDir $run|ConvertFrom-Json
  $runnerAlive=$false;if($status -and $status.runner_pid){$runnerAlive=$null -ne (Get-Process -Id ([int]$status.runner_pid) -ErrorAction SilentlyContinue)}
  [pscustomobject]@{run_id=(Split-Path $run -Leaf);task_state=if($status){$status.task_state}else{'unknown'};runner_alive=$runnerAlive;progress=$progress;can_start=(-not $runnerAlive)}
}
function Get-Dashboard {
  & (Join-Path $PSScriptRoot 'render-production-dashboard.ps1') -RunDir $run -RefreshSeconds 60|Out-Null
  $page=Get-Content -LiteralPath (Join-Path $run 'summary.html') -Raw -Encoding UTF8
  $tokenJson=([string]$config.token|ConvertTo-Json -Compress)
  $control=@'
<section style="margin-top:24px;padding:16px;border:1px solid #dce2ea;border-radius:8px">
<b>本地控制</b>
<p class="hint">此按钮只会启动本批次已登记的 Runner；不会向 AI 发送任务，也不能执行任意命令。</p>
<button id="startButton" onclick="startProduction()">启动 / 恢复本批次</button>
<span id="controlResult" class="hint"></span>
</section>
<script>
const controlToken = __TOKEN__;
async function startProduction(){
  const button=document.getElementById('startButton');
  const result=document.getElementById('controlResult');
  button.disabled=true; result.textContent='正在交给本地 Runner…';
  try {
    const response=await fetch('/api/start',{method:'POST',headers:{'X-Pipeline-Token':controlToken}});
    const body=await response.json();
    if(!response.ok) throw new Error(body.error || '启动失败');
    result.textContent='已启动本地 Runner（PID '+body.runner_pid+'），看板将在 60 秒内更新。';
    setTimeout(function(){location.reload()},1200);
  } catch(error) {
    result.textContent='未启动：'+error.message; button.disabled=false;
  }
}
</script>
'@
  $control=$control.Replace('__TOKEN__',$tokenJson)
  if($page -match '</body>'){return $page.Replace('</body>',$control+'</body>')}
  if($page -match '</html>'){return $page.Replace('</html>',$control+'</html>')}
  return $page+$control
}
try {
  try{$lock=[IO.File]::Open($lockPath,[IO.FileMode]::CreateNew,[IO.FileAccess]::Write,[IO.FileShare]::Read)}catch{throw "CONTROL_SERVER_ALREADY_RUNNING_OR_STALE_LOCK: $lockPath"}
  $bytes=[Text.Encoding]::UTF8.GetBytes([string]$PID);$lock.Write($bytes,0,$bytes.Length);$lock.Flush()
  $listener=[Net.HttpListener]::new();$listener.Prefixes.Add("http://127.0.0.1:$port/");$listener.Start()
  $requestCount=0
  while($listener.IsListening){
    $context=$listener.GetContext();$path=$context.Request.Url.AbsolutePath;$method=$context.Request.HttpMethod
    $requestCount++
    try {
      if($method -eq 'GET' -and $path -eq '/dashboard'){Add-Response $context.Response 200 'text/html' (Get-Dashboard);if($MaxRequests -gt 0 -and $requestCount -ge $MaxRequests){$listener.Stop()};continue}
      if($method -eq 'GET' -and $path -eq '/api/status'){Add-Response $context.Response 200 'application/json' ((Get-ControlStatus)|ConvertTo-Json -Depth 14);if($MaxRequests -gt 0 -and $requestCount -ge $MaxRequests){$listener.Stop()};continue}
      if($method -eq 'POST' -and $path -eq '/api/start'){
        if([string]$context.Request.Headers['X-Pipeline-Token'] -cne [string]$config.token){Add-Response $context.Response 403 'application/json' '{"error":"unauthorized"}';if($MaxRequests -gt 0 -and $requestCount -ge $MaxRequests){$listener.Stop()};continue}
        $snapshot=Get-ControlStatus
        if(-not $snapshot.can_start){Add-Response $context.Response 409 'application/json' '{"error":"runner already active"}';if($MaxRequests -gt 0 -and $requestCount -ge $MaxRequests){$listener.Stop()};continue}
        $result=& (Join-Path $PSScriptRoot 'start-production-run.ps1') -RunDir $run -CommandPath $command -CommandArgument @($config.command_argument) | ConvertFrom-Json
        Add-Response $context.Response 202 'application/json' ($result|ConvertTo-Json -Compress);if($MaxRequests -gt 0 -and $requestCount -ge $MaxRequests){$listener.Stop()};continue
      }
      Add-Response $context.Response 404 'application/json' '{"error":"not found"}'
    } catch { Add-Response $context.Response 500 'application/json' (([pscustomobject]@{error=$_.Exception.Message})|ConvertTo-Json -Compress) }
    if($MaxRequests -gt 0 -and $requestCount -ge $MaxRequests){break}
  }
} finally {
  if($listener){$listener.Stop();$listener.Close()};if($lock){$lock.Dispose()};Remove-Item -LiteralPath $lockPath -Force -ErrorAction SilentlyContinue
}
