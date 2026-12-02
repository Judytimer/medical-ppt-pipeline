param(
  [Parameter(Mandatory=$true)][string]$RunDir,
  [int]$IntervalSeconds=10,
  [switch]$Once
)
$ErrorActionPreference='Stop'
$run=(Resolve-Path -LiteralPath $RunDir).Path
$interval=[Math]::Max(5,$IntervalSeconds)
$renderer=Join-Path $PSScriptRoot 'render-production-dashboard.ps1'
$lock=Join-Path $run '.dashboard-refresh.lock'

try {
  $stream=[System.IO.File]::Open($lock,[System.IO.FileMode]::CreateNew,[System.IO.FileAccess]::Write,[System.IO.FileShare]::None)
} catch { throw "DASHBOARD_REFRESH_ALREADY_RUNNING: $lock" }
try {
  $writer=[System.IO.StreamWriter]::new($stream)
  $writer.WriteLine((Get-Process -Id $PID).Id);$writer.Flush()
  do {
    & $renderer -RunDir $run -RefreshSeconds $interval | Out-Null
    if(-not $Once){ Start-Sleep -Seconds $interval }
  } while(-not $Once)
} finally {
  if($writer){$writer.Dispose()}elseif($stream){$stream.Dispose()}
  Remove-Item -LiteralPath $lock -Force -ErrorAction SilentlyContinue
}
