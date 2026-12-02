param(
    [ValidateRange(1, 90)] [int]$Days = 7,
    [datetimeoffset]$WindowStart = [datetimeoffset]::MinValue,
    [string]$CodexRoot = (Join-Path $env:USERPROFILE '.codex'),
    [string]$OutputPath,
    [switch]$CompactOutput
)

$ErrorActionPreference = 'Stop'

if ($WindowStart -eq [datetimeoffset]::MinValue) {
    $WindowStart = [datetimeoffset]::Now.AddDays(-$Days)
}

$sessionIndexPath = Join-Path $CodexRoot 'session_index.jsonl'
$sessionsRoot = Join-Path $CodexRoot 'sessions'
if (-not (Test-Path -LiteralPath $sessionIndexPath -PathType Leaf)) {
    throw "CODEX_USAGE_AUDIT_BLOCKED: session index is missing: $sessionIndexPath"
}
if (-not (Test-Path -LiteralPath $sessionsRoot -PathType Container)) {
    throw "CODEX_USAGE_AUDIT_BLOCKED: sessions directory is missing: $sessionsRoot"
}

$rgCommand = Get-Command rg -ErrorAction SilentlyContinue
if ($null -eq $rgCommand) {
    throw 'CODEX_USAGE_AUDIT_BLOCKED: ripgrep (rg) is required for bounded JSONL scanning.'
}

$titleById = @{}
Get-Content -LiteralPath $sessionIndexPath -Encoding UTF8 | ForEach-Object {
    try {
        $row = $_ | ConvertFrom-Json
        if ($row.id -and $row.thread_name) { $titleById[[string]$row.id] = [string]$row.thread_name }
    }
    catch { }
}

function Get-ThreadIdFromFilename {
    param([Parameter(Mandatory = $true)][string]$Name)
    $match = [regex]::Match($Name, '([0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12})', 'IgnoreCase')
    if ($match.Success) { return $match.Groups[1].Value.ToLowerInvariant() }
    return ''
}

function Add-Count {
    param([hashtable]$Table, [string]$Key, [int]$Increment = 1)
    if (-not $Table.ContainsKey($Key)) { $Table[$Key] = 0 }
    $Table[$Key] += $Increment
}

$taskRows = [System.Collections.Generic.List[object]]::new()
$files = @(Get-ChildItem -LiteralPath $sessionsRoot -Recurse -File -Filter '*.jsonl' |
    Where-Object { $_.LastWriteTimeUtc -ge $WindowStart.UtcDateTime } |
    Sort-Object LastWriteTimeUtc)

foreach ($file in $files) {
    $threadId = Get-ThreadIdFromFilename -Name $file.Name
    $title = if ($titleById.ContainsKey($threadId)) { $titleById[$threadId] } else { $threadId }
    [int64]$inputTokens = 0
    [int64]$cachedInputTokens = 0
    [int64]$outputTokens = 0
    [int64]$reasoningTokens = 0
    [int]$modelCalls = 0
    $toolCounts = @{}

    & $rgCommand.Source '"type":"token_count"|"type":"response_item"' -- $file.FullName | ForEach-Object {
        try { $record = $_ | ConvertFrom-Json } catch { return }
        if (([datetimeoffset]$record.timestamp) -lt $WindowStart) { return }

        if ($record.type -eq 'event_msg' -and $record.payload.type -eq 'token_count') {
            $usage = $record.payload.info.last_token_usage
            if ($null -ne $usage) {
                $inputTokens += [int64]$usage.input_tokens
                $cachedInputTokens += [int64]$usage.cached_input_tokens
                $outputTokens += [int64]$usage.output_tokens
                $reasoningTokens += [int64]$usage.reasoning_output_tokens
                $modelCalls++
            }
            return
        }

        if ($record.type -ne 'response_item') { return }
        $payload = $record.payload
        if ($payload.type -eq 'custom_tool_call') {
            $matches = [regex]::Matches([string]$payload.input, 'tools\.([A-Za-z0-9_]+)')
            if ($matches.Count -eq 0) {
                Add-Count -Table $toolCounts -Key 'custom_no_nested_tool'
            }
            else {
                foreach ($match in $matches) { Add-Count -Table $toolCounts -Key $match.Groups[1].Value }
            }
        }
        elseif ($payload.type -eq 'function_call') {
            $key = if ($payload.namespace) { "$($payload.namespace).$($payload.name)" } else { [string]$payload.name }
            Add-Count -Table $toolCounts -Key $key
        }
    }

    if ($modelCalls -eq 0) { continue }
    $uncachedInputTokens = $inputTokens - $cachedInputTokens
    $taskRows.Add([pscustomobject]@{
        thread_id = $threadId
        title = $title
        file = $file.FullName
        model_calls = $modelCalls
        input_tokens = $inputTokens
        cached_input_tokens = $cachedInputTokens
        uncached_input_tokens = $uncachedInputTokens
        output_tokens = $outputTokens
        reasoning_output_tokens = $reasoningTokens
        effective_token_proxy = $uncachedInputTokens + $outputTokens
        tools = @($toolCounts.GetEnumerator() | Sort-Object Value -Descending | ForEach-Object {
            [ordered]@{ name = $_.Key; calls = $_.Value }
        })
    })
}

$groupedTasks = [System.Collections.Generic.List[object]]::new()
foreach ($group in @($taskRows | Group-Object thread_id)) {
    $rows = @($group.Group)
    $toolTotals = @{}
    foreach ($row in $rows) {
        foreach ($tool in @($row.tools)) { Add-Count -Table $toolTotals -Key ([string]$tool.name) -Increment ([int]$tool.calls) }
    }
    $groupedTasks.Add([pscustomobject]@{
        thread_id = $group.Name
        title = [string]$rows[-1].title
        model_calls = [int](($rows.model_calls | Measure-Object -Sum).Sum)
        input_tokens = [int64](($rows.input_tokens | Measure-Object -Sum).Sum)
        cached_input_tokens = [int64](($rows.cached_input_tokens | Measure-Object -Sum).Sum)
        uncached_input_tokens = [int64](($rows.uncached_input_tokens | Measure-Object -Sum).Sum)
        output_tokens = [int64](($rows.output_tokens | Measure-Object -Sum).Sum)
        reasoning_output_tokens = [int64](($rows.reasoning_output_tokens | Measure-Object -Sum).Sum)
        effective_token_proxy = [int64](($rows.effective_token_proxy | Measure-Object -Sum).Sum)
        tools = @($toolTotals.GetEnumerator() | Sort-Object Value -Descending | ForEach-Object {
            [ordered]@{ name = $_.Key; calls = $_.Value }
        })
    })
}

$orderedTasks = @($groupedTasks | Sort-Object effective_token_proxy -Descending)
$effectiveTotal = [int64](($orderedTasks.effective_token_proxy | Measure-Object -Sum).Sum)
foreach ($task in $orderedTasks) {
    $share = if ($effectiveTotal -gt 0) { [math]::Round(100 * $task.effective_token_proxy / $effectiveTotal, 1) } else { 0 }
    $task | Add-Member -NotePropertyName effective_proxy_share_percent -NotePropertyValue $share
}

$allToolTotals = @{}
foreach ($task in $orderedTasks) {
    foreach ($tool in @($task.tools)) { Add-Count -Table $allToolTotals -Key ([string]$tool.name) -Increment ([int]$tool.calls) }
}

$report = [ordered]@{
    schema = 'medical-ppt-codex-usage-audit-v1'
    generated_at = [datetimeoffset]::Now.ToString('o')
    window_start = $WindowStart.ToString('o')
    window_end = [datetimeoffset]::Now.ToString('o')
    note = 'effective_token_proxy = uncached input + output. It is a local comparison aid, not OpenAI billing or allowance accounting.'
    summary = [ordered]@{
        task_count = $orderedTasks.Count
        model_calls = [int](($orderedTasks.model_calls | Measure-Object -Sum).Sum)
        input_tokens = [int64](($orderedTasks.input_tokens | Measure-Object -Sum).Sum)
        cached_input_tokens = [int64](($orderedTasks.cached_input_tokens | Measure-Object -Sum).Sum)
        uncached_input_tokens = [int64](($orderedTasks.uncached_input_tokens | Measure-Object -Sum).Sum)
        output_tokens = [int64](($orderedTasks.output_tokens | Measure-Object -Sum).Sum)
        reasoning_output_tokens = [int64](($orderedTasks.reasoning_output_tokens | Measure-Object -Sum).Sum)
        effective_token_proxy = $effectiveTotal
        tools = @($allToolTotals.GetEnumerator() | Sort-Object Value -Descending | ForEach-Object {
            [ordered]@{ name = $_.Key; calls = $_.Value }
        })
    }
    tasks = $orderedTasks
}

$json = if ($CompactOutput) { $report | ConvertTo-Json -Depth 10 -Compress } else { $report | ConvertTo-Json -Depth 10 }
if ($OutputPath) {
    $resolvedOutput = [IO.Path]::GetFullPath($OutputPath)
    $parent = Split-Path -Parent $resolvedOutput
    if ($parent) { New-Item -ItemType Directory -Force -Path $parent | Out-Null }
    Set-Content -LiteralPath $resolvedOutput -Value $json -Encoding utf8NoBOM
}
$json
