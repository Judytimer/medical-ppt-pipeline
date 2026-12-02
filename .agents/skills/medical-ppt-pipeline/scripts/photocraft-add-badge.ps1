param(
    [Parameter(Mandatory = $true)] [string]$InputPath,
    [Parameter(Mandatory = $true)] [string]$OutputPath,
    [string]$BadgeText = '成品',
    [string]$PhotoCraftCli
)

$ErrorActionPreference = 'Stop'
if (-not $PhotoCraftCli) { $PhotoCraftCli = $env:PHOTOCRAFT_CLI }
if (-not $PhotoCraftCli) {
    $command = Get-Command 'photocraft-cli.exe' -ErrorAction SilentlyContinue
    if ($command) { $PhotoCraftCli = $command.Source }
}
if (-not $PhotoCraftCli) {
    $knownPortable = 'C:\Users\Administrator\Documents\Codex\2026-10-17\ca\work\photocraft-0.9.0\portable\photocraft-0.9.0-windows-x64-portable\photocraft-cli.exe'
    if (Test-Path -LiteralPath $knownPortable -PathType Leaf) { $PhotoCraftCli = $knownPortable }
}
foreach ($path in @($InputPath, $PhotoCraftCli)) {
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { throw "Required file does not exist: $path" }
}

$outputParent = Split-Path -Parent $OutputPath
if ($outputParent) { New-Item -ItemType Directory -Path $outputParent -Force | Out-Null }
function Json([hashtable]$Value) { $Value | ConvertTo-Json -Compress -Depth 12 }
$arguments = [System.Collections.Generic.List[string]]::new()
$arguments.Add('run')
$arguments.Add('--new')
$arguments.Add((Json @{ width = 1200; height = 1600; background = '#ffffff'; name = 'photocraft-badge-overlay' }))
function Add-Command([string]$Id, [hashtable]$Params) {
    $arguments.Add('--cmd'); $arguments.Add($Id)
    if ($null -ne $Params) { $arguments.Add('--params'); $arguments.Add((Json $Params)) }
}
Add-Command 'file.placeEmbedded' @{ path = (Get-Item -LiteralPath $InputPath).FullName; fit = $false; smartObject = $true; center = @(600, 800) }
Add-Command 'shape.create' @{ kind = 'roundedRect'; rect = @(1128, 48, 60, 122); radii = 4; fill = '#263238'; name = '印章阴影' }
Add-Command 'layer.setProps' @{ opacity = 0.28 }
Add-Command 'shape.create' @{ kind = 'roundedRect'; rect = @(1120, 40, 60, 122); radii = 4; fill = '#d63031'; name = '状态印章' }
Add-Command 'type.create' @{ x = 1124; y = 54; box = @(1124, 54, 52, 100); text = (($BadgeText.ToCharArray()) -join "`n"); name = '状态印章文字'; align = 'center'; font = 'Microsoft YaHei'; size = 34; color = '#ffffff' }
$arguments.Add('--out'); $arguments.Add($OutputPath)
$arguments.Add('--format'); $arguments.Add('png')
$cliOutput = & $PhotoCraftCli @arguments 2>&1
if ($LASTEXITCODE -ne 0) { throw "PhotoCraft exited with code $LASTEXITCODE`: $cliOutput" }
if ($cliOutput -match 'font .* is not installed|fallback face') { throw "PhotoCraft reported a font fallback: $cliOutput" }
Get-Item -LiteralPath $OutputPath
