$ErrorActionPreference = 'Stop'

$appPath = 'F:\医疗\DocPubAssistant.exe'
$workingDirectory = 'F:\医疗'

if (-not (Test-Path -LiteralPath $appPath -PathType Leaf)) {
    throw "DocPubAssistant executable not found: $appPath"
}

$existing = Get-CimInstance Win32_Process |
    Where-Object { $_.ExecutablePath -eq $appPath } |
    Select-Object -First 1

if ($existing) {
    [pscustomobject]@{
        Status = 'already-running'
        ProcessId = $existing.ProcessId
        ExecutablePath = $existing.ExecutablePath
        WorkingDirectory = $workingDirectory
    } | ConvertTo-Json -Compress
    exit 0
}

$process = Start-Process `
    -FilePath $appPath `
    -WorkingDirectory $workingDirectory `
    -PassThru

Start-Sleep -Milliseconds 1500
$running = Get-Process -Id $process.Id -ErrorAction SilentlyContinue

if (-not $running) {
    throw "DocPubAssistant exited before exposing a window. Process id: $($process.Id)"
}

[pscustomobject]@{
    Status = 'started'
    ProcessId = $process.Id
    ExecutablePath = $appPath
    WorkingDirectory = $workingDirectory
    MainWindowTitle = $running.MainWindowTitle
} | ConvertTo-Json -Compress
