# Переносимый комплект без настроек, логов и базы. PostgreSQL можно добавить как пустой образ.
param([switch]$IncludePostgres)
$ErrorActionPreference = 'Stop'
Push-Location $PSScriptRoot
try {
    $cfg = docker compose config --format json | ConvertFrom-Json
    if ($LASTEXITCODE -or !$cfg.services) { throw 'Проверьте .env и конфигурацию Compose' }
    $images = @($cfg.services.server.image, $cfg.services.client.image)
    if ($IncludePostgres) { $images += $cfg.services.db.image }
    foreach ($image in $images) {
        docker image inspect --format '{{.Id}}' $image
        if ($LASTEXITCODE) { throw "Образ $image отсутствует локально" }
    }
    $dir = Join-Path $PSScriptRoot ('build/service-desk-' + (Get-Date -Format yyyyMMdd-HHmmss))
    New-Item -ItemType Directory -Path $dir | Out-Null
    docker image save -o "$dir/images.tar" @images
    if ($LASTEXITCODE) { throw 'Ошибка выгрузки образов' }
    New-Item -ItemType Directory -Path "$dir/db" | Out-Null
    Copy-Item -LiteralPath 'init.ps1','seed.ps1','README.md' -Destination $dir
    Copy-Item -LiteralPath 'db/10-restore.sh' -Destination "$dir/db"
    New-Item -ItemType Directory -Path "$dir/update" | Out-Null
    Copy-Item -LiteralPath 'update/Update.ps1','update/Schedule.ps1','update/ENABLE.cmd','update/DISABLE.cmd','update/README.txt' -Destination "$dir/update"
    # В переносимом Compose закрепляем выбранные теги, не копируем .env со значениями паролей.
    $compose = [IO.File]::ReadAllText("$PSScriptRoot/docker-compose.yml")
    $compose = $compose.Replace('${SD_IMAGES:-service-desk}-server:${SD_VERSION:-local}', $images[0])
    $compose = $compose.Replace('${SD_IMAGES:-service-desk}-client:${SD_VERSION:-local}', $images[1])
    [IO.File]::WriteAllText("$dir/docker-compose.yml",$compose,[Text.UTF8Encoding]::new($false))
    Write-Host "Комплект для переноса: $dir"
} finally { Pop-Location }
