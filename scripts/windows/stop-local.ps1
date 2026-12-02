[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
$stateRoot = Join-Path $env:LOCALAPPDATA 'EtoYaTV'
$stateFile = Join-Path $stateRoot 'windows-processes.json'

if (-not (Test-Path -LiteralPath $stateFile)) {
    Write-Host 'No saved EtoYaTV process list was found.'
    exit 0
}

$state = Get-Content -LiteralPath $stateFile -Raw | ConvertFrom-Json
$processes = @($state.processes)
[array]::Reverse($processes)

foreach ($item in $processes) {
    $processId = [int]$item.id
    if (Get-Process -Id $processId -ErrorAction SilentlyContinue) {
        Write-Host ("Stopping {0} (PID {1})..." -f $item.name, $processId)
        & taskkill.exe /PID $processId /T /F 2>$null | Out-Null
    }
}

Remove-Item -LiteralPath $stateFile -Force -ErrorAction SilentlyContinue
Write-Host 'EtoYaTV local processes stopped.'
