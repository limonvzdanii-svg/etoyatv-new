$ErrorActionPreference = 'Stop'

$streamPath = [Environment]::GetEnvironmentVariable('MTX_PATH')
$internalSecret = [Environment]::GetEnvironmentVariable('RTMP_API_PASS')

if ([string]::IsNullOrWhiteSpace($streamPath) -or [string]::IsNullOrWhiteSpace($internalSecret)) {
    exit 0
}

$payload = @{
    path = $streamPath
    ip   = '127.0.0.1'
} | ConvertTo-Json -Compress

try {
    $request = @{
        Method      = 'Post'
        Uri         = 'http://127.0.0.1:3001/api/internal/rtmp/mediamtx_unpublish'
        Headers     = @{ 'X-RTMP-Internal' = $internalSecret }
        ContentType = 'application/json'
        Body        = $payload
        TimeoutSec  = 5
    }
    Invoke-RestMethod @request | Out-Null
} catch {
    Write-Warning ("EtoYaTV unpublish notification failed for '{0}': {1}" -f $streamPath, $_.Exception.Message)
}
