param(
    [Parameter(Mandatory = $true)] [string]$InputPath,
    [Parameter(Mandatory = $true)] [string]$OutputDir,
    [Parameter(Mandatory = $true)] [string]$AccountId,
    [string]$ManifestPath
)

$ErrorActionPreference = 'Stop'
$scriptRoot = Split-Path -Parent $MyInvocation.MyCommand.Path
$helper = Join-Path $scriptRoot 'account-slide-fingerprint.py'
if (-not (Test-Path -LiteralPath $helper -PathType Leaf)) { throw "Missing helper: $helper" }
$pythonCommand = Get-Command python -ErrorAction SilentlyContinue
if (-not $pythonCommand) { throw 'Python is required for account slide fingerprinting.' }
if (-not (Test-Path -LiteralPath $InputPath)) { throw "Input does not exist: $InputPath" }
if ([string]::IsNullOrWhiteSpace($AccountId)) { throw 'AccountId must not be empty.' }

$resolvedOutput = [IO.Path]::GetFullPath($OutputDir)
if (-not $ManifestPath) { $ManifestPath = Join-Path $resolvedOutput 'account-slide-fingerprint.json' }
$arguments = @(
    '-X', 'utf8', $helper, $InputPath,
    '--output-dir', $resolvedOutput,
    '--account-id', $AccountId,
    '--manifest', ([IO.Path]::GetFullPath($ManifestPath))
)
$toolOutput = & $pythonCommand.Source @arguments 2>&1
if ($LASTEXITCODE -ne 0) { throw "Account slide fingerprinting failed; see manifest: $ManifestPath" }
$manifest = Get-Content -LiteralPath $ManifestPath -Raw -Encoding UTF8 | ConvertFrom-Json
if ($manifest.status -ne 'PASS') { throw "Account slide fingerprint QA failed: $ManifestPath" }
$manifest
