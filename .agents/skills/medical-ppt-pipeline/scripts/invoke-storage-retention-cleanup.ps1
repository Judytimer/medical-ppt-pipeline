param(
    [Parameter(Mandatory = $true)][string]$PlanPath,
    [Parameter(Mandatory = $true)][string]$ResolutionPath,
    [Parameter(Mandatory = $true)][string]$OutputDir,
    [string]$BusinessRoot = 'F:\医疗\医疗拼图',
    [string]$RegistryDb = 'F:\医疗\_pipeline-state\account-material-registry.sqlite3',
    [switch]$Apply
)

$ErrorActionPreference = 'Stop'
$scriptRoot = $PSScriptRoot
$registry = Join-Path $scriptRoot 'account-material-registry.py'
$outputFull = [IO.Path]::GetFullPath($OutputDir)
New-Item -ItemType Directory -Path $outputFull -Force | Out-Null
foreach($required in @($PlanPath,$ResolutionPath,$registry,$RegistryDb)) {
    if (-not (Test-Path -LiteralPath $required -PathType Leaf)) { throw "RETENTION_CLEANUP_BLOCKED: missing file $required" }
}
if (-not (Test-Path -LiteralPath $BusinessRoot -PathType Container)) { throw "RETENTION_CLEANUP_BLOCKED: missing business root $BusinessRoot" }

function Read-Json([string]$Path) { Get-Content -LiteralPath $Path -Raw -Encoding UTF8 | ConvertFrom-Json }
function Get-Sha256([string]$Path) {
    if (-not $script:hashCache.ContainsKey($Path)) { $script:hashCache[$Path] = (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToUpperInvariant() }
    return [string]$script:hashCache[$Path]
}
function Test-UnderPath([string]$Path,[string]$Root) {
    $full=[IO.Path]::GetFullPath($Path);$rootFull=[IO.Path]::GetFullPath($Root).TrimEnd('\')+'\'
    return $full.StartsWith($rootFull,[StringComparison]::OrdinalIgnoreCase)
}
function Add-Action([string]$RunId,[string]$Category,[string]$Path,[string]$Evidence,[string]$ReferencePath) {
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return }
    $allowed=$false
    foreach($root in $script:allowedRunRoots){if(Test-UnderPath $Path $root){$allowed=$true;break}}
    if(-not $allowed){throw "RETENTION_CLEANUP_BLOCKED: target escapes run roots: $Path"}
    if(Test-UnderPath $Path $BusinessRoot){throw "RETENTION_CLEANUP_BLOCKED: business file cannot be a cleanup target: $Path"}
    $item=Get-Item -LiteralPath $Path
    $script:actions.Add([pscustomobject]@{run_id=$RunId;category=$Category;path=$item.FullName;bytes=[int64]$item.Length;evidence=$Evidence;reference_path=$ReferencePath})
}

$plan=Read-Json $PlanPath
$resolution=Read-Json $ResolutionPath
if([string]$plan.mode -ne 'READ_ONLY_PLAN'){throw 'RETENTION_CLEANUP_BLOCKED: plan is not read-only plan schema.'}
if([bool]$resolution.delete_authorized){throw 'RETENTION_CLEANUP_BLOCKED: AI resolution must not self-authorize deletion.'}

$script:allowedRunRoots=@($plan.run_roots|ForEach-Object{[IO.Path]::GetFullPath([string]$_)})
$approvedRetryRuns=[Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
foreach($row in @($resolution.resolutions|Where-Object{[string]$_.decision -like 'ADVANCE_TO_SCRIPT_HASH_REVERIFY*'})){[void]$approvedRetryRuns.Add([string]$row.run_id)}
$eligibleRuns=@($plan.runs|Where-Object{[bool]$_.installed -and [int]$_.age_days -ge [int]$plan.min_run_age_days})
$hashCache=@{}
$actions=[Collections.Generic.List[object]]::new()
$skips=[Collections.Generic.List[object]]::new()
$contextCache=@{}

foreach($runRow in $eligibleRuns){
    $runId=[string]$runRow.run_id;$runDir=[IO.Path]::GetFullPath([string]$runRow.run_dir)
    $rootAllowed=$false;foreach($root in $allowedRunRoots){if(Test-UnderPath $runDir $root){$rootAllowed=$true;break}}
    if(-not $rootAllowed){throw "RETENTION_CLEANUP_BLOCKED: run escapes roots: $runDir"}
    $summaryPath=Join-Path $runDir 'six-account-run.json';if(-not(Test-Path -LiteralPath $summaryPath)){continue}
    $summary=Read-Json $summaryPath
    if([string]$summary.status -ne 'INSTALLED' -or [int]$summary.failed_accounts -ne 0){continue}

    foreach($manifestPath in @(Get-ChildItem -LiteralPath $runDir -Recurse -File -Filter 'input-manifest.json' -ErrorAction SilentlyContinue)){
        $manifest=Read-Json $manifestPath.FullName
        foreach($entry in @($manifest.files)){
            $snapshot=[string]$(if($entry.snapshot_path){$entry.snapshot_path}elseif($entry.snapshot){$entry.snapshot}else{''})
            $source=[string]$entry.path;$expected=([string]$entry.sha256).ToUpperInvariant()
            if([string]::IsNullOrWhiteSpace($snapshot)-or-not(Test-Path -LiteralPath $snapshot -PathType Leaf)){continue}
            if(-not(Test-UnderPath $snapshot $runDir)){$skips.Add([pscustomobject]@{run_id=$runId;category='input_snapshot_pptx';path=$snapshot;reason='SNAPSHOT_OUTSIDE_RUN'});continue}
            if(-not(Test-Path -LiteralPath $source -PathType Leaf)){$skips.Add([pscustomobject]@{run_id=$runId;category='input_snapshot_pptx';path=$snapshot;reason='SOURCE_MISSING';reference=$source});continue}
            $sourceHash=Get-Sha256 $source;$snapshotHash=Get-Sha256 $snapshot
            if($sourceHash -eq $expected -and $snapshotHash -eq $expected){Add-Action $runId 'input_snapshot_pptx' $snapshot 'source_and_snapshot_sha256_match_manifest' $source}
            else{$skips.Add([pscustomobject]@{run_id=$runId;category='input_snapshot_pptx';path=$snapshot;reason='HASH_MISMATCH';reference=$source})}
        }
    }

    $batch=[string]$summary.batch_subfolder
    foreach($account in @($summary.accounts)){
        $accountId=[string]$account.account_id
        $manifestPath=Join-Path (Join-Path (Join-Path $runDir 'accounts') $accountId) 'manifest.json'
        if(-not(Test-Path -LiteralPath $manifestPath -PathType Leaf)){continue}
        $manifest=Read-Json $manifestPath
        foreach($project in @($manifest.projects)){
            $projectName=[string]$project.project;$runOutput=[string]$project.run_output
            if(-not(Test-Path -LiteralPath $runOutput -PathType Container)-or-not(Test-UnderPath $runOutput $runDir)){continue}
            $businessCandidates=[Collections.Generic.List[string]]::new()
            $pending=Join-Path (Join-Path (Join-Path (Join-Path $BusinessRoot '待发布') $accountId) $batch) $projectName
            if(Test-Path -LiteralPath $pending -PathType Container){$businessCandidates.Add($pending)}
            $archiveAccount=Join-Path (Join-Path $BusinessRoot '归档') $accountId
            if(Test-Path -LiteralPath $archiveAccount -PathType Container){
                foreach($d in @(Get-ChildItem -LiteralPath $archiveAccount -Directory -ErrorAction SilentlyContinue|Where-Object{$_.Name -eq $projectName -or $_.Name.StartsWith($projectName+'_',[StringComparison]::OrdinalIgnoreCase)})){$businessCandidates.Add($d.FullName)}
            }
            $unique=@($businessCandidates|Sort-Object -Unique)
            if($unique.Count -ne 1){$skips.Add([pscustomobject]@{run_id=$runId;category='run_collage_copy';path=$runOutput;reason='BUSINESS_TARGET_NOT_UNIQUE';candidate_count=$unique.Count});continue}
            $businessProject=$unique[0]
            foreach($file in @(Get-ChildItem -LiteralPath $runOutput -File -Filter '*.png' -ErrorAction SilentlyContinue)){
                $target=Join-Path $businessProject $file.Name
                if(-not(Test-Path -LiteralPath $target -PathType Leaf)){$skips.Add([pscustomobject]@{run_id=$runId;category='run_collage_copy';path=$file.FullName;reason='BUSINESS_FILE_MISSING';reference=$target});continue}
                if((Get-Sha256 $file.FullName) -eq (Get-Sha256 $target)){Add-Action $runId 'run_collage_copy' $file.FullName 'run_and_business_sha256_match' $target}
                else{$skips.Add([pscustomobject]@{run_id=$runId;category='run_collage_copy';path=$file.FullName;reason='BUSINESS_HASH_MISMATCH';reference=$target})}
            }
        }
    }

    if($approvedRetryRuns.Contains($runId)){
        $retryRoot=Join-Path $runDir 'retry-discarded'
        if(Test-Path -LiteralPath $retryRoot -PathType Container){
            $accountIds=@($summary.accounts|ForEach-Object{[string]$_.account_id}|Sort-Object -Unique)
            $registrySources=@{}
            foreach($accountId in $accountIds){
                if(-not $contextCache.ContainsKey($accountId)){
                    $contextPath=Join-Path $OutputDir ("registry-context-"+($accountId -replace '[^\p{L}\p{Nd}_-]','_')+'.json')
                    & py $registry --db $RegistryDb context --account-id $accountId --output $contextPath | Out-Null
                    if($LASTEXITCODE -ne 0){throw "RETENTION_CLEANUP_BLOCKED: registry context failed for $accountId"}
                    $contextCache[$accountId]=Read-Json $contextPath
                }
                foreach($assignment in @($contextCache[$accountId].assignments)){
                    $sha=([string]$assignment.source_sha256).ToUpperInvariant()
                    if(-not $registrySources.ContainsKey($sha)){$registrySources[$sha]=[Collections.Generic.List[string]]::new()}
                    foreach($p in @($assignment.source_paths)){if(-not[string]::IsNullOrWhiteSpace([string]$p)){$registrySources[$sha].Add([string]$p)}}
                }
            }
            foreach($file in @(Get-ChildItem -LiteralPath $retryRoot -File -Recurse -ErrorAction SilentlyContinue|Where-Object{$_.Extension.ToLowerInvariant() -in @('.pptx','.png','.jpg','.jpeg')})){
                if($file.Extension -ieq '.pptx'){
                    $sha=Get-Sha256 $file.FullName;$verifiedSource=$null
                    if($registrySources.ContainsKey($sha)){
                        foreach($source in @($registrySources[$sha])){if(Test-Path -LiteralPath $source -PathType Leaf){if((Get-Sha256 $source)-eq $sha){$verifiedSource=$source;break}}}
                    }
                    if($verifiedSource){Add-Action $runId 'retry_discarded_media' $file.FullName 'discarded_snapshot_matches_registry_source_sha256' $verifiedSource}
                    else{$skips.Add([pscustomobject]@{run_id=$runId;category='retry_discarded_media';path=$file.FullName;reason='NO_VERIFIED_REGISTRY_SOURCE'})}
                }else{Add-Action $runId 'retry_discarded_media' $file.FullName 'installed_run_and_ai_confirmed_replacement_complete' $summaryPath}
            }
        }
    }
}

$actionBytes=[int64](($actions|Measure-Object bytes -Sum).Sum)
$preflight=[ordered]@{schema='medical-ppt-storage-retention-cleanup-v1';mode=$(if($Apply){'APPLY'}else{'DRY_RUN'});generated_at=(Get-Date).ToUniversalTime().ToString('o');action_count=$actions.Count;action_bytes=$actionBytes;action_gb=[math]::Round($actionBytes/1GB,3);skip_count=$skips.Count;actions=@($actions);skips=@($skips)}
$preflightPath=Join-Path $outputFull 'cleanup-preflight.json';$preflight|ConvertTo-Json -Depth 8|Set-Content -LiteralPath $preflightPath -Encoding utf8NoBOM

$deleted=[Collections.Generic.List[object]]::new()
if($Apply){
    foreach($action in $actions){
        if(-not(Test-Path -LiteralPath $action.path -PathType Leaf)){continue}
        $before=Get-Item -LiteralPath $action.path
        Remove-Item -LiteralPath $before.FullName -Force
        if(Test-Path -LiteralPath $before.FullName){throw "RETENTION_CLEANUP_FAILED: file still exists $($before.FullName)"}
        $deleted.Add([pscustomobject]@{path=$before.FullName;bytes=[int64]$before.Length;run_id=$action.run_id;category=$action.category;evidence=$action.evidence;reference_path=$action.reference_path})
    }
}
$deletedBytes=[int64](($deleted|Measure-Object bytes -Sum).Sum)
$result=[ordered]@{schema='medical-ppt-storage-retention-cleanup-result-v1';status=$(if($Apply){'APPLIED'}else{'DRY_RUN'});deleted_count=$deleted.Count;deleted_bytes=$deletedBytes;deleted_gb=[math]::Round($deletedBytes/1GB,3);skipped_count=$skips.Count;preflight=$preflightPath;deleted=@($deleted)}
$resultPath=Join-Path $outputFull 'cleanup-result.json';$result|ConvertTo-Json -Depth 8|Set-Content -LiteralPath $resultPath -Encoding utf8NoBOM
[pscustomobject]@{status=$result.status;planned_files=$actions.Count;planned_gb=[math]::Round($actionBytes/1GB,3);deleted_files=$deleted.Count;deleted_gb=$result.deleted_gb;skipped=$skips.Count;preflight=$preflightPath;result=$resultPath}
