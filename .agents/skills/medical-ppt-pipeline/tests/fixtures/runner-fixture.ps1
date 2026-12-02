param([int]$Seconds = 8, [int]$ExitCode = 0)
Start-Sleep -Seconds $Seconds
exit $ExitCode
