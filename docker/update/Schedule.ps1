param([switch]$Remove)
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot -Parent
$scriptFile = Join-Path $PSScriptRoot 'Update.ps1'
if (!(Test-Path -LiteralPath "$root/docker-compose.yml") -or !(Test-Path -LiteralPath "$root/.env")) {
    throw 'Сначала запустите стенд и поместите папку update рядом с docker-compose.yml.'
}
$hash = [Security.Cryptography.SHA256]::Create()
try { $suffix = [BitConverter]::ToString($hash.ComputeHash([Text.Encoding]::UTF8.GetBytes($root.ToLowerInvariant()))).Replace('-','').Substring(0,12) }
finally { $hash.Dispose() }
$name = "ServiceDesk-Update-$suffix"
if ($Remove) {
    Unregister-ScheduledTask -TaskName $name -Confirm:$false
    Write-Host "Расписание $name удалено."
    exit 0
}
$exe = Join-Path $PSHOME 'powershell.exe'
if (!(Test-Path -LiteralPath $exe)) { $exe = (Get-Command powershell.exe).Source }
& $exe -NoProfile -ExecutionPolicy Bypass -File $scriptFile -CheckOnly
if ($LASTEXITCODE) { throw 'Проверка обновлений не прошла. Проверьте доступ к ghcr.io и журнал .sd-update\update.log.' }
$action = New-ScheduledTaskAction -Execute $exe -WorkingDirectory $root -Argument ('-NoProfile -NonInteractive -WindowStyle Hidden -ExecutionPolicy Bypass -File "' + $scriptFile + '"')
$trigger = New-ScheduledTaskTrigger -Once -At (Get-Date).AddMinutes(1) -RepetitionInterval (New-TimeSpan -Minutes 15)
$settings = New-ScheduledTaskSettingsSet -MultipleInstances IgnoreNew -StartWhenAvailable -ExecutionTimeLimit (New-TimeSpan -Hours 1)
$principal = New-ScheduledTaskPrincipal -UserId ([Security.Principal.WindowsIdentity]::GetCurrent().Name) -LogonType Interactive -RunLevel Limited
Register-ScheduledTask -TaskName $name -Action $action -Trigger $trigger -Settings $settings -Principal $principal -Force | Out-Null
Write-Host "Включено задание $name. Первая проверка через минуту, затем каждые 15 минут."
