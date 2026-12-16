<#
Прогон демо-базы «ИТ-поддержка» на уже запущенном сервере 6.2. Сервер поднимает run-62-host.ps1
без -Seed, на новой базе (загрузка стандартных данных у него своя):
  powershell -ExecutionPolicy Bypass -File scripts/tests/run-62-host.ps1 -DbName esbtasks_it -KeepRunning
Затем:
  powershell -ExecutionPolicy Bypass -File scripts/demo/run-it-demo.ps1 [-Base http://localhost:7681]
Порядок шагов: база (роль, пользователи, команды, проект и доски), шаблоны, объекты и правила,
задачи, нумерация (sd_demo_numbers.lsf — общий). Каждый шаг - один POST в /eval/action; цепочка
останавливается на первом шаге с HTTP не 200 или canceled: true.

Если сервер поднят обычным локальным стартом (conf/settings.properties с db.name=esbtasks_it),
укажите его http.port: -Base http://localhost:7651.
#>
param(
    [string]$Base = 'http://localhost:7681'
)

$ErrorActionPreference = 'Stop'

$steps = @(
    'it_seed_01_base.lsf',
    'it_seed_02_templates.lsf',
    'it_seed_03_objects_rules.lsf',
    'it_seed_04_tasks.lsf',
    'sd_demo_numbers.lsf',
    'it_seed_05_infra.lsf'
)

$auth = [Convert]::ToBase64String([Text.Encoding]::ASCII.GetBytes('admin:'))

function Invoke-Eval([string]$url, [byte[]]$body) {
    try {
        $r = Invoke-WebRequest -Uri "$url/eval/action" -Method Post -UseBasicParsing -TimeoutSec 900 `
            -Headers @{ Authorization = "Basic $auth" } -ContentType 'text/plain; charset=utf-8' -Body $body
        return @{ Status = [int]$r.StatusCode; Text = [Text.Encoding]::UTF8.GetString($r.RawContentStream.ToArray()) }
    } catch {
        $resp = $_.Exception.Response
        if ($null -eq $resp) { return @{ Status = 0; Text = $_.Exception.Message } }
        $sr = New-Object IO.StreamReader($resp.GetResponseStream(), [Text.Encoding]::UTF8)
        return @{ Status = [int]$resp.StatusCode; Text = $sr.ReadToEnd() }
    }
}

foreach ($step in $steps) {
    $r = Invoke-Eval $Base ([IO.File]::ReadAllBytes((Join-Path $PSScriptRoot $step)))
    if ($r.Status -ne 200 -or $r.Text -match '"canceled"\s*:\s*true') {
        Write-Host "сбой: $step - HTTP $($r.Status): $($r.Text)"
        exit 1
    }
    Write-Host "OK $step"
    Write-Host $r.Text
}
Write-Host 'итог: OK'
exit 0
