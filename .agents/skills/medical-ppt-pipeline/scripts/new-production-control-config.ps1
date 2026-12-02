param(
    [Parameter(Mandatory = $true)][string]$RunDir,
    [Parameter(Mandatory = $true)][string]$CommandPath,
    [string[]]$CommandArgument = @(),
    [int]$Port = 18765,
    [string]$OutputPath
)

# Configuration is local control metadata, not a task state file. The HTTP
# controller accepts only this pre-registered command and never arbitrary input.
$ErrorActionPreference='Stop'
$run=(Resolve-Path -LiteralPath $RunDir).Path
$command=(Resolve-Path -LiteralPath $CommandPath).Path
$root=(Resolve-Path -LiteralPath $PSScriptRoot).Path.TrimEnd('\')+'\'
if(-not $command.StartsWith($root,[StringComparison]::OrdinalIgnoreCase)){throw 'CONTROL_CONFIG_BLOCKED: command must be a pipeline script.'}
if($Port -lt 1025 -or $Port -gt 65535){throw 'CONTROL_CONFIG_BLOCKED: port is outside the user-port range.'}
if(-not $OutputPath){$OutputPath=Join-Path $run 'production-control.json'}
$token=([guid]::NewGuid().ToString('N')+[guid]::NewGuid().ToString('N'))
$config=[ordered]@{schema='medical-ppt-local-control-v1';run_dir=$run;command_path=$command;command_argument=@($CommandArgument);port=$Port;token=$token;created_at_utc=(Get-Date).ToUniversalTime().ToString('o')}
$tmp="$OutputPath.$PID.tmp";$config|ConvertTo-Json -Depth 8|Set-Content -LiteralPath $tmp -Encoding utf8NoBOM;Move-Item -LiteralPath $tmp -Destination $OutputPath -Force
[pscustomobject]@{status='CONFIGURED';config=$OutputPath;run_id=(Split-Path $run -Leaf);port=$Port}|ConvertTo-Json -Compress
