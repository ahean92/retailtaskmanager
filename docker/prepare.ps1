# Только сборочные файлы. Никаких обращений к PostgreSQL, локальным настройкам или target/classes.
param(
    [string]$LsfusionHome = 'C:\Program Files\lsFusion 6',
    [string]$Javac = 'javac',
    [switch]$Build
)
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot -Parent
$src = Join-Path $root 'src/main'
$stage = Join-Path $PSScriptRoot 'build/sd62'
$classes = Join-Path $stage 'classes'
$jar = Join-Path $LsfusionHome 'Server/server.jar'
$war = Join-Path $LsfusionHome 'Client/webapps/62.war'
$null = Get-Command $Javac -ErrorAction Stop
foreach ($file in $jar, $war, "$src/lsfusion/StoreTaskServiceDesk.lsf", "$src/lsfusion/storeTasks/StoreTaskBoardLib.lsf") {
    if (!(Test-Path -LiteralPath $file -PathType Leaf)) { throw "Не найден $file" }
}

# Не затрагиваем сборку старого стенда в docker/build и не переносим удалённые модули.
foreach ($path in (Join-Path $PSScriptRoot 'build'), $stage, $classes) {
    if ((Test-Path -LiteralPath $path) -and ((Get-Item -LiteralPath $path -Force).Attributes -band [IO.FileAttributes]::ReparsePoint)) {
        throw "В каталоге сборки обнаружена ссылка: $path"
    }
}
New-Item -ItemType Directory -Force -Path $stage | Out-Null
if (Test-Path -LiteralPath $classes) {
    $actual = (Resolve-Path -LiteralPath $classes).ProviderPath
    $expected = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot 'build/sd62/classes'))
    if ($actual -ne $expected -or !(Test-Path -LiteralPath "$stage/.generated")) {
        throw "Неизвестный каталог сборки $actual"
    }
    Remove-Item -LiteralPath $actual -Recurse -Force
}
New-Item -Path "$stage/.generated" -ItemType File -Force | Out-Null
New-Item -Path $classes -ItemType Directory | Out-Null
Copy-Item -LiteralPath $jar -Destination "$stage/server.jar" -Force
Copy-Item -LiteralPath $war -Destination "$stage/62.war" -Force
foreach ($dir in 'lsfusion','resources') {
    Copy-Item -Path "$src/$dir/*" -Destination $classes -Recurse
}
$javaFiles = @(Get-ChildItem -LiteralPath "$src/java" -Recurse -Filter '*.java' -File | ForEach-Object { $_.FullName })
& $Javac --release 11 -proc:none -encoding UTF-8 -cp "$stage/server.jar" -d $classes @javaFiles
if ($LASTEXITCODE) { throw 'Ошибка компиляции Java' }
$count = @(Get-ChildItem -LiteralPath $classes -Recurse -Filter '*.lsf').Count
Write-Host "Подготовлен StoreTaskServiceDesk, модулей lsFusion: $count"

& "$PSScriptRoot/init.ps1"
Push-Location $PSScriptRoot
try {
    $compose = @('compose','-f','docker-compose.yml','-f','docker-compose.build.yml')
    & docker @compose config --quiet
    if ($LASTEXITCODE) { throw 'Ошибка конфигурации Docker Compose' }
    if ($Build) {
        & docker @compose build server client
        if ($LASTEXITCODE) { throw 'Не удалось собрать образы приложения' }
        Write-Host 'Образы сервера и веб-клиента собраны. База не запускалась.'
    }
} finally { Pop-Location }
