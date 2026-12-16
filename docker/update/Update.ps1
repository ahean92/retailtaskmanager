param([switch]$CheckOnly)
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot -Parent
$state = Join-Path $root '.sd-update'
$compose = Join-Path $root 'docker-compose.yml'
$envFile = Join-Path $root '.env'
$registry = 'ghcr.io/ahean92/retailtaskmanager/service-desk'
$source = 'https://github.com/ahean92/retailtaskmanager'
$pending = Join-Path $state 'pending.txt'

function Write-UpdateLog([string]$message) {
    $line = "$(Get-Date -Format s) $message"
    Write-Host $line
    Add-Content -LiteralPath "$state/update.log" -Encoding UTF8 -Value $line
}
function Invoke-Engine {
    & docker @args
    if ($LASTEXITCODE) { throw "Ошибка Docker ($($args[0]) $($args[1])), код $LASTEXITCODE" }
}
function Get-ReleaseImage([string]$ref) {
    Invoke-Engine pull --quiet $ref | Out-Host
    $info = Invoke-Engine image inspect --format '{{json .Config.Labels}}' $ref | ConvertFrom-Json
    if ($info.'org.opencontainers.image.source' -cne $source -or
        $info.'org.opencontainers.image.version' -notmatch '^build-[0-9]+-[0-9]+$' -or
        $info.'org.opencontainers.image.revision' -cnotmatch '^[a-f0-9]{40}$') { throw "Неожиданные метки у $ref" }
    return [pscustomobject]@{
        Version=$info.'org.opencontainers.image.version'
        Revision=$info.'org.opencontainers.image.revision'
        Id=(Invoke-Engine image inspect --format '{{.Id}}' $ref)
    }
}
function Save-Database([string]$dir) {
    $remote = '/tmp/sd-' + [guid]::NewGuid().ToString('N') + '.dump'
    $file = Join-Path $dir 'servicedesk.dump'
    try {
        Invoke-Engine compose exec -T db pg_dump -U postgres -d servicedesk -Fc --no-owner --no-acl -f $remote
        Invoke-Engine compose exec -T db pg_restore --no-owner --no-acl --file=/dev/null $remote
        $checksum = Invoke-Engine compose exec -T db sha256sum $remote
        Invoke-Engine compose cp "db:$remote" $file
        if ((Get-FileHash -LiteralPath $file).Hash -ne ($checksum -split '\s+')[0]) { throw 'Копия базы повреждена.' }
    } finally {
        Invoke-Engine compose exec -T db rm -f -- $remote
    }
}
function Get-Deployment {
    $cfg = Invoke-Engine compose config --format json | ConvertFrom-Json
    if ($cfg.name -notin 'sd-demo-20261216','service-desk' -or
        $cfg.services.server.environment.DB_SERVER -ne 'db:5432' -or
        $cfg.services.server.environment.DB_NAME -ne 'servicedesk' -or
        $cfg.services.db.environment.POSTGRES_DB -ne 'servicedesk' -or
        $cfg.services.db.image -ne 'postgres:18' -or
        $cfg.volumes.'db-data'.name -ne ($cfg.name + '_db-data')) { throw 'Неизвестный проект или база.' }
    return $cfg
}

function Update-Stand {
    if (Test-Path -LiteralPath $pending) { throw "Предыдущее обновление не завершено. Проверьте $pending" }
    $cfg = Get-Deployment
    $running = @(Invoke-Engine compose ps --status running --services)
    foreach ($service in 'db','server','client') {
        if ($service -notin $running) {
            if ($CheckOnly) { throw "Сначала запустите стенд. Сервис $service остановлен." }
            Write-UpdateLog "Сервис $service остановлен. Пропускаю."
            return
        }
    }
    $dbId = Invoke-Engine compose ps -q db
    $mounts = Invoke-Engine inspect --format '{{json .Mounts}}' $dbId | ConvertFrom-Json
    if (!($mounts | Where-Object { $_.Destination -eq '/var/lib/postgresql' -and $_.Name -eq $cfg.volumes.'db-data'.name })) {
        throw 'Том запущенной базы не совпадает с проектом.'
    }
    $channel = Get-ReleaseImage "$registry-server:service-desk"
    $version = $channel.Version
    $serverRef = "$registry-server:$version"
    $clientRef = "$registry-client:$version"
    if ($cfg.services.server.image -eq $serverRef -and $cfg.services.client.image -eq $clientRef) {
        Write-UpdateLog "Уже установлена $version."
        return
    }
    $client = Get-ReleaseImage $clientRef
    $server = Get-ReleaseImage $serverRef
    if (!$server.Id -or $server.Id -ne $channel.Id -or $client.Version -ne $version -or
        $client.Revision -ne $channel.Revision) { throw 'Образы из разных сборок.' }
    Write-UpdateLog "Доступна $version, коммит $($channel.Revision)."
    if ($CheckOnly) { return }

    # Для архива меняются две строки image. В рабочей копии используются параметры .env.
    $yaml = [IO.File]::ReadAllText($compose)
    if ($yaml.Contains('SD_IMAGES:-service-desk')) {
        $target = $envFile
        $next = [IO.File]::ReadAllText($target) -replace '(?m)^SD_(IMAGES|VERSION)=[^\r\n]*\r?\n?', ''
        $next = $next.TrimEnd() + [Environment]::NewLine + "SD_IMAGES=$registry" + [Environment]::NewLine + "SD_VERSION=$version" + [Environment]::NewLine
    } else {
        $target = $compose
        $next = $yaml
        foreach ($role in 'server','client') {
            $line = 'image: ' + $cfg.services.$role.image
            if (!$next.Contains($line)) { throw "Не найдена строка image для $role" }
            $next = $next.Replace($line, "image: $registry-$role" + ":$version")
        }
    }
    $running = @(Invoke-Engine compose ps --status running --services)
    if ('server' -notin $running -or 'client' -notin $running -or (Invoke-Engine compose ps -q db) -ne $dbId) {
        throw 'Состояние стенда изменилось при загрузке. Обновление отложено.'
    }
    $dir = Join-Path $state ((Get-Date -Format 'yyyyMMdd-HHmmss') + '-' + $version)
    New-Item -Path $dir -ItemType Directory | Out-Null
    $candidate = Join-Path $dir 'candidate'
    $previous = Join-Path $dir 'previous'
    [IO.File]::WriteAllText($candidate,$next,[Text.UTF8Encoding]::new($false))
    Set-Content -LiteralPath $pending -Encoding UTF8 -Value @($dir,$target,$cfg.services.server.image,$cfg.services.client.image)
    Write-UpdateLog "Останавливаю приложение. Копия базы в $dir"
    try {
        Invoke-Engine compose stop client server
        Save-Database $dir
        [IO.File]::Replace($candidate,$target,$previous)
        $new = Get-Deployment
        if ($new.services.server.image -ne $serverRef -or $new.services.client.image -ne $clientRef -or
            $new.name -ne $cfg.name) { throw 'Не удалось переключить версию Compose.' }
    } catch {
        if (Test-Path -LiteralPath $previous) { [IO.File]::Replace($previous,$target,$candidate) }
        Invoke-Engine compose start server client
        Remove-Item -LiteralPath $pending
        throw
    }
    # После начала миграции возврат старого сервера к изменённой схеме может повредить данные.
    Invoke-Engine compose up -d --wait --wait-timeout 1200 --no-build --pull never --no-deps --force-recreate server
    Invoke-Engine compose up -d --wait --wait-timeout 300 --no-build --pull never --no-deps --force-recreate client
    $port = [int]$new.services.client.ports[0].published
    $page = Invoke-WebRequest -UseBasicParsing -Uri "http://127.0.0.1:$port/" -TimeoutSec 60
    if ($page.StatusCode -ne 200 -or $page.Content -notmatch 'password') { throw 'Проверка формы входа не прошла.' }
    Remove-Item -LiteralPath $pending
    Write-UpdateLog "Установлена $version. Форма входа доступна на порту $port."
}

if (!(Test-Path -LiteralPath $compose) -or !(Test-Path -LiteralPath $envFile)) {
    throw 'Распакуйте папку update рядом с docker-compose.yml уже установленного стенда.'
}
New-Item -ItemType Directory -Force -Path $state | Out-Null
$lock = [IO.File]::Open("$state/update.lock",'OpenOrCreate','ReadWrite','None')
Push-Location $root
try {
    $env:COMPOSE_FILE = $compose
    $env:COMPOSE_PROJECT_NAME = $null
    $env:SD_IMAGES = $null
    $env:SD_VERSION = $null
    $env:SD_DB_PASSWORD = $null
    $env:SD_WEB_PORT = $null
    Update-Stand
} catch {
    Write-UpdateLog "Ошибка. $($_.Exception.Message)"
    throw
} finally {
    Pop-Location
    $lock.Dispose()
}
