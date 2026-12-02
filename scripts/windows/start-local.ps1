[CmdletBinding()]
param(
    [string]$MediaMtxPath,
    [switch]$SkipInstall
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$repoRoot = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..'))
$webDir = Join-Path $repoRoot 'web'
$workerDir = Join-Path $repoRoot 'rtmp\worker'
$rtmpDir = Join-Path $repoRoot 'rtmp'
$mediaRoot = Join-Path $repoRoot 'samples\media'
$stateRoot = Join-Path $env:LOCALAPPDATA 'EtoYaTV'
$stateFile = Join-Path $stateRoot 'windows-processes.json'
$started = @()

function Read-DotEnv {
    param([Parameter(Mandatory = $true)][string]$Path)

    $values = @{}
    foreach ($rawLine in Get-Content -LiteralPath $Path) {
        $line = $rawLine.Trim()
        if (-not $line -or $line.StartsWith('#')) { continue }

        if ($line -match '^(?:export\s+)?([A-Za-z_][A-Za-z0-9_]*)\s*=\s*(.*)$') {
            $key = $Matches[1]
            $value = $Matches[2].Trim()
            if ($value.Length -ge 2) {
                if (($value.StartsWith('"') -and $value.EndsWith('"')) -or
                    ($value.StartsWith("'") -and $value.EndsWith("'"))) {
                    $value = $value.Substring(1, $value.Length - 2)
                }
            }
            $values[$key] = $value
        }
    }
    return $values
}

function Set-ProcessEnvironment {
    param([hashtable]$Values)

    foreach ($entry in $Values.GetEnumerator()) {
        [Environment]::SetEnvironmentVariable($entry.Key, [string]$entry.Value, 'Process')
    }
}

function Test-TcpPort {
    param([int]$Port)

    $client = New-Object System.Net.Sockets.TcpClient
    try {
        $async = $client.BeginConnect('127.0.0.1', $Port, $null, $null)
        if (-not $async.AsyncWaitHandle.WaitOne(400)) { return $false }
        $client.EndConnect($async)
        return $true
    } catch {
        return $false
    } finally {
        $client.Close()
    }
}

function Wait-TcpPort {
    param(
        [int]$Port,
        [int]$TimeoutSeconds = 20,
        [System.Diagnostics.Process]$Process
    )

    $deadline = (Get-Date).AddSeconds($TimeoutSeconds)
    while ((Get-Date) -lt $deadline) {
        if (Test-TcpPort -Port $Port) { return }
        if ($Process -and -not (Get-Process -Id $Process.Id -ErrorAction SilentlyContinue)) {
            throw ("Process '{0}' exited before port {1} became available." -f $Process.ProcessName, $Port)
        }
        Start-Sleep -Milliseconds 500
    }
    throw "Port $Port did not start listening within $TimeoutSeconds seconds."
}

function Wait-Http {
    param(
        [string]$Uri,
        [int]$TimeoutSeconds = 60,
        [System.Diagnostics.Process]$Process
    )

    $deadline = (Get-Date).AddSeconds($TimeoutSeconds)
    while ((Get-Date) -lt $deadline) {
        try {
            $response = Invoke-WebRequest -UseBasicParsing -Uri $Uri -TimeoutSec 3
            if ($response.StatusCode -ge 200 -and $response.StatusCode -lt 500) { return }
        } catch {
            # The app can take time to complete migrations and bind its port.
        }

        if ($Process -and -not (Get-Process -Id $Process.Id -ErrorAction SilentlyContinue)) {
            throw "A service process exited before its HTTP endpoint became available: $Uri"
        }
        Start-Sleep -Seconds 2
    }
    throw "HTTP endpoint did not respond: $Uri"
}

function ConvertTo-YamlQuotedString {
    param([string]$Value)

    $escaped = $Value.Replace('\', '\\').Replace('"', '\"')
    $escaped = $escaped.Replace([string][char]13, '').Replace([string][char]10, '\n')
    return '"' + $escaped + '"'
}

function Stop-StartedProcesses {
    $items = @($started)
    [array]::Reverse($items)
    foreach ($item in $items) {
        if (Get-Process -Id $item.id -ErrorAction SilentlyContinue) {
            & taskkill.exe /PID $item.id /T /F 2>$null | Out-Null
        }
    }
}

try {
    $webEnvPath = Join-Path $webDir '.env'
    $rtmpEnvPath = Join-Path $rtmpDir '.env'

    foreach ($item in @(
        @{ Path = $webEnvPath; Example = (Join-Path $webDir '.env.example') },
        @{ Path = $rtmpEnvPath; Example = (Join-Path $rtmpDir '.env.example') }
    )) {
        if (-not (Test-Path -LiteralPath $item.Path)) {
            Copy-Item -LiteralPath $item.Example -Destination $item.Path
            throw ("Created {0}. Edit its database credentials and secrets, then run this script again." -f $item.Path)
        }
    }

    $webEnv = Read-DotEnv -Path $webEnvPath
    $rtmpEnv = Read-DotEnv -Path $rtmpEnvPath

    foreach ($key in @('DB_USER', 'DB_PASSWORD', 'DB_NAME', 'SESSION_SECRET', 'RTMP_API_USER', 'RTMP_API_PASS')) {
        if (-not $webEnv.ContainsKey($key) -or [string]::IsNullOrWhiteSpace([string]$webEnv[$key])) {
            throw "web/.env is missing required value: $key"
        }
    }
    foreach ($key in @('DB_USER', 'DB_PASSWORD', 'DB_NAME', 'RTMP_API_USER', 'RTMP_API_PASS')) {
        if (-not $rtmpEnv.ContainsKey($key) -or [string]::IsNullOrWhiteSpace([string]$rtmpEnv[$key])) {
            throw "rtmp/.env is missing required value: $key"
        }
    }

    foreach ($key in @('DB_USER', 'DB_PASSWORD', 'DB_NAME', 'RTMP_API_USER', 'RTMP_API_PASS')) {
        if ([string]$webEnv[$key] -ne [string]$rtmpEnv[$key]) {
            throw "$key must match in web/.env and rtmp/.env."
        }
    }
    foreach ($key in @('DB_PASSWORD', 'RTMP_API_USER', 'RTMP_API_PASS')) {
        if ([string]$webEnv[$key] -eq 'change_me') {
            throw "Replace the default $key value before starting EtoYaTV."
        }
    }
    if ([string]$webEnv.SESSION_SECRET -eq 'change_me' -or ([string]$webEnv.SESSION_SECRET).Length -lt 32) {
        throw 'SESSION_SECRET in web/.env must be a unique value of at least 32 characters.'
    }

    if (-not $rtmpEnv.ContainsKey('HLS_CDN_SECRET') -or
        [string]::IsNullOrWhiteSpace([string]$rtmpEnv.HLS_CDN_SECRET) -or
        [string]$rtmpEnv.HLS_CDN_SECRET -eq 'change_me') {
        $secretBytes = New-Object byte[] 32
        [System.Security.Cryptography.RandomNumberGenerator]::Create().GetBytes($secretBytes)
        $rtmpEnv.HLS_CDN_SECRET = [BitConverter]::ToString($secretBytes).Replace('-', '').ToLowerInvariant()
    }

    $nodeCommand = Get-Command node -ErrorAction Stop
    $npmCommand = Get-Command npm -ErrorAction Stop
    $nodeVersion = (& $nodeCommand.Source --version).Trim()
    $nodeMajor = [int](($nodeVersion -replace '^v', '').Split('.')[0])
    if ($nodeMajor -lt 18) { throw "Node.js 18 or newer is required. Found $nodeVersion." }

    if (-not $MediaMtxPath) {
        $mediaMtxCommand = Get-Command mediamtx.exe -ErrorAction SilentlyContinue
        if ($mediaMtxCommand) { $MediaMtxPath = $mediaMtxCommand.Source }
    }
    if (-not $MediaMtxPath -or -not (Test-Path -LiteralPath $MediaMtxPath -PathType Leaf)) {
        throw 'MediaMTX executable not found. Pass -MediaMtxPath "D:\path\mediamtx.exe" or add mediamtx.exe to PATH.'
    }
    $MediaMtxPath = [System.IO.Path]::GetFullPath($MediaMtxPath)

    $ffmpegCommand = Get-Command ffmpeg.exe -ErrorAction SilentlyContinue
    $ffprobeCommand = Get-Command ffprobe.exe -ErrorAction SilentlyContinue
    if (-not $ffmpegCommand -or -not $ffprobeCommand) {
        throw 'FFmpeg and ffprobe must both be installed and available in PATH.'
    }

    if (-not (Test-TcpPort -Port 3306)) {
        throw 'MySQL is not listening on 127.0.0.1:3306. Start the MySQL 8 Windows service and retry.'
    }

    # Separate streaming ports avoid collisions with another local MediaMTX instance.
    $ports = @(3001, 3002, 1936, 8001, 8890, 8190, 9998)
    foreach ($port in $ports) {
        if (Test-TcpPort -Port $port) {
            throw "Port $port is already in use. Stop the conflicting service or change the local port configuration."
        }
    }

    if (-not $SkipInstall) {
        foreach ($directory in @($webDir, (Join-Path $webDir 'admin'), $workerDir)) {
            Write-Host "Installing Node dependencies in $directory"
            & $npmCommand.Source install --no-audit --no-fund --prefix $directory
            if ($LASTEXITCODE -ne 0) { throw "npm install failed in $directory." }
        }
    }

    New-Item -ItemType Directory -Force -Path $mediaRoot | Out-Null
    foreach ($relative in @(
        'images\avatars', 'images\design', 'uploads\records', 'uploads\hls',
        'uploads\ads', 'tvsnapshots', 'js', 'private\exports', 'private\transfers'
    )) {
        New-Item -ItemType Directory -Force -Path (Join-Path $mediaRoot $relative) | Out-Null
    }

    $webEnv.DB_HOST = '127.0.0.1'
    $webEnv.TYPE = 'local'
    $webEnv.PORT = '3001'
    $webEnv.MEDIA_STORAGE_PATH = $mediaRoot
    $webEnv.APP_URL = 'http://localhost:3001'
    $webEnv.ADMIN_URL = 'http://localhost:3002'
    $webEnv.RTMP_API_URL = 'http://127.0.0.1:9998'
    $webEnv.RTMP_API_PORT = '9998'
    $webEnv.RTMP_SERVER_IP = '127.0.0.1'
    $webEnv.RTMP_STREAM_URL = 'http://127.0.0.1:8001/live'
    $webEnv.RTMP_LOCAL_STREAM_URL = 'http://127.0.0.1:8001/live'
    $webEnv.RTMP_INGEST_URL = 'rtmp://127.0.0.1:1936/live'

    $rtmpEnv.DB_HOST = '127.0.0.1'
    $rtmpEnv.MEDIA_STORAGE_PATH = $mediaRoot
    $rtmpEnv.AUTH_WEB_IP = '127.0.0.1'
    $rtmpEnv.WEB_SERVER_IP = '127.0.0.1'
    $rtmpEnv.FFMPEG_PATH = $ffmpegCommand.Source
    if ($rtmpEnv.ContainsKey('DB_ALLOW_PUBLIC_KEY_RETRIEVAL')) {
        $webEnv.DB_ALLOW_PUBLIC_KEY_RETRIEVAL = [string]$rtmpEnv.DB_ALLOW_PUBLIC_KEY_RETRIEVAL
    }

    # Verify the exact database credentials before launching server processes.
    Set-ProcessEnvironment -Values $webEnv
    if ($rtmpEnv.ContainsKey('DB_ALLOW_PUBLIC_KEY_RETRIEVAL')) {
        $env:DB_ALLOW_PUBLIC_KEY_RETRIEVAL = [string]$rtmpEnv.DB_ALLOW_PUBLIC_KEY_RETRIEVAL
    }
    $dbProbe = @'
const mysql = require("./web/node_modules/mysql2/promise");
(async () => {
  const connection = await mysql.createConnection({
    host: process.env.DB_HOST,
    user: process.env.DB_USER,
    password: process.env.DB_PASSWORD,
    database: process.env.DB_NAME,
    allowPublicKeyRetrieval: /^(1|true|yes)$/i.test(process.env.DB_ALLOW_PUBLIC_KEY_RETRIEVAL || "")
  });
  await connection.query("SELECT 1");
  await connection.end();
  console.log("MySQL connection OK.");
})().catch((error) => {
  console.error("MySQL connection failed:", error.message);
  process.exit(1);
});
'@
    & $nodeCommand.Source -e $dbProbe
    if ($LASTEXITCODE -ne 0) { throw 'Could not connect to MySQL with web/.env credentials.' }

    $templatePath = Join-Path $rtmpDir 'mediamtx.yml'
    $configuration = Get-Content -LiteralPath $templatePath -Raw
    $configuration = $configuration.Replace('apiAddress: :9997', 'apiAddress: :9998')
    $configuration = $configuration.Replace('rtmpAddress: :1935', 'rtmpAddress: :1936')
    $configuration = $configuration.Replace('hlsAddress: :8000', 'hlsAddress: :8001')
    $configuration = $configuration.Replace('webrtcAddress: :8889', 'webrtcAddress: :8890')
    $configuration = $configuration.Replace('webrtcLocalUDPAddress: :8189', 'webrtcLocalUDPAddress: :8190')
    $configuration = $configuration.Replace('webrtcLocalTCPAddress: :8189', 'webrtcLocalTCPAddress: :8190')
    $configuration = $configuration.Replace('- kctv.localhost', '- 127.0.0.1')

    $encodedSecret = [Uri]::EscapeDataString([string]$rtmpEnv.RTMP_API_PASS)
    $authUrl = "http://127.0.0.1:3001/api/internal/rtmp/mediamtx_auth?internal=$encodedSecret"
    $configuration = $configuration.Replace('__AUTH_HTTP_ADDRESS__', (ConvertTo-YamlQuotedString -Value $authUrl))
    $configuration = $configuration.Replace('"__HLS_CDN_SECRET__"', (ConvertTo-YamlQuotedString -Value ([string]$rtmpEnv.HLS_CDN_SECRET)))

    $offlineHook = (Join-Path $PSScriptRoot 'mediamtx-offline.ps1').Replace('\', '/')
    $offlineCommand = 'powershell.exe -NoProfile -ExecutionPolicy Bypass -File "' + $offlineHook + '"'
    $yamlOfflineCommand = "'" + $offlineCommand.Replace("'", "''") + "'"
    $configuration = $configuration.Replace('    runOnReady: /on_ready.sh', "    runOnOffline: $yamlOfflineCommand")

    New-Item -ItemType Directory -Force -Path $stateRoot | Out-Null
    $runtimeConfig = Join-Path $stateRoot 'mediamtx.yml'
    Set-Content -LiteralPath $runtimeConfig -Value $configuration -Encoding UTF8

    Write-Host 'Validating generated MediaMTX configuration...'
    & $MediaMtxPath "--validate-conf=$runtimeConfig"
    if ($LASTEXITCODE -ne 0) { throw 'MediaMTX rejected the generated Windows configuration.' }

    # The app completes database migrations before its health endpoint responds.
    Set-ProcessEnvironment -Values $webEnv
    $env:PORT = '3001'
    $app = Start-Process -FilePath $nodeCommand.Source -ArgumentList 'app/server.js' -WorkingDirectory $webDir -PassThru
    $started += [pscustomobject]@{ name = 'Web app'; id = $app.Id }
    Wait-Http -Uri 'http://127.0.0.1:3001/api/ru-edge-status' -TimeoutSeconds 90 -Process $app

    $env:PORT = '3002'
    $admin = Start-Process -FilePath $nodeCommand.Source -ArgumentList 'admin/server.js' -WorkingDirectory $webDir -PassThru
    $started += [pscustomobject]@{ name = 'Admin panel'; id = $admin.Id }
    Wait-TcpPort -Port 3002 -TimeoutSeconds 30 -Process $admin

    Set-ProcessEnvironment -Values $rtmpEnv
    $env:FFMPEG_PATH = $ffmpegCommand.Source
    $worker = Start-Process -FilePath $nodeCommand.Source -ArgumentList 'worker.js' -WorkingDirectory $workerDir -PassThru
    $started += [pscustomobject]@{ name = 'FFmpeg worker'; id = $worker.Id }

    $quotedRuntimeConfig = '"' + $runtimeConfig + '"'
    $mediaMtx = Start-Process -FilePath $MediaMtxPath -ArgumentList $quotedRuntimeConfig -WorkingDirectory $stateRoot -PassThru
    $started += [pscustomobject]@{ name = 'MediaMTX'; id = $mediaMtx.Id }
    Wait-Http -Uri 'http://127.0.0.1:9998/v3/config/global/get' -TimeoutSeconds 30 -Process $mediaMtx

    $state = [pscustomobject]@{
        startedAt = (Get-Date).ToString('o')
        processes = $started
        runtimeConfig = $runtimeConfig
    }
    $state | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $stateFile -Encoding UTF8

    Write-Host ''
    Write-Host 'EtoYaTV local stack is running.'
    Write-Host 'Website:    http://localhost:3001'
    Write-Host 'Admin:      http://localhost:3002'
    Write-Host 'RTMP:       rtmp://127.0.0.1:1936/live'
    Write-Host 'HLS:        http://127.0.0.1:8001/live'
    Write-Host 'MediaMTX:   http://127.0.0.1:9998'
    Write-Host ''
    Write-Host 'To stop the local stack: .\scripts\windows\stop-local.ps1'
    Write-Host 'Each service is running in its own console window.'
} catch {
    Stop-StartedProcesses
    throw
}
