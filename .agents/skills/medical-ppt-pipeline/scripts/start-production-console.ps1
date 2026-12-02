param([Parameter(Mandatory = $true)][string]$ConfigPath)

# Desktop-facing helper: reuse an existing local console, or start one and
# then open its localhost dashboard. It does not start production by itself.
$ErrorActionPreference='Stop'
$configPath=(Resolve-Path -LiteralPath $ConfigPath).Path
$config=Get-Content -LiteralPath $configPath -Raw -Encoding UTF8|ConvertFrom-Json
$run=(Resolve-Path -LiteralPath ([string]$config.run_dir)).Path
$port=[int]$config.port;$lockPath=Join-Path $run '.production-control-server.lock'
$reuse=$false
if(Test-Path -LiteralPath $lockPath -PathType Leaf){
  $lockText=Get-Content -LiteralPath $lockPath -Raw -ErrorAction SilentlyContinue
  $existing=0;[void][int]::TryParse($lockText.Trim(),[ref]$existing)
  if($existing -and (Get-Process -Id $existing -ErrorAction SilentlyContinue)){$reuse=$true}else{Remove-Item -LiteralPath $lockPath -Force -ErrorAction SilentlyContinue}
}
if(-not $reuse){
  $server=Join-Path $PSScriptRoot 'production-control-server.ps1'
  $args='-NoProfile -ExecutionPolicy Bypass -File "'+$server+'" -ConfigPath "'+$configPath+'"'
  $process=Start-Process -FilePath (Get-Command pwsh.exe -ErrorAction Stop).Source -ArgumentList $args -WindowStyle Hidden -PassThru -RedirectStandardOutput (Join-Path $run 'control-server.stdout.log') -RedirectStandardError (Join-Path $run 'control-server.stderr.log')
  Start-Sleep -Milliseconds 750
  if($process.HasExited){throw "CONTROL_SERVER_START_FAILED: inspect $(Join-Path $run 'control-server.stderr.log')"}
}
$url="http://127.0.0.1:$port/dashboard";Start-Process $url
[pscustomobject]@{status=if($reuse){'REUSED'}else{'STARTED'};dashboard=$url;production_started=$false}|ConvertTo-Json -Compress
