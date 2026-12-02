$ErrorActionPreference = 'Stop'
$scriptRoot = $PSScriptRoot
$helper = Join-Path $scriptRoot 'copyright-exclusions.ps1'
$resolver = Join-Path $scriptRoot 'resolve-task-inputs.ps1'
. $helper
$catalog = Import-CopyrightExclusionCatalog

function Assert-True([bool]$Condition, [string]$Message) {
    if (-not $Condition) { throw "TEST_FAILED: $Message" }
}

Assert-True ($catalog.titles.Count -eq 96) 'catalog must contain 96 literal titles'
Assert-True ($null -ne (Find-CopyrightExclusionMatch -Value '心肺复苏ＣＰＲ 参赛版 (1).pptx' -Catalog $catalog)) 'NFKC/copy suffix variant must match'
Assert-True ($null -ne (Find-CopyrightExclusionMatch -Value '低钾血症的护理.pptx' -Catalog $catalog)) 'page-count suffix variant must match'
Assert-True ($null -ne (Find-CopyrightExclusionMatch -Value '压疮预防及护理.pptx' -Catalog $catalog)) 'PPT numeric suffix variant must match'
Assert-True ($null -eq (Find-CopyrightExclusionMatch -Value '完全不同的安全课件.pptx' -Catalog $catalog)) 'unrelated title must not match'

$tempRoot = Join-Path ([IO.Path]::GetTempPath()) ("medical-ppt-copyright-test-" + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $tempRoot | Out-Null
try {
    $safe = Join-Path $tempRoot '完全不同的安全课件.pptx'
    $blocked = Join-Path $tempRoot '低钾血症的护理【26页】.pptx'
    [IO.File]::WriteAllBytes($safe, [byte[]](1,2,3))
    [IO.File]::WriteAllBytes($blocked, [byte[]](4,5,6))
    $manifestPath = Join-Path ([IO.Path]::GetTempPath()) ("medical-ppt-copyright-manifest-" + [guid]::NewGuid().ToString('N') + '.json')
    try {
        & $resolver -InputDir $tempRoot -OutputManifest $manifestPath -DisableControlledDiscovery -CompactOutput | Out-Null
        $manifest = Get-Content -LiteralPath $manifestPath -Raw -Encoding UTF8 | ConvertFrom-Json
        Assert-True ($manifest.file_count -eq 1) 'resolver must keep only the safe input'
        Assert-True ($manifest.skipped_copyright_count -eq 1) 'resolver must record one copyright exclusion'
        Assert-True ([string]$manifest.files[0].name -eq '完全不同的安全课件.pptx') 'resolver selected the wrong file'
    } finally {
        Remove-Item -LiteralPath $manifestPath -Force -ErrorAction SilentlyContinue
    }

    $explicitBlocked = $false
    $explicitManifest = Join-Path ([IO.Path]::GetTempPath()) ("medical-ppt-copyright-explicit-" + [guid]::NewGuid().ToString('N') + '.json')
    try {
        try {
            & $resolver -InputDir $tempRoot -OutputManifest $explicitManifest -ExpectedNames @('低钾血症的护理【26页】.pptx') -DisableControlledDiscovery -CompactOutput | Out-Null
        } catch {
            $explicitBlocked = $_.Exception.Message -like 'COPYRIGHT_EXCLUDED:*'
        }
        Assert-True $explicitBlocked 'explicitly requested excluded input must fail closed'
    } finally {
        Remove-Item -LiteralPath $explicitManifest -Force -ErrorAction SilentlyContinue
    }
} finally {
    if (Test-Path -LiteralPath $tempRoot) { Remove-Item -LiteralPath $tempRoot -Recurse -Force }
}

[pscustomobject]@{ status='PASS'; catalog_id=[string]$catalog.catalog_id; title_count=$catalog.titles.Count; tests=9 }
