<#
.SYNOPSIS
    Групповые чаты с телефона: создание, состав, добавление участника и выход — ручками под
    учётками исполнителей.

.DESCRIPTION
    Ручки apiCreateGroupChat, apiAddChatMember, apiLeaveChat, apiChatMembers и ключи
    apiChats.clientId, apiChatInfo.groupCreate (api/ChatApi.lsf). Всё — настоящими запросами под
    учётками с ролью «исполнитель», без администратора: Иван, Анна, Борис, Вера, Глеб, учётка под
    блокировку, посторонний (логины zzzg.<время>.*), учётка без логина и 48 человек массовки для
    группы на пределе. Учётки, роль на объекте, группа и чат-событие «из веба» заводятся через
    /eval под admin и в конце удаляются там же, что бы ни случилось со сценарием.

    Что проверяется:
      A  создание: группа «Ночная смена» из Ивана и трёх коллег с текстом — у всех четырёх в
         apiChats с kind=group, именем, members=4 и ключом clientId, первое сообщение — в
         apiChatMessages у каждого; тот же clientId ещё дважды — 200 без тела, одна группа и
         одно сообщение;
      P  пуш: у участников (не у автора) запись-цепочка с заголовком «Ночная смена», текстом
         «<автор>: …» и chatId для перехода; у чата «без звука» следующее сообщение записи не
         продолжает;
      D  отказы словами: один участник; 51 участник; заблокированный и учётка без логина в
         списке; свой id; нет ни текста, ни фото; имя длиннее 100 — и группы нет; выключенный чат
         — 403 chatDisabled; заблокированная учётка — 401;
      E  добавление: Иван добавляет Глеба — группа у Глеба в apiChats, в apiChatMembers на одного
         больше; повторное добавление и 52-й в группу на пределе (51) — отказ словами; о
         добавлении записи-пуша нет, следующее сообщение приходит новичку обычной записью;
      F  выход: Борис выходит — группа пропала из его apiChats, у остальных она с историей и без
         него в составе, его открытая цепочка закрыта, у остальных записей не прибавилось;
         группа, ставшая после выхода диалогом, остаётся «своей» (clientId, добавить обратно);
         последним выйти нельзя;
      G  только своя группа: в группу из веба, чат-событие и обычный диалог добавить и выйти —
         отказ словами; не-участнику — 403;
      M  apiChatMembers: имена и подсказка «кто это»; не-участнику и на ролевой чат — 403;
      I  apiChatInfo отдаёт groupCreate; apiChats — clientId только у групп, созданных с
         телефона.

    Не проверяется: учётка без исполнителя (на StoreTaskStandalone исполнитель — каждая учётка;
    хост с такой учёткой — hosts/AccessHost.lsf) и веб-форма чата (смотрится глазами).

    Только для своей базы 6.2 после suite_seed_62.lsf (нужны роль executor и объект ZZZ-SITE):
    run-server-suite.ps1 зовёт сценарий сам. Отдельно:
      powershell -ExecutionPolicy Bypass -File scripts/tests/chat_group_check.ps1 -Base http://localhost:7701

    Последняя строка вывода — JSON в формате проверок набора: ok, checks, failures.
    Код возврата: 0 — ничего не упало, 1 — иначе.
#>
param(
    [Parameter(Mandatory = $true)][string]$Base,
    [string]$Admin = 'admin',
    [string]$AdminPass = '',
    # не убирать синтетику ZZZG (разбор упавшего шага)
    [switch]$KeepData
)

. (Join-Path $PSScriptRoot 'api_common.ps1')

# логины — с суффиксом прогона: платформа запоминает пользователя по логину
$run = Get-Date -Format 'HHmmss'
$p = "zzzg.$run"
$L = [ordered]@{ ivan = "$p.ivan"; anna = "$p.anna"; boris = "$p.boris"; vera = "$p.vera"
                 gleb = "$p.gleb"; lockme = "$p.lockme"; stranger = "$p.stranger" }
$names = @{ ivan = 'Иван'; anna = 'Анна'; boris = 'Борис'; vera = 'Вера'; gleb = 'Глеб'
            lockme = 'Заблокированный'; stranger = 'Посторонний' }

# ответ-список ручки поэлементно: @(… | ConvertFrom-Json) в PowerShell 5 — массив из одного массива
function Rows($r) {
    if ($r.Status -ne 200 -or -not $r.Body.Trim()) { return }
    foreach ($e in ($r.Body | ConvertFrom-Json)) { $e }
}
function ChatRow([string]$tok, $id) { @(Rows (Get-Api 'apiChats' $tok)) | Where-Object { $_.id -eq $id } }
function Json($h) { $h | ConvertTo-Json -Compress -Depth 5 }

function CreateGroup([string]$tok, [string]$key, $userIds, [string]$name, [string]$text) {
    $h = [ordered]@{ clientId = $key; userIds = @($userIds) }
    if ($name) { $h.name = $name }
    if ($text) { $h.text = $text }
    Post-Api 'apiCreateGroupChat' $tok (Json $h)
}

# группы и сообщения с ключом — в базе, мимо прав
function KeyCount([string]$key) {
    Eval ("EXPORT JSON FROM chats = (GROUP SUM 1 IF StoreTask.clientId[Chat.Chat](Chat.Chat ch) = '$key'), " +
          "msgs = (GROUP SUM 1 IF StoreTask.clientId[Chat.Chat](Chat.chat(Chat.Message m)) = '$key');")
}

# запись-цепочка чата у человека: число записей, заголовок, текст, редакция, открыта ли, data пуша
function Notif([string]$login, $chatId) {
    Eval ("LOCAL n = StoreTask.Notification ();`n" +
          "n() <- GROUP MAX StoreTask.Notification x IF StoreTask.chat(x) = (GROUP MAX Chat.Chat ch IF LONG(ch AS Chat.Chat) = $chatId) " +
          "AND StoreTask.performer(x) = StoreTask.performer((GROUP MAX CustomUser c IF login(c) = '$login'));`n" +
          "EXPORT JSON FROM cnt = (GROUP SUM 1 IF StoreTask.chat(StoreTask.Notification x) = (GROUP MAX Chat.Chat ch IF LONG(ch AS Chat.Chat) = $chatId) " +
          "AND StoreTask.performer(x) = StoreTask.performer((GROUP MAX CustomUser c IF login(c) = '$login'))), " +
          "title = StoreTask.title(n()), body = StoreTask.body(n()), rev = StoreTask.revision(n()), " +
          "open = StoreTask.openThread(n()), extra = StoreTask.pushDataExtra(n());")
}

# ---------------------------------------------------------------------------------------
# посев и уборка
# ---------------------------------------------------------------------------------------
$seed = ''
foreach ($k in $L.Keys) {
    $seed += "NEW u = CustomUser { login(u) <- '$($L[$k])'; firstName(u) <- 'ZZZG'; lastName(u) <- '$($names[$k])'; " +
             "setSHA256Password(u, '$($L[$k])'); mainRole[User](u) <- userRoleSID('executor'); }`n"
}
$seed += @"
NEW u = CustomUser { firstName(u) <- 'ZZZG'; lastName(u) <- 'Без логина $run'; }
FOR iterate(INTEGER i, 1, 48) NEW u = CustomUser DO {
    login(u) <- '$p.x' + STRING(i); firstName(u) <- 'ZZZG'; lastName(u) <- 'Массовка ' + STRING(i);
}
NEW r = StoreTask.ObjectRole { StoreTask.id(r) <- 'zzzg$run'; StoreTask.name(r) <- 'ZZZG Директор'; }
APPLY;
StoreTask.responsibleData(StoreTask.checkAsset('ZZZ-SITE'), StoreTask.objectRole('zzzg$run')) <-
    StoreTask.performer((GROUP MAX CustomUser c IF login(c) = '$($L.anna)'));
APPLY;
EXPORT JSON FROM canceled = System.canceled(), msg = System.applyMessage();
"@

$idsScript = 'EXPORT JSON FROM ' + (($L.Keys | ForEach-Object {
        "$_ = (GROUP MAX LONG(CustomUser c AS CustomUser) IF login(c) = '$($L[$_])')" }) -join ', ') +
    ", nologin = (GROUP MAX LONG(CustomUser c AS CustomUser) IF lastName(c) = 'Без логина $run')" +
    ", crowd = (GROUP CONCAT STRING(LONG(CustomUser c AS CustomUser)) IF login(c) LIKE '$p.x%', ',' ORDER c)" +
    ", role = (GROUP MAX LONG(Chat.Chat ch AS Chat.Chat) IF ch = userRoleSID('executor'));"

# чат «из веба» и чат-событие: группа без ключа телефона, сообщение пишет платформа
function WebChat([string]$name) {
    $members = (@('ivan', 'anna', 'boris') | ForEach-Object {
        "Chat.in(ch, (GROUP MAX CustomUser c IF login(c) = '$($L[$_])')) <- TRUE;" }) -join ' '
    $r = Eval ("NEW ch = Chat.Chat { Chat.dataName(ch) <- '$name'; $members }`nAPPLY;`n" +
               "Chat.sendMessage((GROUP MAX Chat.Chat ch IF Chat.dataName(ch) = '$name'), 'ZZZG $name', NULL, NULL);`n" +
               "EXPORT JSON FROM id = (GROUP MAX LONG(Chat.Chat ch AS Chat.Chat) IF Chat.dataName(ch) = '$name');")
    return $r.id
}

$cleanup = @"
LOCAL bad = TEXT ();
DELETE StoreTask.Notification n WHERE StoreTask.id(StoreTask.performer(n)) LIKE 'zzzg.%';
DELETE Chat.Message m WHERE (GROUP SUM 1 IF Chat.in(Chat.chat(m), CustomUser u) AND firstName(u) = 'ZZZG')
    AND NOT Chat.id(Chat.chat(m)) = 'system' AND NOT Chat.chat(m) IS UserRole;
DELETE Chat.Chat ch WHERE (GROUP SUM 1 IF Chat.in(ch, CustomUser u) AND firstName(u) = 'ZZZG')
    AND NOT Chat.id(ch) = 'system' AND NOT ch IS UserRole;
DELETE StoreTask.ObjectRole r WHERE StoreTask.id(r) LIKE 'zzzg%';
DELETE CustomUser c WHERE firstName(c) = 'ZZZG';
APPLY NESTED LOCAL;
bad() <- OVERRIDE bad(), (System.applyMessage() IF System.canceled());
EXPORT JSON FROM bad = bad(),
    leftUsers = (GROUP SUM 1 IF firstName(CustomUser c) = 'ZZZG'),
    leftChats = (GROUP SUM 1 IF StoreTask.clientId[Chat.Chat](Chat.Chat ch) LIKE 'zzzg-$run-%');
"@

# ---------------------------------------------------------------------------------------
# сценарий
# ---------------------------------------------------------------------------------------
$crashed = $null
$chatWas = $null
$chatTouched = $false
try {
    $s = Eval $seed
    if ($s.canceled) { throw "посев отменён: $($s.msg)" }
    $ids = Eval $idsScript
    $crowd = @($ids.crowd -split ',' | ForEach-Object { [long]$_ })
    if ($crowd.Count -ne 48) { throw "массовка: $($crowd.Count) из 48" }
    $chatWas = (Eval "EXPORT JSON FROM v = StoreTask.chatEnabled();").v
    $chatTouched = $true
    $null = Eval "StoreTask.chatEnabled() <- TRUE; APPLY; EXPORT JSON FROM c = System.canceled();"
    $t = @{}
    foreach ($k in $L.Keys) { $t[$k] = Token $L[$k] }

    Write-Host 'I признак возможности'
    $r = Get-Api 'apiChatInfo' $t.ivan
    Check 'I.apiChatInfo отдаёт groupCreate' ($r.Status -eq 200 -and $r.Body -match '"groupCreate"\s*:\s*true') "$($r.Status) $(Short $r.Body)"

    Write-Host 'A создание'
    $key = "zzzg-$run-night"
    $r = CreateGroup $t.ivan $key @($ids.anna, $ids.boris, $ids.vera) 'Ночная смена' 'ZZZG первое'
    Check 'A.группа создана — 200' ($r.Status -eq 200) "$($r.Status) $(Short $r.Body)"
    $night = @(Rows (Get-Api 'apiChats' $t.ivan)) | Where-Object { $_.clientId -eq $key } | Select-Object -First 1
    if (-not $night) { throw "группы с ключом $key нет в apiChats создателя" }
    foreach ($k in 'ivan', 'anna', 'boris', 'vera') {
        $row = ChatRow $t[$k] $night.id
        Check "A.у $($names[$k]) в apiChats: group, имя, 4 участника, ключ" `
            ($row -and $row.kind -eq 'group' -and $row.name -eq 'Ночная смена' -and $row.members -eq 4 -and $row.clientId -eq $key) `
            "$(if ($row) { $row | ConvertTo-Json -Compress } else { 'нет строки' })"
        $msgs = @(Rows (Get-Api 'apiChatMessages' $t[$k] "?id=$($night.id)"))
        Check "A.у $($names[$k]) первое сообщение в переписке" ($msgs.Count -eq 1 -and $msgs[0].text -eq 'ZZZG первое') "сообщений $($msgs.Count)"
    }
    $author = (@(Rows (Get-Api 'apiChatMessages' $t.anna "?id=$($night.id)")) | Select-Object -First 1).author
    $r1 = CreateGroup $t.ivan $key @($ids.anna, $ids.boris, $ids.vera) 'Ночная смена' 'ZZZG первое'
    $r2 = CreateGroup $t.ivan $key @($ids.anna, $ids.boris, $ids.vera) 'Ночная смена' 'ZZZG первое'
    $kc = KeyCount $key
    Check 'A.повтор ключа дважды — 200 без тела, одна группа и одно сообщение' `
        ($r1.Status -eq 200 -and $r2.Status -eq 200 -and -not $r1.Body.Trim() -and -not $r2.Body.Trim() -and $kc.chats -eq 1 -and $kc.msgs -eq 1) `
        "$($r1.Status)/$($r2.Status) «$(Short $r1.Body)» групп $($kc.chats), сообщений $($kc.msgs)"

    Write-Host 'P пуш'
    foreach ($k in 'anna', 'boris', 'vera') {
        $n = Notif $L[$k] $night.id
        Check "P.у $($names[$k]) запись: «Ночная смена», «$author`: …», chatId" `
            ($n.cnt -eq 1 -and $n.title -eq 'Ночная смена' -and $n.body -eq "$author`: ZZZG первое" -and $n.extra -match "`"chatId`":`"$($night.id)`"") `
            "записей $($n.cnt), «$($n.title)» «$($n.body)» $($n.extra)"
    }
    $n = Notif $L.ivan $night.id
    Check 'P.у автора записи нет' (-not $n.cnt) "записей $($n.cnt)"
    $r = Post-Api 'apiSetChatMuted' $t.vera (Json @{ id = $night.id; muted = $true })
    $r = Post-Api 'apiAddChatMessage' $t.ivan (Json @{ clientId = "zzzg-$run-m2"; chatId = $night.id; text = 'ZZZG второе' })
    $na = Notif $L.anna $night.id; $nv = Notif $L.vera $night.id
    Check 'P.второе сообщение: у Анны редакция 2, у Веры «без звука» — по-прежнему 1' ($r.Status -eq 200 -and $na.rev -eq 2 -and $nv.rev -eq 1) `
        "$($r.Status) Анна $($na.rev), Вера $($nv.rev)"

    Write-Host 'D отказы'
    $cases = @(
        @{ step = 'один участник'; ids = @($ids.anna); text = 'ZZZG'; words = 'двух' }
        @{ step = '51 участник'; ids = (@($ids.anna, $ids.boris, $ids.vera) + $crowd); text = 'ZZZG'; words = 'Слишком много' }
        @{ step = 'заблокированный в списке'; ids = @($ids.anna, $ids.lockme); text = 'ZZZG'; words = 'Недоступны для чата: .*Заблокированный'; lock = $true }
        @{ step = 'учётка без логина'; ids = @($ids.anna, $ids.nologin); text = 'ZZZG'; words = 'Недоступны для чата' }
        @{ step = 'свой id'; ids = @($ids.anna, $ids.ivan); text = 'ZZZG'; words = 'Себя' }
        @{ step = 'нет ни текста, ни фото'; ids = @($ids.anna, $ids.boris); text = ''; words = 'первое сообщение' }
        @{ step = 'имя длиннее 100'; ids = @($ids.anna, $ids.boris); text = 'ZZZG'; name = ('Я' * 101); words = 'Название' }
    )
    $i = 0
    foreach ($c in $cases) {
        $i++
        if ($c.lock) { $null = Eval "Authentication.isLocked(CustomUser u) <- TRUE WHERE login(u) = '$($L.lockme)'; APPLY; EXPORT JSON FROM c = System.canceled();" }
        $k = "zzzg-$run-d$i"
        $r = CreateGroup $t.ivan $k $c.ids $c.name $c.text
        $kc = KeyCount $k
        Check "D.$($c.step) — отказ словами, группы нет" ((Refused $r) -and $r.Body -match $c.words -and -not $kc.chats) "$($r.Status) $(Short $r.Body), групп $($kc.chats)"
    }
    $r = CreateGroup $t.lockme "zzzg-$run-dl" @($ids.anna, $ids.boris) '' 'ZZZG'
    Check 'D.заблокированная учётка — 401 locked' ($r.Status -eq 401 -and $r.Body -match 'locked' -and -not (KeyCount "zzzg-$run-dl").chats) "$($r.Status) $(Short $r.Body)"
    $null = Eval "StoreTask.chatEnabled() <- NULL; APPLY; EXPORT JSON FROM c = System.canceled();"
    $r = CreateGroup $t.ivan "zzzg-$run-doff" @($ids.anna, $ids.boris) '' 'ZZZG'
    $null = Eval "StoreTask.chatEnabled() <- TRUE; APPLY; EXPORT JSON FROM c = System.canceled();"
    Check 'D.чат выключен — 403 chatDisabled' ($r.Status -eq 403 -and $r.Body -match 'chatDisabled' -and -not (KeyCount "zzzg-$run-doff").chats) "$($r.Status) $(Short $r.Body)"

    Write-Host 'E добавление'
    $nb = Notif $L.gleb $night.id
    $r = Post-Api 'apiAddChatMember' $t.ivan (Json @{ id = $night.id; userId = $ids.gleb })
    $row = ChatRow $t.gleb $night.id
    $members = @(Rows (Get-Api 'apiChatMembers' $t.ivan "?id=$($night.id)"))
    Check 'E.Глеб добавлен: группа в его apiChats, в составе пятеро' `
        ($r.Status -eq 200 -and $row -and $row.members -eq 5 -and $members.Count -eq 5 -and ($members | Where-Object { $_.id -eq $ids.gleb })) `
        "$($r.Status) $(Short $r.Body), строка $([bool]$row), состав $($members.Count)"
    $n = Notif $L.gleb $night.id
    Check 'E.о добавлении записи нет' (-not $nb.cnt -and -not $n.cnt) "записей $($n.cnt)"
    $r = Post-Api 'apiAddChatMessage' $t.ivan (Json @{ clientId = "zzzg-$run-m3"; chatId = $night.id; text = 'ZZZG третье' })
    $n = Notif $L.gleb $night.id
    Check 'E.следующее сообщение — новичку обычной записью' ($r.Status -eq 200 -and $n.cnt -eq 1 -and $n.body -eq "$author`: ZZZG третье") "$($r.Status) записей $($n.cnt) «$($n.body)»"
    $r = Post-Api 'apiAddChatMember' $t.anna (Json @{ id = $night.id; userId = $ids.gleb })
    Check 'E.повторное добавление — отказ словами' ((Refused $r) -and $r.Body -match 'уже в группе') "$($r.Status) $(Short $r.Body)"
    $r = Post-Api 'apiAddChatMember' $t.ivan (Json @{ id = $night.id; userId = $ids.lockme })
    Check 'E.заблокированного — отказ словами' ((Refused $r) -and $r.Body -match 'недоступен') "$($r.Status) $(Short $r.Body)"
    $bigKey = "zzzg-$run-big"
    $r = CreateGroup $t.ivan $bigKey (@($ids.anna, $ids.boris) + $crowd) 'ZZZG большая' 'ZZZG на всех'
    $big = @(Rows (Get-Api 'apiChats' $t.ivan)) | Where-Object { $_.clientId -eq $bigKey } | Select-Object -First 1
    Check 'E.группа на пределе — 51 вместе с создателем — создаётся' ($r.Status -eq 200 -and $big -and $big.members -eq 51) "$($r.Status) $(Short $r.Body)"
    if ($big) {
        $r = Post-Api 'apiAddChatMember' $t.anna (Json @{ id = $big.id; userId = $ids.vera })
        $m = @(Rows (Get-Api 'apiChatMembers' $t.ivan "?id=$($big.id)"))
        Check 'E.52-й в группу на пределе — отказ словами, состав прежний' ((Refused $r) -and $r.Body -match 'наибольшее' -and $m.Count -eq 51) "$($r.Status) $(Short $r.Body), состав $($m.Count)"
    }

    Write-Host 'F выход'
    $nb = Notif $L.boris $night.id
    $na = Notif $L.anna $night.id
    $r = Post-Api 'apiLeaveChat' $t.boris (Json @{ id = $night.id })
    $gone = -not (ChatRow $t.boris $night.id)
    $row = ChatRow $t.anna $night.id
    $msgs = @(Rows (Get-Api 'apiChatMessages' $t.anna "?id=$($night.id)"))
    $members = @(Rows (Get-Api 'apiChatMembers' $t.ivan "?id=$($night.id)"))
    Check 'F.Борис вышел: у него группы нет, у остальных — с историей, без него в составе' `
        ($r.Status -eq 200 -and $gone -and $row.members -eq 4 -and $msgs.Count -eq 3 -and -not ($members | Where-Object { $_.id -eq $ids.boris })) `
        "$($r.Status) $(Short $r.Body), у Бориса нет: $gone, участников $($row.members), сообщений $($msgs.Count)"
    $r = Get-Api 'apiChatMessages' $t.boris "?id=$($night.id)"
    Check 'F.вышедшему переписка — 403' ($r.Status -eq 403) "$($r.Status)"
    $n = Notif $L.boris $night.id
    $na2 = Notif $L.anna $night.id
    Check 'F.цепочка вышедшего закрыта, у остальных записей не прибавилось' `
        ($nb.open -and -not $n.open -and $na2.rev -eq $na.rev -and $na2.cnt -eq $na.cnt) "открыта до $($nb.open), после $($n.open); Анна $($na.rev)→$($na2.rev)"
    $trioKey = "zzzg-$run-trio"
    $r = CreateGroup $t.ivan $trioKey @($ids.anna, $ids.boris) '' 'ZZZG тройка'
    $trio = @(Rows (Get-Api 'apiChats' $t.ivan)) | Where-Object { $_.clientId -eq $trioKey } | Select-Object -First 1
    if (-not $trio) { throw "тройки с ключом $trioKey нет: $($r.Status) $(Short $r.Body)" }
    Check 'F.безымянная группа названа участниками' ($trio.name -match 'ZZZG') "$($trio.name)"
    $r = Post-Api 'apiLeaveChat' $t.anna (Json @{ id = $trio.id })
    $row = ChatRow $t.ivan $trio.id
    Check 'F.после выхода осталось двое — по платформе диалог, но ключ на месте' ($r.Status -eq 200 -and $row.kind -eq 'dialog' -and $row.clientId -eq $trioKey) "$($r.Status) $(if ($row) { $row | ConvertTo-Json -Compress })"
    $r = Post-Api 'apiAddChatMember' $t.ivan (Json @{ id = $trio.id; userId = $ids.anna })
    $row = ChatRow $t.ivan $trio.id
    Check 'F.в бывшую группу можно добавить обратно — снова группа' ($r.Status -eq 200 -and $row.kind -eq 'group' -and $row.members -eq 3) "$($r.Status) $(Short $r.Body)"
    $null = Post-Api 'apiLeaveChat' $t.anna (Json @{ id = $trio.id })
    $null = Post-Api 'apiLeaveChat' $t.boris (Json @{ id = $trio.id })
    $r = Post-Api 'apiLeaveChat' $t.ivan (Json @{ id = $trio.id })
    $row = ChatRow $t.ivan $trio.id
    Check 'F.последним выйти нельзя — отказ словами' ((Refused $r) -and $r.Body -match 'последний' -and $row.members -eq 1) "$($r.Status) $(Short $r.Body)"

    Write-Host 'G только своя группа'
    $web = WebChat 'ZZZG веб-группа'
    $event = WebChat 'ZZZG Новый заказ'
    $r = Post-Api 'apiAddChatMessage' $t.ivan (Json @{ clientId = "zzzg-$run-dlg"; userId = $ids.vera; text = 'ZZZG диалог' })
    $dialog = (@(Rows (Get-Api 'apiChats' $t.ivan)) | Where-Object { $_.kind -eq 'dialog' -and $_.peerId -eq $ids.vera } | Select-Object -First 1).id
    foreach ($x in @(@{ n = 'группа из веба'; id = $web }, @{ n = 'чат-событие'; id = $event }, @{ n = 'диалог'; id = $dialog })) {
        $ra = Post-Api 'apiAddChatMember' $t.ivan (Json @{ id = $x.id; userId = $ids.gleb })
        $rl = Post-Api 'apiLeaveChat' $t.ivan (Json @{ id = $x.id })
        $still = ChatRow $t.ivan $x.id
        Check "G.$($x.n): добавить и выйти — отказ словами" `
            ($x.id -and (Refused $ra) -and $ra.Body -match 'веб-клиенте' -and (Refused $rl) -and $rl.Body -match 'веб-клиенте' -and $still) `
            "чат $($x.id): $($ra.Status) $(Short $ra.Body) / $($rl.Status)"
    }
    $ra = Post-Api 'apiAddChatMember' $t.stranger (Json @{ id = $night.id; userId = $ids.stranger })
    $rl = Post-Api 'apiLeaveChat' $t.stranger (Json @{ id = $night.id })
    Check 'G.не-участнику добавить и выйти — 403 forbidden' ($ra.Status -eq 403 -and $ra.Body -match 'forbidden' -and $rl.Status -eq 403) "$($ra.Status) $(Short $ra.Body) / $($rl.Status)"

    Write-Host 'I ключ телефона в списке'
    $rows = @(Rows (Get-Api 'apiChats' $t.ivan))
    $phone = @($rows | Where-Object { $_.clientId } | ForEach-Object { $_.id })
    $foreign = @($rows | Where-Object { $_.id -in @($web, $event, $dialog) -and $_.clientId })
    Check 'I.clientId — только у групп, созданных с телефона' `
        ($night.id -in $phone -and $trio.id -in $phone -and @($rows | Where-Object { $_.id -in @($web, $event, $dialog) }).Count -eq 3 -and $foreign.Count -eq 0) `
        "с ключом: $($phone -join ','); чужие с ключом: $($foreign.Count)"

    Write-Host 'M состав'
    $members = @(Rows (Get-Api 'apiChatMembers' $t.vera "?id=$($night.id)"))
    $anna = $members | Where-Object { $_.id -eq $ids.anna }
    Check 'M.состав по имени с подсказкой «кто это»' `
        ($members.Count -eq 4 -and $anna.name -match 'Анна' -and $anna.hint -eq 'ZZZG Директор · ZZZ магазин набора' -and (($members | ForEach-Object { $_.name }) -join '|') -eq ((($members | ForEach-Object { $_.name }) | Sort-Object) -join '|')) `
        (Short (Json $members))
    $r = Get-Api 'apiChatMembers' $t.stranger "?id=$($night.id)"
    Check 'M.не-участнику — 403' ($r.Status -eq 403 -and $r.Body -match 'forbidden') "$($r.Status) $(Short $r.Body)"
    $r = Get-Api 'apiChatMembers' $t.ivan "?id=$($ids.role)"
    Check 'M.ролевой чат — 403' ($ids.role -and $r.Status -eq 403) "роль $($ids.role): $($r.Status) $(Short $r.Body)"
} catch {
    $crashed = $_.Exception.Message
    Write-Host "сценарий прерван: $crashed"
} finally {
    if ($chatTouched) { try {
        $v = if ($chatWas) { 'TRUE' } else { 'NULL' }
        $null = Eval "StoreTask.chatEnabled() <- $v; APPLY; EXPORT JSON FROM c = System.canceled();"
    } catch { $fails.Add("возврат флага чата: $($_.Exception.Message)") } }
    if (-not $KeepData) { try {
        $c = Eval $cleanup
        if ($c.bad -or $c.leftUsers -or $c.leftChats) {
            $fails.Add("уборка: $($c.bad) учёток осталось $($c.leftUsers), групп $($c.leftChats)")
        }
    } catch { $fails.Add("уборка: $($_.Exception.Message)") } }
}
if ($crashed) { $fails.Add("сценарий прерван: $crashed") }

Exit-WithResult
