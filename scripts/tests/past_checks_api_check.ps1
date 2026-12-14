param(
    [Parameter(Mandatory = $true)][string]$Base,
    [string]$Admin = 'admin',
    [string]$AdminPass = '',
    [switch]$KeepData
)

. (Join-Path $PSScriptRoot 'api_common.ps1')

$stamp = (Get-Date).ToString('MMddHHmmss')
$P = "ZZZT26-$stamp"
$Code = "zzzt26$stamp"
$osName = "ZZZ T26 OS $stamp"
$L = @{ none = "zzz-t26-$stamp-none"; past = "zzz-t26-$stamp-past"; exec = "zzz-t26-$stamp-exec"; gone = "zzz-t26-$stamp-gone" }
$png = 'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg=='

$userOf = { param($login) "(GROUP MAX CustomUser c IF login(c) = r'$login')" }
$roleOf = { param($key) "userRoleSID(r'$Code-$key')" }
$userLine = {
    param($login, $last, $role)
    "NEW u = CustomUser { login(u) <- r'$login'; firstName(u) <- r'ZZZ'; lastName(u) <- r'T26 $last'; setSHA256Password(u, r'$login'); mainRole[User](u) <- $role; }"
}
$taskLine = {
    param($id, $obj, $assignee, $extra)
    "NEW t = StoreTask.Task { StoreTask.id(t) <- r'$id'; StoreTask.name(t) <- r'ZZZ T26 $id'; StoreTask.type(t) <- StoreTask.taskType(r'checklist'); " +
    "StoreTask.template[StoreTask.Task](t) <- tpl(); StoreTask.checkObject(t) <- $obj; StoreTask.author(t) <- $(& $userOf $Admin); " +
    "StoreTask.assignedTo(t) <- $(& $userOf $assignee);$extra }"
}
$filled = {
    param($when)
    " NEW e = StoreTask.Filling { StoreTask.task(e) <- t; StoreTask.template[StoreTask.Filling](e) <- tpl(); StoreTask.optionValue(e, fs()) <- good(); " +
    "StoreTask.photo(e, fp(), 1) <- IMAGEFILE(decode(r'$png', r'base64')); StoreTask.state(e) <- StoreTask.ExecutionState.finished; StoreTask.dateTime(e) <- $when; }"
}
$blank = " NEW e = StoreTask.Filling { StoreTask.task(e) <- t; StoreTask.template[StoreTask.Filling](e) <- tpl(); }"

$setup = @"
LOCAL NESTED os = StoreTask.OptionSet ();
LOCAL NESTED good = StoreTask.Option ();
LOCAL NESTED tpl = StoreTask.Template ();
LOCAL NESTED fs = StoreTask.Field ();
LOCAL NESTED fp = StoreTask.Field ();
LOCAL NESTED obj = StoreTask.CheckAsset ();
LOCAL NESTED objb = StoreTask.CheckAsset ();
LOCAL NESTED objc = StoreTask.CheckAsset ();
NEW r = UserRole { sid(r) <- r'$Code-none'; name(r) <- r'ZZZ T26 R1'; }
NEW r = UserRole { sid(r) <- r'$Code-past'; name(r) <- r'ZZZ T26 R2'; StoreTask.seePastChecks(r) <- TRUE; }
NEW k = StoreTask.CheckCategory { StoreTask.catId(k) <- r'$P-cat'; StoreTask.catName(k) <- r'ZZZ T26 K'; }
APPLY NESTED LOCAL;
$(& $userLine $L.none 'none' "$(& $roleOf 'none')")
$(& $userLine $L.past 'past' "$(& $roleOf 'past')")
$(& $userLine $L.exec 'exec' "userRoleSID(r'executor')")
$(& $userLine $L.gone 'gone' "userRoleSID(r'executor')")
APPLY NESTED LOCAL;
NEW a = StoreTask.CheckAsset { obj() <- a; StoreTask.assetId(a) <- r'$P-A'; StoreTask.assetName(a) <- r'ZZZ T26 A'; StoreTask.assetAddress(a) <- r'ZZZ, 26'; StoreTask.assetLatitude(a) <- 53.9; StoreTask.assetLongitude(a) <- 27.56; StoreTask.checkCategory(a) <- StoreTask.checkCategory(r'$P-cat'); }
NEW a = StoreTask.CheckAsset { objb() <- a; StoreTask.assetId(a) <- r'$P-B'; StoreTask.assetName(a) <- r'ZZZ T26 B'; StoreTask.assetAddress(a) <- r'ZZZ, 26'; StoreTask.assetLatitude(a) <- 53.9; StoreTask.assetLongitude(a) <- 27.56; StoreTask.checkCategory(a) <- StoreTask.checkCategory(r'$P-cat'); }
NEW a = StoreTask.CheckAsset { objc() <- a; StoreTask.assetId(a) <- r'$P-C'; StoreTask.assetName(a) <- r'ZZZ T26 C'; StoreTask.assetAddress(a) <- r'ZZZ, 26'; StoreTask.assetLatitude(a) <- 53.9; StoreTask.assetLongitude(a) <- 27.56; StoreTask.checkCategory(a) <- StoreTask.checkCategory(r'$P-cat'); }
NEW s = StoreTask.OptionSet { os() <- s; StoreTask.name(s) <- r'$osName';
    NEW o = StoreTask.Option { good() <- o; StoreTask.optionSet(o) <- s; StoreTask.code(o) <- r'good'; StoreTask.name(o) <- r'ZZZ T26 G'; StoreTask.score(o) <- 2; }
}
NEW x = StoreTask.Template { tpl() <- x; StoreTask.code(x) <- r'$Code'; StoreTask.name(x) <- r'ZZZ T26 T'; StoreTask.family(x) <- x; StoreTask.deadlineDays(x) <- 3;
    NEW sc = StoreTask.Section { StoreTask.template(sc) <- x; StoreTask.name(sc) <- r'ZZZ T26 S';
        NEW f = StoreTask.Field { fs() <- f; StoreTask.section(f) <- sc; StoreTask.code(f) <- r's1'; StoreTask.name(f) <- r'ZZZ T26 F1'; StoreTask.type(f) <- StoreTask.FieldType.scale; StoreTask.optionSet(f) <- os(); StoreTask.scoreable(f) <- TRUE; }
        NEW f = StoreTask.Field { fp() <- f; StoreTask.section(f) <- sc; StoreTask.code(f) <- r'p1'; StoreTask.name(f) <- r'ZZZ T26 F2'; StoreTask.type(f) <- StoreTask.FieldType.photo; }
    }
}
APPLY NESTED LOCAL;
$(& $taskLine "$P-T0" 'obj()' $L.past (& $filled '2026_11_01_10:00:00'))
$(& $taskLine "$P-T1" 'obj()' $L.past (& $filled '2026_11_02_10:00:00'))
$(& $taskLine "$P-T5" 'obj()' $L.past (' StoreTask.acceptancePolicy(t) <- StoreTask.AcceptancePolicy.required; StoreTask.acceptor(t) <- ' + (& $userOf $L.none) + ';' + (& $filled '2026_11_03_10:00:00')))
$(& $taskLine "$P-T2" 'objb()' $L.none $blank)
$(& $taskLine "$P-T3" 'objb()' $L.none (& $filled '2026_11_02_10:00:00'))
$(& $taskLine "$P-T4" 'objc()' $L.exec '')
APPLY NESTED LOCAL;
EXPORT JSON FROM canceled = System.canceled(), msg = System.applyMessage(), tasks = (GROUP SUM 1 IF StoreTask.id(StoreTask.Task t) LIKE r'$P-%'), users = (GROUP SUM 1 IF CustomUser c IS CustomUser AND login(c) LIKE r'zzz-t26-$stamp-%');
"@

$execCleanup = @(0..5 | ForEach-Object { "DELETE StoreTask.Execution z WHERE StoreTask.id(StoreTask.task(z)) = r'$P-T$_'; APPLY NESTED LOCAL;" }) -join "`n"

$cleanup = @"
LOCAL own = BOOLEAN (StoreTask.Task);
own(StoreTask.Task t) <- TRUE WHERE StoreTask.id(t) LIKE r'$P-%';
DELETE StoreTask.Notification n WHERE own(StoreTask.task(n));
APPLY NESTED LOCAL;
DELETE StoreTask.TaskHistory h WHERE own(StoreTask.task(h));
APPLY NESTED LOCAL;
DELETE StoreTask.TaskStatusChange sc WHERE own(StoreTask.task(sc));
APPLY NESTED LOCAL;
DELETE StoreTask.TaskComment c WHERE own(StoreTask.task(c));
APPLY NESTED LOCAL;
DELETE StoreTask.TaskFile f WHERE own(StoreTask.task(f));
APPLY NESTED LOCAL;
$execCleanup
DELETE StoreTask.Task x WHERE own(x);
APPLY NESTED LOCAL;
DELETE StoreTask.Field f WHERE StoreTask.code(StoreTask.template(StoreTask.section(f))) = r'$Code';
APPLY NESTED LOCAL;
DELETE StoreTask.Section s WHERE StoreTask.code(StoreTask.template(s)) = r'$Code';
APPLY NESTED LOCAL;
DELETE StoreTask.Template x WHERE StoreTask.code(x) = r'$Code';
APPLY NESTED LOCAL;
DELETE StoreTask.Option o WHERE StoreTask.name(StoreTask.optionSet(o)) = r'$osName';
APPLY NESTED LOCAL;
DELETE StoreTask.OptionSet s WHERE StoreTask.name(s) = r'$osName';
APPLY NESTED LOCAL;
DELETE StoreTask.CheckAsset a WHERE StoreTask.assetId(a) LIKE r'$P-%';
APPLY NESTED LOCAL;
DELETE StoreTask.CheckCategory k WHERE StoreTask.catId(k) = r'$P-cat';
APPLY;
DELETE StoreTask.Notification n WHERE StoreTask.id(StoreTask.performer(n)) LIKE r'zzz-t26-$stamp-%';
DELETE Chat.Message m WHERE (GROUP SUM 1 IF Chat.in(Chat.chat(m), CustomUser u) AND login(u) LIKE r'zzz-t26-$stamp-%');
DELETE Chat.Chat ch WHERE (GROUP SUM 1 IF Chat.in(ch, CustomUser u) AND login(u) LIKE r'zzz-t26-$stamp-%');
DELETE CustomUser c WHERE login(c) LIKE r'zzz-t26-$stamp-%';
APPLY;
DELETE UserRole r WHERE sid(r) LIKE r'$Code-%';
APPLY;
EXPORT JSON FROM canceled = System.canceled(), msg = System.applyMessage(), left = (GROUP SUM 1 IF StoreTask.id(StoreTask.Task t) LIKE r'$P-%') (+) (GROUP SUM 1 IF login(CustomUser c) LIKE r'zzz-t26-$stamp-%');
"@

$need = 'Нужно право .*Видеть прошлые проверки'
$noAccess = 'Нет доступа к результатам проверки объекта'
$denied = { param($r) ($r.Status -eq 403) -and ($r.Body -match $need) }
$hidden = { param($r) ($r.Status -eq 403) -and ($r.Body -match $noAccess) }
$crashed = $null

function PastOf($r) {
    if ($r.Status -ne 200) { return "HTTP $($r.Status)" }
    if ($r.Body -match '"pastCheck"\s*:\s*(\d+)') { return $Matches[1] }
    return 'нет ключа'
}

function Set-Right([string]$key, $value) {
    $v = if ($value) { 'TRUE' } else { 'NULL' }
    $j = Eval "StoreTask.seePastChecks($(& $roleOf $key)) <- $v; APPLY; EXPORT JSON FROM c = System.canceled();"
    if ($j.canceled) { throw "право роли $key не поменялось" }
}

try {
    $s = Eval $setup
    if ($s.canceled -or [int]$s.tasks -ne 6 -or [int]$s.users -ne 4) { throw "каркас не завёлся: $($s.msg) (задач $($s.tasks), учёток $($s.users))" }
    $tok = @{}
    foreach ($k in $L.Keys) { $tok[$k] = Token $L[$k] }
    $adminAuth = @{ Authorization = (Basic $Admin $AdminPass); Accept = 'application/json' }

    Write-Host '-- N новая база: право по умолчанию'
    $n = Eval "EXPORT JSON FROM executor = (IF StoreTask.seePastChecks(userRoleSID(r'executor')) THEN 1 ELSE 0), supervisor = (IF StoreTask.seePastChecks(userRoleSID(r'supervisor')) THEN 1 ELSE 0), admin = (IF StoreTask.seePastChecks(StoreTask.systemAdminRole()) THEN 1 ELSE 0), bare = (IF StoreTask.seePastChecks($(& $roleOf 'none')) THEN 1 ELSE 0);"
    Check 'N.право выдано «Исполнителю», «Супервайзеру» и администратору' ([int]$n.executor -eq 1 -and [int]$n.supervisor -eq 1 -and [int]$n.admin -eq 1) "executor $($n.executor), supervisor $($n.supervisor), admin $($n.admin)"
    Check 'N.роль, заведённая без единого права, его не имеет' ([int]$n.bare -eq 0) "роль без прав: $($n.bare)"

    Write-Host '-- H apiHome: pastCheck числом в корне ответа'
    foreach ($q in @('', '?scope=self', "?objectId=$P-B", '?lat=53.9&lon=27.56', "?objectId=$P-B&scope=self")) {
        $r = Get-Api 'apiHome' $tok.none $q
        Check "H.без права: pastCheck = 0 ($q)" ((PastOf $r) -eq '0') "$(PastOf $r) $(Short $r.Body)"
    }
    foreach ($q in @('', "?objectId=$P-A")) {
        $r = Get-Api 'apiHome' $tok.past $q
        Check "H.с правом: pastCheck = 1 ($q)" ((PastOf $r) -eq '1') "$(PastOf $r) $(Short $r.Body)"
    }
    $r = Get-Api 'apiHome' $tok.exec
    Check 'H.роли «Исполнитель» на новой базе: pastCheck = 1' ((PastOf $r) -eq '1') "$(PastOf $r) $(Short $r.Body)"
    $r = Call 'GET' "$Base/exec/StoreTask.apiHome" $adminAuth
    Check 'H.администратор: pastCheck = 1' ((PastOf $r) -eq '1') "$(PastOf $r) $(Short $r.Body)"

    Write-Host '-- R без права: чтение по объекту'
    foreach ($h in @('apiExecutionInfo', 'apiExecutionBundle')) {
        $r = Get-Api $h $tok.none "?objectId=$P-B"
        Check "R.$h по объекту — 403 с текстом права" (& $denied $r) "$($r.Status) $(Short $r.Body)"
        $r = Get-Api $h $tok.none "?objectId=$P-C"
        Check "R.$h по объекту без проверок — тот же отказ: есть ли проверки, не раскрывается" (& $denied $r) "$($r.Status) $(Short $r.Body)"
    }
    $r = Get-Api 'apiFieldPhoto' $tok.none "?objectId=$P-B&field=p1&index=1"
    Check 'R.apiFieldPhoto по объекту — 403 с текстом права' (& $denied $r) "$($r.Status) $(Short $r.Body)"

    Write-Host '-- W с правом: чтение по объекту'
    $r = Get-Api 'apiExecutionInfo' $tok.past "?objectId=$P-A"
    Check 'W.шапка последней проверки объекта — 200 с датой' ($r.Status -eq 200 -and $r.Body -match '"date"') "$($r.Status) $(Short $r.Body)"
    $r = Get-Api 'apiExecutionBundle' $tok.past "?objectId=$P-A"
    Check 'W.агрегат — 200 с полем' ($r.Status -eq 200 -and $r.Body -match '"s1"') "$($r.Status) $(Short $r.Body)"
    $r = Get-Api 'apiFieldPhoto' $tok.past "?objectId=$P-A&field=p1&index=1"
    Check 'W.снимок по объекту — 200' ($r.Status -eq 200) "$($r.Status) $(Short $r.Body)"
    $r = Get-Api 'apiExecutionInfo' $tok.past "?objectId=$P-C"
    Check 'W.объект без проверок — 200, а не отказ' ($r.Status -eq 200) "$($r.Status) $(Short $r.Body)"
    foreach ($h in @('apiExecutionInfo', 'apiExecutionBundle')) {
        $r = Get-Api $h $tok.exec "?objectId=$P-A"
        Check "W.$($h): право есть, задача проверки не видна — 403 «Нет доступа к результатам проверки объекта»" (& $hidden $r) "$($r.Status) $(Short $r.Body)"
    }
    $r = Get-Api 'apiFieldPhoto' $tok.exec "?objectId=$P-A&field=p1&index=1"
    Check 'W.apiFieldPhoto: право есть, задача проверки не видна — 403' (& $hidden $r) "$($r.Status) $(Short $r.Body)"
    $r = Call 'GET' "$Base/exec/StoreTask.apiExecutionInfo?objectId=$P-A" $adminAuth
    Check 'W.администратор читает по объекту — 200' ($r.Status -eq 200 -and $r.Body -match '"date"') "$($r.Status) $(Short $r.Body)"

    Write-Host '-- T без права: чтение по задаче как раньше'
    $r = Get-Api 'apiExecutionBundle' $tok.none "?id=$P-T3"
    Check 'T.свой бланк — 200 с полем' ($r.Status -eq 200 -and $r.Body -match '"s1"') "$($r.Status) $(Short $r.Body)"
    $r = Get-Api 'apiExecutionInfo' $tok.none "?id=$P-T2&prev=1"
    Check 'T.прошлая проверка из бланка своей задачи (prev=1) — 200 с датой' ($r.Status -eq 200 -and $r.Body -match '"date"') "$($r.Status) $(Short $r.Body)"
    $r = Get-Api 'apiFieldPhoto' $tok.none "?id=$P-T2&prev=1&field=p1&index=1"
    Check 'T.снимок прошлой проверки из бланка — 200' ($r.Status -eq 200) "$($r.Status) $(Short $r.Body)"
    $r = Get-Api 'apiExecutionInfo' $tok.none "?id=$P-T5"
    Check 'T.результат на приёмке принимающему — 200' ($r.Status -eq 200 -and $r.Body -match '"date"') "$($r.Status) $(Short $r.Body)"
    $r = Get-Api 'apiExecutionInfo' $tok.none "?objectId=$P-A"
    Check 'T.тому же принимающему по объекту — 403 с текстом права' (& $denied $r) "$($r.Status) $(Short $r.Body)"

    Write-Host '-- S снял и снова выдал право'
    Set-Right 'past' $false
    $r = Get-Api 'apiHome' $tok.past
    Check 'S.снял: apiHome отдаёт pastCheck = 0' ((PastOf $r) -eq '0') "$(PastOf $r) $(Short $r.Body)"
    $r = Get-Api 'apiExecutionInfo' $tok.past "?objectId=$P-A"
    Check 'S.снял: чтение по объекту — 403 с текстом права' (& $denied $r) "$($r.Status) $(Short $r.Body)"
    $r = Get-Api 'apiExecutionInfo' $tok.past "?id=$P-T1&prev=1"
    Check 'S.снял: прошлая проверка из бланка своей задачи — 200' ($r.Status -eq 200 -and $r.Body -match '"date"') "$($r.Status) $(Short $r.Body)"
    Set-Right 'past' $true
    $r = Get-Api 'apiHome' $tok.past
    Check 'S.выдал: apiHome отдаёт pastCheck = 1' ((PastOf $r) -eq '1') "$(PastOf $r) $(Short $r.Body)"
    $r = Get-Api 'apiExecutionInfo' $tok.past "?objectId=$P-A"
    Check 'S.выдал: чтение по объекту — 200' ($r.Status -eq 200 -and $r.Body -match '"date"') "$($r.Status) $(Short $r.Body)"
    Set-Right 'none' $true
    $r = Get-Api 'apiHome' $tok.none
    Check 'S.выдал роли без прав: pastCheck = 1' ((PastOf $r) -eq '1') "$(PastOf $r) $(Short $r.Body)"
    $r = Get-Api 'apiExecutionInfo' $tok.none "?objectId=$P-B"
    Check 'S.выдал роли без прав: чтение по объекту — 200' ($r.Status -eq 200 -and $r.Body -match '"date"') "$($r.Status) $(Short $r.Body)"
    Set-Right 'none' $false
    $r = Get-Api 'apiHome' $tok.none
    Check 'S.снял у роли без прав: pastCheck = 0' ((PastOf $r) -eq '0') "$(PastOf $r) $(Short $r.Body)"
    $r = Get-Api 'apiExecutionInfo' $tok.none "?objectId=$P-B"
    Check 'S.снял у роли без прав: чтение по объекту — 403 с текстом права' (& $denied $r) "$($r.Status) $(Short $r.Body)"

    Write-Host '-- L заблокированная учётка'
    $null = Eval "Authentication.isLocked(CustomUser u) <- TRUE WHERE login(u) = r'$($L.gone)'; APPLY; EXPORT JSON FROM c = System.canceled();"
    $r = Get-Api 'apiHome' $tok.gone
    Check 'L.главная — 401 locked' ($r.Status -eq 401 -and $r.Body -match '"locked"') "$($r.Status) $(Short $r.Body)"
    $r = Get-Api 'apiExecutionInfo' $tok.gone "?objectId=$P-A"
    Check 'L.чтение по объекту — 401 locked, а не текст права' ($r.Status -eq 401 -and $r.Body -match '"locked"') "$($r.Status) $(Short $r.Body)"
}
catch {
    $crashed = $_.Exception.Message
    $fails.Add("сценарий прерван: $crashed")
    Write-Host "  FAIL сценарий прерван — $crashed"
}
finally {
    if (-not $KeepData) { try {
        $j = Eval $cleanup
        if ($j.canceled -or [int]$j.left -ne 0) { $fails.Add("уборка: $($j.msg) (осталось $($j.left))"); Write-Host "  FAIL уборка — $($j.msg)" }
    } catch { $fails.Add("уборка: $($_.Exception.Message)"); Write-Host "  FAIL уборка — $($_.Exception.Message)" } }
}

Exit-WithResult
