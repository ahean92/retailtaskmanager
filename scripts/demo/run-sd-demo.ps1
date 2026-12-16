<#
Прогон демо Service Desk на уже запущенном сервере 6.2. Сервер поднимает run-62-host.ps1 без -Seed,
на новой базе (загрузка стандартных данных у него своя):
  powershell -ExecutionPolicy Bypass -File scripts/tests/run-62-host.ps1 -DbName <новая_база> -KeepRunning
Затем:
  powershell -ExecutionPolicy Bypass -File scripts/demo/run-sd-demo.ps1 [-Base http://localhost:7681]
Порядок шагов: seed, templates, assign, team_assign, numbers (нумерация последней). Каждый шаг - один
POST в /eval/action; цепочка останавливается на первом шаге с HTTP не 200 или canceled: true.
#>
param(
    [string]$Base = 'http://localhost:7681'
)

$ErrorActionPreference = 'Stop'

$steps = @(
    'sd_demo_seed.lsf',
    'sd_demo_templates.lsf',
    'sd_demo_assign.lsf',
    'sd_demo_team_assign.lsf',
    'sd_demo_numbers.lsf'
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
