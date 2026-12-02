param([Parameter(Mandatory = $true)][string]$RunDir,[string]$OutputPath)

# Final compact handoff. It is derived from the authoritative status and
# checkpoints; it never assigns task success or changes project state.
$ErrorActionPreference='Stop'
$run=(Resolve-Path -LiteralPath $RunDir).Path
if(-not $OutputPath){$OutputPath=Join-Path $run 'summary.json'}
function Read-Json([string]$path){if(Test-Path -LiteralPath $path -PathType Leaf){try{return Get-Content -LiteralPath $path -Raw -Encoding UTF8|ConvertFrom-Json}catch{return $null}}}
$status=Read-Json (Join-Path $run 'status.json')
$progress=& (Join-Path $PSScriptRoot 'get-production-progress.ps1') -RunDir $run|ConvertFrom-Json
$edge=Read-Json (Join-Path $run 'edge-cases.json')
$result=[ordered]@{
  schema='medical-ppt-production-summary-v2';generated_at_utc=(Get-Date).ToUniversalTime().ToString('o');run_id=(Split-Path $run -Leaf);
  task_state=if($status){[string]$status.task_state}else{'unknown'};health=if($status){[string]$status.health}else{'unknown'};
  retry_count=if($status){[int]$status.retry_count}else{0};exit_code=if($status){$status.exit_code}else{$null};
  progress=$progress;edge_cases_path=if($edge){Join-Path $run 'edge-cases.json'}else{$null};edge_case_count=if($edge){[int]$edge.total_cases}else{0};
  requires_intervention=([int]$progress.local_fallback+[int]$progress.review -gt 0) -or ($status -and [string]$status.task_state -ne 'succeeded');
  model_calls=0
}
$tmp="$OutputPath.$PID.tmp";$result|ConvertTo-Json -Depth 20|Set-Content -LiteralPath $tmp -Encoding utf8NoBOM;Move-Item -LiteralPath $tmp -Destination $OutputPath -Force
$result|ConvertTo-Json -Depth 12
