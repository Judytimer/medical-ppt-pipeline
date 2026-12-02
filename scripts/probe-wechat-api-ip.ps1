[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'

Write-Host 'WeChat API egress IP probe (credentials stay in this process only)'
$appId = (Read-Host 'Enter AppID').Trim()
if ([string]::IsNullOrWhiteSpace($appId)) {
    throw 'AppID cannot be empty.'
}

$secureSecret = Read-Host 'Enter AppSecret (input is hidden)' -AsSecureString
$secretPtr = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($secureSecret)
$client = $null
$plainSecret = $null

try {
    $plainSecret = [Runtime.InteropServices.Marshal]::PtrToStringBSTR($secretPtr)
    if ([string]::IsNullOrWhiteSpace($plainSecret)) {
        throw 'AppSecret cannot be empty.'
    }

    Add-Type -AssemblyName System.Net.Http
    $encodedAppId = [Uri]::EscapeDataString($appId)
    $encodedSecret = [Uri]::EscapeDataString($plainSecret)
    $requestUri = "https://api.weixin.qq.com/cgi-bin/token?grant_type=client_credential&appid=$encodedAppId&secret=$encodedSecret"

    $client = New-Object System.Net.Http.HttpClient
    $client.Timeout = [TimeSpan]::FromSeconds(20)
    $legacyText = $client.GetStringAsync($requestUri).GetAwaiter().GetResult()
    $legacyResult = $legacyText | ConvertFrom-Json

    if ($legacyResult.access_token) {
        Write-Host 'LEGACY_TOKEN_OK: credentials and current egress IP are accepted.'
        exit 0
    }

    $legacyCode = [string]$legacyResult.errcode
    $legacyMessage = [string]$legacyResult.errmsg
    Write-Host "LEGACY_TOKEN_FAILED: errcode=$legacyCode"
    Write-Host "LEGACY_MESSAGE: $legacyMessage"

    $stablePayload = @{
        grant_type = 'client_credential'
        appid = $appId
        secret = $plainSecret
        force_refresh = $false
    } | ConvertTo-Json -Compress
    $stableContent = [System.Net.Http.StringContent]::new(
        $stablePayload,
        [Text.Encoding]::UTF8,
        'application/json'
    )
    $stableResponse = $client.PostAsync(
        'https://api.weixin.qq.com/cgi-bin/stable_token',
        $stableContent
    ).GetAwaiter().GetResult()
    $stableText = $stableResponse.Content.ReadAsStringAsync().GetAwaiter().GetResult()
    $stableResult = $stableText | ConvertFrom-Json

    if ($stableResult.access_token) {
        Write-Host 'STABLE_TOKEN_OK: credentials and current egress IP are accepted.'
        exit 0
    }

    $stableCode = [string]$stableResult.errcode
    $stableMessage = [string]$stableResult.errmsg
    Write-Host "STABLE_TOKEN_FAILED: errcode=$stableCode"
    Write-Host "STABLE_MESSAGE: $stableMessage"

    $combinedMessage = "$legacyMessage $stableMessage"
    $ipMatch = [regex]::Match($combinedMessage, '(?<![0-9])(?:[0-9]{1,3}\.){3}[0-9]{1,3}(?![0-9])')
    if (($legacyCode -eq '40164' -or $stableCode -eq '40164') -and $ipMatch.Success) {
        Write-Host "WECHAT_OBSERVED_IP=$($ipMatch.Value)"
        Write-Host 'The configured whitelist has not been accepted for this request.'
    }
    elseif ($legacyCode -in @('40013', '40125') -or $stableCode -in @('40013', '40125')) {
        Write-Host 'The AppID or AppSecret is invalid.'
    }
    else {
        $safeMessage = $combinedMessage -replace [regex]::Escape($plainSecret), '[REDACTED]'
        Write-Host "WECHAT_MESSAGE: $safeMessage"
    }
}
catch {
    Write-Host 'TEST_FAILED: the network request failed or WeChat returned invalid JSON.'
    exit 1
}
finally {
    if ($client) {
        $client.Dispose()
    }
    if ($secretPtr -ne [IntPtr]::Zero) {
        [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($secretPtr)
    }
    $plainSecret = $null
    $secureSecret = $null
}
