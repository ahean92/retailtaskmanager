param(
    [Parameter(Mandatory = $true)][string]$Base,
    [string]$Admin = 'admin',
    [string]$AdminPass = '',
    [ValidateRange(1, 30)][int]$Rounds = 6,
    [Parameter(Mandatory = $true)][string]$ConflictLog
)

. (Join-Path $PSScriptRoot 'api_common.ps1')
Add-Type -AssemblyName System.Drawing, System.Net.Http

$run = [guid]::NewGuid().ToString('N').Substring(0, 8)
$p = "ZZZ38293-$run"
$worker = "$p-executor"
$stranger = "$p-stranger"
$seed = @"
NEW u = CustomUser {
    login(u) <- '$worker';
    firstName(u) <- '$p';
    lastName(u) <- 'Executor';
    setSHA256Password(u, '$worker');
    mainRole[User](u) <- userRoleSID('executor');
}
NEW u = CustomUser {
    login(u) <- '$stranger';
    firstName(u) <- '$p';
    lastName(u) <- 'Stranger';
    setSHA256Password(u, '$stranger');
    mainRole[User](u) <- userRoleSID('executor');
}
NEW a = StoreTask.CheckAsset {
    StoreTask.assetId(a) <- '$p';
    StoreTask.assetName(a) <- '$p';
    NEW t = StoreTask.Task {
        StoreTask.id(t) <- '$p-S';
        StoreTask.name(t) <- '$p';
        StoreTask.type(t) <- StoreTask.taskType('issue');
        StoreTask.checkObject(t) <- a;
        StoreTask.assignedTo(t) <- (GROUP MAX CustomUser u IF login(u) = '$worker');
        StoreTask.acceptancePolicy(t) <- StoreTask.AcceptancePolicy.notRequired;
    }
    NEW tpl = StoreTask.Template {
        StoreTask.code(tpl) <- '$p';
        StoreTask.name(tpl) <- '$p';
        NEW s = StoreTask.Section {
            StoreTask.template(s) <- tpl;
            StoreTask.name(s) <- '$p';
            NEW f = StoreTask.Field {
                StoreTask.section(f) <- s;
                StoreTask.code(f) <- 'photo';
                StoreTask.name(f) <- '$p';
                StoreTask.type(f) <- StoreTask.FieldType.photo;
            }
            NEW f = StoreTask.Field {
                StoreTask.section(f) <- s;
                StoreTask.code(f) <- 'otherPhoto';
                StoreTask.name(f) <- '$p-other';
                StoreTask.type(f) <- StoreTask.FieldType.photo;
            }
        }
        NEW t = StoreTask.Task {
            StoreTask.id(t) <- '$p-F';
            StoreTask.name(t) <- '$p';
            StoreTask.type(t) <- StoreTask.taskType('checklist');
            StoreTask.checkObject(t) <- a;
            StoreTask.template(t) <- tpl;
            StoreTask.assignedTo(t) <- (GROUP MAX CustomUser u IF login(u) = '$worker');
            StoreTask.acceptancePolicy(t) <- StoreTask.AcceptancePolicy.notRequired;
        }
    }
}
APPLY;
EXPORT JSON FROM canceled = System.canceled(), msg = System.applyMessage();
"@

function Remove-Fixture([string]$class, [string]$scope) {
    $result = Eval @"
DELETE $class x WHERE $scope;
APPLY;
IF System.canceled() THEN {
    EXPORT JSON FROM canceled = TRUE, msg = System.applyMessage();
    RETURN;
}
EXPORT JSON FROM remaining = (OVERRIDE (GROUP SUM 1 IF $class x IS $class AND ($scope)), 0);
"@
    if ($result.canceled) { throw "${class}: $($result.msg)" }
    if ($result.remaining -ne 0) { throw "${class}: остаток $($result.remaining) вместо 0" }
}

function Clear-Fixtures {
    foreach ($id in "$p-S", "$p-F") {
        $byTask = "StoreTask.id(StoreTask.task(x)) = '$id'"
        Remove-Fixture 'StoreTask.TaskFile' $byTask
        if ($id -eq "$p-F") {
            Remove-Fixture 'StoreTask.FillRow' "StoreTask.id(StoreTask.task(StoreTask.filling(x))) = '$id'"
            Remove-Fixture 'StoreTask.Filling' $byTask
        } else {
            Remove-Fixture 'StoreTask.SimpleExecution' $byTask
        }
        foreach ($class in 'Notification', 'TaskHistory', 'TaskStatusChange', 'TaskComment') {
            Remove-Fixture "StoreTask.$class" $byTask
        }
        Remove-Fixture 'StoreTask.Task' "StoreTask.id(x) = '$id'"
    }
    Remove-Fixture 'StoreTask.Field' "StoreTask.code(StoreTask.template(StoreTask.section(x))) = '$p'"
    Remove-Fixture 'StoreTask.Section' "StoreTask.code(StoreTask.template(x)) = '$p'"
    Remove-Fixture 'StoreTask.Template' "StoreTask.code(x) = '$p'"
    Remove-Fixture 'StoreTask.CheckAsset' "StoreTask.assetId(x) = '$p'"
    Remove-Fixture 'CustomUser' "login(x) = '$worker'"
    Remove-Fixture 'CustomUser' "login(x) = '$stranger'"
}

function New-Jpeg([int]$seed, [Drawing.Brush]$marker) {
    $bitmap = [Drawing.Bitmap]::new(1600, 1920, [Drawing.Imaging.PixelFormat]::Format24bppRgb)
    $stream = [IO.MemoryStream]::new()
    try {
        $rect = [Drawing.Rectangle]::new(0, 0, $bitmap.Width, $bitmap.Height)
        $data = $bitmap.LockBits($rect, [Drawing.Imaging.ImageLockMode]::WriteOnly, $bitmap.PixelFormat)
        try {
            $pixels = [byte[]]::new($data.Stride * $data.Height)
            [Random]::new($seed).NextBytes($pixels)
            [Runtime.InteropServices.Marshal]::Copy($pixels, 0, $data.Scan0, $pixels.Length)
        } finally { $bitmap.UnlockBits($data) }
        $g = [Drawing.Graphics]::FromImage($bitmap)
        try { $g.FillRectangle($marker, 672, 832, 256, 256) } finally { $g.Dispose() }
        $bitmap.Save($stream, [Drawing.Imaging.ImageFormat]::Jpeg)
        return ,$stream.ToArray()
    } finally { $stream.Dispose(); $bitmap.Dispose() }
}

function Photo-Hash([byte[]]$bytes) { [BitConverter]::ToString($sha.ComputeHash($bytes)).Replace('-', '') }
function New-Key { [guid]::NewGuid().ToString() }

function New-Request([string]$action, [string]$token, [string]$query = '', $payload = $null) {
    $verb = if ($null -eq $payload) { [Net.Http.HttpMethod]::Get } else { [Net.Http.HttpMethod]::Post }
    $req = [Net.Http.HttpRequestMessage]::new($verb, "$Base/exec/StoreTask.$action$query")
    $req.Headers.Authorization = [Net.Http.Headers.AuthenticationHeaderValue]::new('Bearer', $token)
    if ($null -ne $payload) {
        $req.Content = [Net.Http.StringContent]::new(($payload | ConvertTo-Json -Compress), $utf8, 'application/json')
    }
    return $req
}

function Read-Response($pending) {
    $r = $pending.GetAwaiter().GetResult()
    try {
        return @{ Status = [int]$r.StatusCode; Bytes = $r.Content.ReadAsByteArrayAsync().GetAwaiter().GetResult() }
    } finally { $r.Dispose() }
}

function Post([string]$action, [string]$token, $payload) {
    $req = New-Request $action $token -payload $payload
    try { Read-Response ($http.SendAsync($req)) } finally { $req.Dispose() }
}

function Photo-Body([string]$image, [string]$key = '', [string]$field = 'photo') {
    $body = @{ id = $report.Id; photo = $image }
    if ($key) { $body.clientId = $key }
    if ($report.Field) { $body.field = $field }
    return $body
}

function Empty-200($r) { $r.Status -eq 200 -and $r.Bytes.Length -eq 0 }
function Response-Text($r) { "$($r.Status) $(Short ($utf8.GetString($r.Bytes)))" }
function Check-Post([string]$label, $r) { Check $label (Empty-200 $r) (Response-Text $r) }

function Check-Refusal([string]$label, $r, [string]$message) {
    $body = $utf8.GetString($r.Bytes)
    $refusal = ($r.Status -in (400..499)) -or ($r.Status -eq 500 -and $body.Contains('LSFStatusException'))
    $offset = $body.IndexOf($message, [StringComparison]::Ordinal)
    $observed = if ($offset -ge 0) { Short $body.Substring($offset) } else { Short $body }
    Write-Host "    $label -> HTTP $($r.Status) $observed"
    Check $label ($refusal -and $offset -ge 0) (Response-Text $r)
}

function Get-State {
    $r = Get-Api $report.Info $token "?id=$($report.Id)"
    if ($r.Status -ne 200) { throw "чтение $($report.Info): $($r.Status) $(Short $r.Body)" }
    $doc = $r.Body | ConvertFrom-Json
    $row = $doc
    if ($report.Field) {
        $row = $doc.fields | Where-Object { $_.code -eq 'photo' } | Select-Object -First 1
        if (-not $row) { throw 'Пункт photo отсутствует в apiExecutionBundle' }
    }
    $hashes = @{}
    $ids = @(([string]$row.photoIndexes -split ',') | Where-Object { $_ })
    foreach ($i in $ids) {
        $pic = Read-Photo $i
        $hashes[[int]$i] = if ($pic.Status -eq 200) { Photo-Hash $pic.Bytes } else { "HTTP $($pic.Status)" }
    }
    return @{ Indexes = [string]$row.photoIndexes; Hashes = $hashes }
}

function Read-Photo([int]$index, [switch]$Thumb) {
    $query = "?id=$($report.Id)&index=$index"
    if ($report.Field) { $query += '&field=photo' }
    if ($Thumb) { $query += '&thumb=1' }
    $req = New-Request $report.Read $token $query
    try { Read-Response ($http.SendAsync($req)) } finally { $req.Dispose() }
}

function Show-State($state) {
    $indexes = @($state.Hashes.Keys | Sort-Object)
    if ($state.Indexes -cne ($indexes -join ',')) { return "photoIndexes='$($state.Indexes)' вместо '$($indexes -join ',')'" }
    $pairs = foreach ($i in $indexes) {
        $h = $state.Hashes[$i]
        $name = if ($h -eq $hashA) { 'A' } elseif ($h -eq $hashB) { 'B' } else { $h }
        "$i=$name"
    }
    return ($pairs -join ',')
}

function Conflict-Count {
    if (-not (Test-Path -LiteralPath $ConflictLog -PathType Leaf)) { return 0 }
    @(Select-String -LiteralPath $ConflictLog -SimpleMatch 'UPDATE_CONFLICT' | Where-Object { $_.Line.Contains($p) }).Count
}

function Send-Pair($a, $b) {
    $reqA = New-Request $report.Set $token -payload $a
    $reqB = New-Request $report.Set $token -payload $b
    try {
        $aPending = $http.SendAsync($reqA)
        $bPending = $http.SendAsync($reqB)
        return @((Read-Response $aPending), (Read-Response $bPending))
    } finally { $reqA.Dispose(); $reqB.Dispose() }
}

function Run-Race([string]$case) {
    $before = Conflict-Count
    for ($i = 1; $i -le $Rounds; $i++) {
        $label = "$($report.Name) $case #$i"
        Check-Post "$label очистка" (Post $report.Set $token (Photo-Body ''))
        if ($case -eq 'gap') {
            Check-Post "$label кадр 1" (Post $report.Set $token (Photo-Body $baseA (New-Key)))
            Check-Post "$label кадр 2" (Post $report.Set $token (Photo-Body $baseA (New-Key)))
            Check-Post "$label кадр 3" (Post $report.Set $token (Photo-Body $baseB (New-Key)))
            $del = @{ id = $report.Id; index = 2 }
            if ($report.Field) { $del.field = 'photo' }
            Check-Post "$label удалить индекс 2" (Post $report.Delete $token $del)
            $state = Get-State
            Check "$label индексы не уплотнились" ((Show-State $state) -eq '1=A,3=B') (Show-State $state)
        }
        $keyA = New-Key
        $a = Photo-Body $baseA $keyA
        $b = if ($case -eq 'same') { $a } else { Photo-Body $baseB (New-Key) }
        $responses = Send-Pair $a $b
        $state = Get-State
        $shown = Show-State $state
        $wanted = switch ($case) {
            'empty' { @('1=A,2=B', '1=B,2=A') }
            'gap'   { @('1=A,3=B,4=A,5=B', '1=A,3=B,4=B,5=A') }
            'same'  { @('1=A') }
        }
        Write-Host "    $label -> HTTP $($responses[0].Status),$($responses[1].Status); $shown"
        Check "$label оба POST успешны и без тела" ((Empty-200 $responses[0]) -and (Empty-200 $responses[1])) (($responses | ForEach-Object { Response-Text $_ }) -join '; ')
        Check "$label снимки и индексы" ($wanted -contains $shown) $shown
        if ($case -eq 'empty') {
            Check-Post "$label повтор A" (Post $report.Set $token $a)
            Check-Post "$label повтор B" (Post $report.Set $token $b)
            $after = Show-State (Get-State)
            Check "$label повторы не изменили снимки" ($after -eq $shown) "$shown -> $after"
        }
    }
    $n = (Conflict-Count) - $before
    Write-Host "    $($report.Name) ${case}: UPDATE_CONFLICT=$n"
    Check "$($report.Name) $case пересечение транзакций" ($n -gt 0) "Нет UPDATE_CONFLICT этих учёток в $ConflictLog"
}

function Test-Thumbnail([int]$index, [int]$maxBytes, [Drawing.Color]$marker) {
    $pic = Read-Photo $index -Thumb
    $valid = $false
    $colour = 'нет'
    if ($pic.Status -eq 200 -and $pic.Bytes.Length -gt 0 -and $pic.Bytes.Length -lt $maxBytes) {
        $stream = [IO.MemoryStream]::new($pic.Bytes)
        try {
            $img = [Drawing.Bitmap]::new($stream)
            try {
                $pixel = $img.GetPixel(($img.Width -shr 1), ($img.Height -shr 1))
                $colour = "$($pixel.R),$($pixel.G),$($pixel.B)"
                $valid = [Math]::Max($img.Width, $img.Height) -eq 256 -and
                    [Math]::Abs([int]$pixel.R - $marker.R) -lt 40 -and
                    [Math]::Abs([int]$pixel.G - $marker.G) -lt 40 -and
                    [Math]::Abs([int]$pixel.B - $marker.B) -lt 40
            } finally { $img.Dispose() }
        } finally { $stream.Dispose() }
    }
    Check "$($report.Name) миниатюра $index соответствует оригиналу" $valid "HTTP $($pic.Status), $($pic.Bytes.Length) байт, цвет $colour"
}

function Run-Regression {
    $label = $report.Name
    $a = Photo-Body $baseA (New-Key)
    $b = Photo-Body $baseB (New-Key)
    Check-Post "$label очистить после гонок" (Post $report.Set $token (Photo-Body ''))
    Check-Post "$label без clientId" (Post $report.Set $token (Photo-Body $baseA))
    Check-Post "$label с clientId A" (Post $report.Set $token $a)
    Check-Post "$label с clientId B" (Post $report.Set $token $b)
    $state = Show-State (Get-State)
    Check "$label снимок без ключа сохранён" ($state -eq '1=A,2=A,3=B') $state
    Check-Post "$label очистка фото и ключей" (Post $report.Set $token (Photo-Body ''))
    $state = Show-State (Get-State)
    Check "$label нет снимков" ($state -eq '') $state
    Check-Post "$label снова принимает старый ключ A" (Post $report.Set $token $a)
    Check-Post "$label снова принимает старый ключ B" (Post $report.Set $token $b)
    $state = Show-State (Get-State)
    Check "$label оба оригинала после очистки ключей" ($state -eq '1=A,2=B') $state
    Test-Thumbnail 1 $jpegA.Length ([Drawing.Color]::Red)
    Test-Thumbnail 2 $jpegB.Length ([Drawing.Color]::Blue)

    Check-Refusal "$label чужая задача" (Post $report.Set $otherToken (Photo-Body $baseA (New-Key))) 'больше не назначена на вас'
    Check-Refusal "$label больше 3 МБ" (Post $report.Set $token (Photo-Body ('A' * 4194308) (New-Key))) 'Снимок больше 3 МБ'
    if ($report.Field) {
        Check-Refusal "$label неизвестный пункт" (Post $report.Set $token (Photo-Body $baseA (New-Key) 'unknown')) 'Field not found'
    }
    $state = Show-State (Get-State)
    Check "$label отказы не изменили снимки" ($state -eq '1=A,2=B') $state
    Check-Post "$label завершение с двумя снимками" (Post $report.Finish $token @{ id = $report.Id })
    $flag = if ($report.Field) { "StoreTask.finished(StoreTask.fillingByTask('$($report.Id)'))" } else { "StoreTask.finished(StoreTask.simpleByTask('$($report.Id)'))" }
    $finished = Eval "EXPORT JSON FROM done = $flag;"
    Check "$label выполнение действительно завершено" ($finished.done -eq $true) "$($finished.done)"
    Check-Refusal "$label запись в завершённое" (Post $report.Set $token (Photo-Body $baseA (New-Key))) 'Execution already finished'
    Check-Post "$label повтор A после завершения" (Post $report.Set $token $a)
    Check-Post "$label повтор B после завершения" (Post $report.Set $token $b)
    $state = Show-State (Get-State)
    Check "$label два оригинала после завершения" ($state -eq '1=A,2=B') $state
    if (-not $report.Field) {
        $files = Eval @"
EXPORT JSON FROM title = StoreTask.name(StoreTask.TaskFile f), ix = StoreTask.photoIndex(f)
    WHERE StoreTask.task(f) = StoreTask.task('$($report.Id)') AND StoreTask.photoIndex(f)
    ORDER StoreTask.photoIndex(f), f;
"@
        $titles = ($files | ForEach-Object { "$($_.ix)=$($_.title)" }) -join ','
        Check 'Фотоотчёт: файлы задачи' ($titles -eq '1=Фото выполнения,2=Фото выполнения 2') $titles
    }
}

function Run-TargetRegression {
    $id = $report.Id
    $label = $report.Name
    $image = [Convert]::ToBase64String((Read-Photo 1 -Thumb).Bytes)
    $key = New-Key
    $class = if ($report.Field) { 'Filling' } else { 'SimpleExecution' }
    $current = if ($report.Field) { "StoreTask.fillingByTask('$id')" } else { "StoreTask.simpleByTask('$id')" }
    $field = if ($report.Field) { ", StoreTask.answerField('$id', 'photo')" } else { '' }
    $old = @"
LOCAL previous = StoreTask.$class();
previous() <- GROUP MAX StoreTask.$class x IF StoreTask.task(x) = StoreTask.task('$id') AND StoreTask.finished(x);
"@
    $started = Eval @"
StoreTask.assignedTo(StoreTask.task('$id')) <- StoreTask.currentPerformer();
StoreTask.startExecution(StoreTask.task('$id'));
APPLY;
$old
EXPORT JSON FROM canceled = System.canceled(), msg = System.applyMessage(),
    ready = (TRUE IF previous() AND $current AND NOT $current = previous()
                  AND NOT StoreTask.finished($current) AND StoreTask.canTouch('$id')
                  AND NOT StoreTask.executedByOther($current));
"@
    if ($started.canceled -or -not $started.ready) { throw "${label}: не подготовлено второе выполнение: $($started.msg)" }
    $write = if ($report.Field) { "StoreTask.saveFieldPhoto('$id', 'photo', previous()$field, '$key', r'$image');" }
             else { "StoreTask.saveSimplePhoto('$id', previous(), '$key', r'$image');" }
    $auth = @{ Authorization = (Basic $Admin $AdminPass) }
    $r = Call 'POST' "$Base/eval/action" $auth "$old`n$write" 'text/plain; charset=utf-8'
    Check-Refusal "$label прежняя цель записи" @{ Status = $r.Status; Bytes = $utf8.GetBytes($r.Body) } 'Выполнение задачи сменилось'
    if ($report.Field) {
        $wrongField = "StoreTask.saveFieldPhoto('$id', 'photo', $current, StoreTask.answerField('$id', 'otherPhoto'), '$key', r'$image');"
        $r = Call 'POST' "$Base/eval/action" $auth $wrongField 'text/plain; charset=utf-8'
        Check-Refusal "$label прежний пункт записи" @{ Status = $r.Status; Bytes = $utf8.GetBytes($r.Body) } 'Field not found'
    }
    $transfer = Eval @"
StoreTask.executor($current) <- StoreTask.performer((GROUP MAX CustomUser u IF login(u) = '$stranger'));
APPLY;
EXPORT JSON FROM canceled = System.canceled(), denied = StoreTask.executedByOther($current);
"@
    if ($transfer.canceled -or -not $transfer.denied) { throw "${label}: не сменился исполнитель нового выполнения" }
    $write = $write.Replace('previous()', $current)
    $r = Call 'POST' "$Base/eval/action" $auth $write 'text/plain; charset=utf-8'
    $denial = if ($report.Field) { 'filledBy' } else { 'executedBy' }
    Check "$label гвард исполнителя внутри APPLY" ($r.Status -eq 409 -and ($r.Body | ConvertFrom-Json).error -eq $denial) "$($r.Status) $(Short $r.Body)"
    $extra = if ($report.Field) { ", other = StoreTask.photoIndexes($current, StoreTask.answerField('$id', 'otherPhoto'))" } else { '' }
    $state = Eval @"
$old
EXPORT JSON FROM previous = StoreTask.photoIndexes(previous()$field), current = StoreTask.photoIndexes($current$field)$extra;
"@
    Check "$label поздние записи не меняют старое и новое выполнение" ($state.previous -eq '1,2' -and -not $state.current -and -not $state.other) ($state | ConvertTo-Json -Compress)
}

$sha = [Security.Cryptography.SHA256]::Create()
$http = [Net.Http.HttpClient]::new()
$http.Timeout = [TimeSpan]::FromSeconds(120)
try {
    $jpegA = New-Jpeg 38293 ([Drawing.Brushes]::Red)
    $jpegB = New-Jpeg 38294 ([Drawing.Brushes]::Blue)
    $hashA = Photo-Hash $jpegA
    $hashB = Photo-Hash $jpegB
    $baseA = [Convert]::ToBase64String($jpegA)
    $baseB = [Convert]::ToBase64String($jpegB)
    Write-Host "    $worker, $stranger; JPEG $($jpegA.Length),$($jpegB.Length) байт"
    $seeded = Eval $seed
    if ($seeded.canceled) { throw "посев: $($seeded.msg)" }
    $token = Token $worker
    $otherToken = Token $stranger
    foreach ($report in @(
        @{ Id = "$p-S"; Name = 'Фотоотчёт'; Set = 'apiSetSimplePhoto'; Delete = 'apiDeleteSimplePhoto'; Read = 'apiSimplePhoto'; Info = 'apiSimpleInfo'; Start = 'apiStartSimple'; Finish = 'apiFinishSimple' },
        @{ Id = "$p-F"; Name = 'Пункт бланка'; Set = 'apiSetFieldPhoto'; Delete = 'apiDeleteFieldPhoto'; Read = 'apiFieldPhoto'; Info = 'apiExecutionBundle'; Start = 'apiStartExecution'; Finish = 'apiFinishExecution'; Field = $true }
    )) {
        $start = Post $report.Start $token @{ id = $report.Id }
        if (-not (Empty-200 $start)) { throw "$($report.Start): $(Response-Text $start)" }
        foreach ($case in 'empty', 'gap', 'same') { Run-Race $case }
        Run-Regression
        Run-TargetRegression
    }
} catch {
    Check 'Сценарий выполнен до конца' $false $_.Exception.Message
} finally {
    $http.Dispose()
    $sha.Dispose()
    try {
        Clear-Fixtures
        Check 'Уборка данных сценария: остаток 0 во всех слоях' $true ''
    } catch { Check 'Уборка данных сценария' $false $_.Exception.Message }
}
Exit-WithResult
