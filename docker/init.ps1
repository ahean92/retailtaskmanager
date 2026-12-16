# Генерируем локальный пароль один раз, включая установку из архива.
$ErrorActionPreference = 'Stop'
$envFile = Join-Path $PSScriptRoot '.env'
if (!(Test-Path -LiteralPath $envFile) -and !$env:SD_DB_PASSWORD) {
    $bytes = New-Object byte[] 32
    $rng = [Security.Cryptography.RandomNumberGenerator]::Create()
    try { $rng.GetBytes($bytes) } finally { $rng.Dispose() }
    $line = 'SD_DB_PASSWORD=' + [BitConverter]::ToString($bytes).Replace('-', '')
    New-Item -Path $envFile -ItemType File -Value ($line + [Environment]::NewLine) | Out-Null
    Write-Host 'Создан локальный docker/.env. Сохраните его вместе с настройками стенда.'
}
