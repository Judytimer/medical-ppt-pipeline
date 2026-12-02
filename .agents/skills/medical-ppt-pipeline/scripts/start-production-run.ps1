param(
    [Parameter(Mandatory = $true)][string]$RunDir,
    [Parameter(Mandatory = $true)][string]$CommandPath,
    [string[]]$CommandArgument = @(),
    [int]$HeartbeatSeconds = 15,
    [int]$SuspectAfterSeconds = 1200,
    [int]$WatchIntervalSeconds = 60,
    [int]$MaxAttempts = 2
)

# The only supported detached launch path. It starts the canonical runner and
# a read-only watchdog together; callers must not start worker scripts directly.
$ErrorActionPreference='Stop'
$run=(Resolve-Path -LiteralPath $RunDir).Path
$runner=Join-Path $PSScriptRoot 'production-runner.ps1'
$watchdog=Join-Path $PSScriptRoot 'watch-production-run.ps1'
$lock=Join-Path $run '.production-runner.lock'
if(Test-Path -LiteralPath $lock -PathType Leaf){throw "RUN_ALREADY_ACTIVE_OR_STALE_LOCK: $lock"}
$pwsh=(Get-Command pwsh.exe -ErrorAction Stop).Source
function Join-ProcessArguments([object[]]$Values) {
    return (($Values | ForEach-Object { '"' + ([string]$_).Replace('"','\"') + '"' }) -join ' ')
}
$specPath=Join-Path $run 'runner-command.json'
[ordered]@{command_path=(Resolve-Path -LiteralPath $CommandPath).Path;command_argument=@($CommandArgument);created_at_utc=(Get-Date).ToUniversalTime().ToString('o')}|ConvertTo-Json -Depth 6|Set-Content -LiteralPath $specPath -Encoding utf8NoBOM
$runnerArgs=@('-NoProfile','-ExecutionPolicy','Bypass','-File',$runner,'-RunDir',$run,'-CommandSpecPath',$specPath,'-HeartbeatSeconds',$HeartbeatSeconds,'-SuspectAfterSeconds',$SuspectAfterSeconds,'-MaxAttempts',$MaxAttempts)
$runnerProcess=Start-Process -FilePath $pwsh -ArgumentList (Join-ProcessArguments $runnerArgs) -WorkingDirectory $run -WindowStyle Hidden -PassThru -RedirectStandardOutput (Join-Path $run 'runner.stdout.log') -RedirectStandardError (Join-Path $run 'runner.stderr.log')
Start-Sleep -Milliseconds 750
if($runnerProcess.HasExited){throw "RUNNER_START_FAILED: inspect $(Join-Path $run 'runner.stderr.log')"}
$watchArgs=@('-NoProfile','-ExecutionPolicy','Bypass','-File',$watchdog,'-RunDir',$run,'-SuspectAfterSeconds',$SuspectAfterSeconds,'-IntervalSeconds',$WatchIntervalSeconds,'-Loop','-RenderDashboard','-DesktopAlert')
$watchProcess=Start-Process -FilePath $pwsh -ArgumentList (Join-ProcessArguments $watchArgs) -WorkingDirectory $run -WindowStyle Hidden -PassThru -RedirectStandardOutput (Join-Path $run 'watchdog.stdout.log') -RedirectStandardError (Join-Path $run 'watchdog.stderr.log')
[pscustomobject]@{status='STARTED';run_id=(Split-Path $run -Leaf);runner_pid=$runnerProcess.Id;watchdog_pid=$watchProcess.Id;status_path=(Join-Path $run 'status.json');dashboard=(Join-Path $run 'summary.html');model_calls=0}|ConvertTo-Json -Compress
