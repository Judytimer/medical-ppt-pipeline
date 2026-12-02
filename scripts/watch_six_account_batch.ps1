param(
    [Parameter(Mandatory = $true)]
    [string]$RunDir,

    [string]$BusinessRoot = 'F:\医疗\医疗拼图',

    [ValidateRange(30, 3600)]
    [int]$IntervalSeconds = 60,

    [ValidateRange(30, 86400)]
    [int]$StallSeconds = 600
)

$ErrorActionPreference = 'Stop'
$monitor = Join-Path $PSScriptRoot 'monitor_six_account_batch.ps1'
if (-not (Test-Path -LiteralPath $monitor -PathType Leaf)) {
    throw "WATCH_BLOCKED: monitor script not found: $monitor"
}
$runResolved = (Resolve-Path -LiteralPath $RunDir).Path.TrimEnd('\')
$latestPath = Join-Path $runResolved 'monitor-latest.json'
$historyPath = Join-Path $runResolved 'monitor-history.jsonl'

while ($true) {
    $json = & $monitor -RunDir $runResolved -BusinessRoot $BusinessRoot -StallSeconds $StallSeconds
    $json | Set-Content -LiteralPath $latestPath -Encoding utf8NoBOM
    $json | Add-Content -LiteralPath $historyPath -Encoding utf8NoBOM
    $state = $json | ConvertFrom-Json
    if (-not [bool]$state.running) { break }
    Start-Sleep -Seconds $IntervalSeconds
}
