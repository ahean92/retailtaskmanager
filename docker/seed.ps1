# Однократный импорт доверенного архива pg_dump -Fc. Не запускает приложение.
param([Parameter(Mandatory=$true)][string]$Dump)
$ErrorActionPreference = 'Stop'
$file = Get-Item -LiteralPath $Dump -ErrorAction Stop
$stream = [IO.File]::OpenRead($file.FullName)
try {
    $header = New-Object byte[] 5
    if ($stream.Read($header,0,5) -ne 5 -or [Text.Encoding]::ASCII.GetString($header) -ne 'PGDMP') {
        throw 'Ожидается архив PostgreSQL в формате pg_dump -Fc'
    }
} finally { $stream.Dispose() }

& "$PSScriptRoot/init.ps1"
Push-Location $PSScriptRoot
try {
    $active = docker compose ps --status running --services server client
    if ($LASTEXITCODE) { throw 'Не удалось проверить контейнеры' }
    if ($active) { throw 'Импорт разрешён до первого запуска приложения в пустую базу.' }
    docker compose up -d --wait --wait-timeout 180 db
    if ($LASTEXITCODE) { throw 'PostgreSQL не готов' }
    $remote = '/tmp/sd-' + [guid]::NewGuid().ToString('N') + '.dump'
    docker compose cp ./db/10-restore.sh db:/tmp/sd-restore.sh
    if ($LASTEXITCODE) { throw 'Не удалось скопировать скрипт импорта' }
    docker compose cp $file.FullName "db:$remote"
    if ($LASTEXITCODE) { throw 'Не удалось скопировать архив' }
    docker compose exec -T db bash /tmp/sd-restore.sh $remote
    if ($LASTEXITCODE) { throw 'Ошибка восстановления. Приложение не запускалось.' }
    Write-Host 'База восстановлена. Теперь выполните docker compose up -d в папке docker.'
} finally { Pop-Location }
