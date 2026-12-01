import 'dart:async';
import 'dart:io';

import 'package:http/http.dart' as http;

import 'api_client.dart';
import 'local_db.dart';

/// Очередь отправки, показанная человеку (#36916): что именно ждёт сети, по-людски.
///
/// «Операция» здесь — не строка очереди, а то, что человек сделал: заполненный бланк —
/// одна операция, сколько бы ответов и фото в нём ни лежало. Экран «Не отправлено» и
/// счётчик в шапке считают одни и те же операции — числа обязаны сходиться.
///
/// Причины неудач пишутся контроллерами дренажа под ключом `вид:задача`
/// ([noteSyncFailure]) и подбираются сюда при сборке; причины уехавших операций
/// вычищаются здесь же ([QueueDao.pruneSyncErrors]) — успешный дожим никакого
/// «успеха» не пишет, он просто опустошает очередь.

/// Виды операций — они же префиксы ключей sync_errors.
class UnsentKind {
  static const create = 'create'; // создание задачи (task_outbox)
  static const fill = 'fill'; // бланк: ответы, фото, итог, старт/финиш
  static const simple = 'simple'; // выполнение поручения: фото, комментарий, финиш
  static const status = 'status'; // смена статуса (outbox)
  static const take = 'take'; // взятие/возврат (take_outbox)
  static const watch = 'watch'; // подписка/отписка (watch_outbox, #37136)
  static const decision = 'decision'; // принять/вернуть (decision_outbox, #37158)
  static const comment = 'comment'; // сообщения ленты (comment_outbox)
  static const file = 'file'; // фото к задаче (task_file_outbox)
  static const chat = 'chat'; // сообщения чата (chat_outbox, #37369)
}

/// Одна ожидающая операция — строка экрана «Не отправлено».
class UnsentOp {
  final String kind; // из [UnsentKind]
  final String taskId;
  final String title; // имя задачи — якорь, по которому человек её узнаёт
  final String detail; // что именно ждёт: «Бланк: 12 ответов, 3 фото»
  final DateTime? queuedAt; // самая ранняя постановка в очередь
  final String? error; // причина последней неудачи, если была

  /// Последняя неудача — ОТВЕТ сервера, а не обрыв связи (#37349). Такая операция
  /// сама уже не уедет (сервер отвечает отказом каждый раз), и ей на экране
  /// показывают «Убрать из очереди»; ждущая сети уедет сама — ей убирать нечего.
  final bool refused;
  const UnsentOp({
    required this.kind,
    required this.taskId,
    required this.title,
    required this.detail,
    this.queuedAt,
    this.error,
    this.refused = false,
  });

  String get key => '$kind:$taskId';
}

/// Обрыв связи — неудача, за которой ответа сервера не было: сокет, таймаут, TLS,
/// соединение, оборванное посреди ответа, или страница веб-клиента о том, что сервер
/// приложений лежит ([ApiException.unavailable]). Только она делает телефон
/// «офлайн»; ответ не той формы и ошибка самого приложения связи не касаются — их
/// видно отдельной причиной, и они пишутся в журнал ошибок.
bool isNetworkFailure(Object e) {
  // сервер ответил — чем бы ни было, это не обрыв (текст ниже мог бы обмануть); кроме
  // ответа за лежащий сервер приложений: связи с ним нет так же, как без сети
  if (e is ApiException) return e.unavailable;
  if (e is SessionExpiredException) return false;
  if (e is SocketException ||
      e is TimeoutException ||
      e is TlsException ||
      e is HttpException ||
      e is OSError ||
      e is http.ClientException) {
    return true;
  }
  // обёртки платформ без типа — обрыв читается по тексту: «ClientException with
  // SocketException: … errno = 101» стояла баннером главной
  final s = '$e';
  return s.contains('SocketException') ||
      s.contains('ClientException') ||
      s.contains('Connection');
}

/// Начало плашки «связи нет»: у телефона нет сети — «Офлайн»; сеть есть, а сервер лежит
/// (OutboxDrain.serverDown) — «Сервер недоступен»: искать причину в своём телефоне
/// человеку незачем.
String offlineLead(bool serverDown) =>
    serverDown ? 'Сервер недоступен' : 'Офлайн';

/// Человеческий текст причины — то, что видит человек в поле, а не код HTTP.
/// Отказ сервера (ApiException.refusal) — его словами: строку сервер не примет и
/// дальше, и человек решает, убрать ли её. Сбой сервера (5xx) — отдельно: строка
/// уедет, когда сервер оживёт. Таймаут и обрыв связи различаются, потому что зовут
/// к разным действиям (ждать сервер / искать сеть). Остальное — ошибка приложения:
/// исключение уже в журнале ошибок, человеку его строка ничего не скажет.
String syncFailureText(Object e) {
  if (e is ApiException) {
    if (e.refusal) return 'Отклонено сервером: ${e.message}';
    // «HTTP 500» страницы веб-клиента говорит только «сломалось», а дело в том, что
    // сервера нет: строка уедет, когда он поднимется
    return e.unavailable ? 'Сервер недоступен' : 'Сбой сервера: ${e.message}';
  }
  if (e is TimeoutException) return 'Сервер не ответил';
  if (e is FileSystemException) return 'Файл недоступен на устройстве';
  if (e is SessionExpiredException) return '$e';
  if (isNetworkFailure(e)) return 'Нет сети';
  // сервер за прокси ответил не-JSON (страница ошибки) — парсер падает FormatException
  if (e is FormatException) return 'Непонятный ответ сервера';
  return 'Ошибка приложения — записана в журнал';
}

/// Та же причина для строки со своим зачином — «Не принято: …», «Не удалось
/// завершить: …»: отказ сервера — его словами, без «Отклонено сервером», остальное —
/// как в [syncFailureText], а не строкой исполняющей среды.
String failureReason(Object e) =>
    e is ApiException && e.refusal ? e.message : syncFailureText(e);

/// Почему экран не загрузился, когда показать нечего: отказ и сбой сервера — как в
/// [failureReason]; обрыв связи — [offline], словами экрана про кэш, которого нет.
/// Ответ не той формы — не обрыв: «нет данных офлайн» при живой связи было бы
/// неправдой и отправило бы человека искать сеть.
String loadFailureText(Object failure, {required String offline}) =>
    isNetworkFailure(failure) ? offline : failureReason(failure);

/// Записать причину неудачи операции. Молчит про ошибки записи: база могла
/// закрыться под дренажем (выход из аккаунта), и причину честнее потерять, чем
/// уронить unawaited-цепочку. Отказ сервера помечается флагом: он решает, будет ли
/// у операции «Убрать из очереди» (#37349). Сбой сервера — нет: на тот же запрос
/// ожившему серверу есть что ответить.
Future<void> noteSyncFailure(
    LocalDb db, String kind, String taskId, Object error) async {
  try {
    await db.queues.saveSyncError('$kind:$taskId', syncFailureText(error),
        DateTime.now().toIso8601String(),
        refused: error is ApiException && error.refusal);
  } catch (_) {}
}

/// Убрать отклонённую операцию из очереди (#37349) — решение человека, прочитавшего
/// причину: «Бланк заполняет другой» не изменится, и хвост лежал бы в «Не
/// отправлено» вечно. Удаляются строки этой операции (и файлы неснятых кадров с
/// диска); кэши — бланк, лента, задача — остаются. Отклонённое создание задачи
/// убирается вместе с самой задачей ([QueueDao.forgetTask]) — её очереди без
/// создания не имеют смысла. Сеть-ждущие операции так убирать нельзя, и экран их
/// не предлагает.
Future<void> discardUnsentOp(LocalDb db, UnsentOp op) async {
  final paths = op.kind == UnsentKind.create
      ? await db.queues.forgetTask(op.taskId)
      : op.kind == UnsentKind.chat
          // у чата своя адресация (id чата или «u<userId>») и свои файлы — фото
          // сообщений лежат в каталоге чата, а не задачи
          ? await db.chats.discardOutboxRows(op.taskId)
          : await db.queues.discardOpRows(op.kind, op.taskId);
  for (final path in paths) {
    try {
      await File(path).delete();
    } catch (_) {}
  }
}

/// Собрать текущую очередь отправки списком операций, старейшие первыми, с
/// причинами последних неудач. Попутно вычищает причины уехавших операций.
Future<List<UnsentOp>> loadUnsentOps(LocalDb db) async {
  final tasks = await db.tasks.getTasks();
  final names = <String, String>{};
  for (final t in tasks) {
    final label = t.name ?? t.object ?? t.id;
    names[t.id] = label;
    final cid = t.clientId;
    if (cid != null) names[cid] = label;
  }
  String titleOf(String taskId) => names[taskId] ?? 'Задача $taskId';

  DateTime? at(Object? iso) =>
      iso == null ? null : DateTime.tryParse(iso as String);
  DateTime? earliest(Iterable<DateTime?> times) {
    DateTime? min;
    for (final t in times) {
      if (t != null && (min == null || t.isBefore(min))) min = t;
    }
    return min;
  }

  final ops = <UnsentOp>[];

  // создания задач — своей строкой: «создать задачу» человек делал отдельным жестом
  final creating = await db.queues.getCreateTaskIds();
  for (final id in creating) {
    final entry = await db.queues.getCreateEntry(id);
    ops.add(UnsentOp(
      kind: UnsentKind.create,
      taskId: id,
      title: titleOf(id),
      detail: 'Создание задачи',
      queuedAt: at(entry?['createdAt']),
    ));
  }

  // бланки: ответы + ячейки + фото + итог + отложенные старт/финиш одной строкой
  final lifecycle = await db.queues.getLifecycleTaskIds();
  for (final id in lifecycle) {
    final fields = await db.fill.getFieldOutbox(id);
    final cells = await db.fill.getCellOutbox(id);
    final rowOps = await db.fill.getRowOutbox(id);
    final photos = await db.fill.getPendingFillPhotos(id);
    final photoDeletes = await db.fill.getPhotoDeletes(id);
    final resolution = await db.fill.getResolutionEntry(id);
    final start = await db.queues.getStartEntry(id);
    final finish = await db.queues.getFinishEntry(id);
    final answers = fields.length + cells.length;
    if (answers == 0 &&
        rowOps.isEmpty &&
        photos.isEmpty &&
        photoDeletes.isEmpty &&
        resolution == null &&
        start == null &&
        finish == null) {
      continue; // в жизненном цикле только создание — строка уже добавлена выше
    }
    final parts = <String>[
      if (answers > 0) _count(answers, 'ответ', 'ответа', 'ответов'),
      // состав строк таблицы (#36943) — не «ответ», а правка самой таблицы: человек
      // добавил позицию, которой в бланке не было, и это отдельное неотправленное дело
      if (rowOps.isNotEmpty)
        _count(rowOps.length, 'строка', 'строки', 'строк'),
      if (photos.isNotEmpty) '${photos.length} фото',
      // удаление кадра — такая же неотправленная правка, как и сам кадр (#36946)
      if (photoDeletes.isNotEmpty)
        '${_count(photoDeletes.length, 'удаление', 'удаления', 'удалений')} фото',
      if (resolution != null) 'итог',
      if (start != null) 'начало работы',
      if (finish != null) 'завершение',
    ];
    ops.add(UnsentOp(
      kind: UnsentKind.fill,
      taskId: id,
      title: titleOf(id),
      detail: 'Бланк: ${parts.join(', ')}',
      queuedAt: earliest([
        for (final r in [
          ...fields,
          ...rowOps,
          ...cells,
          ...photos,
          ...photoDeletes
        ])
          at(r['createdAt']),
        at(resolution?['createdAt']),
        at(start?['createdAt']),
        at(finish?['createdAt']),
      ]),
    ));
  }

  // выполнение поручения: фото + комментарий + отложенные старт/финиш одной строкой
  for (final id in await db.simple.getSimpleQueueTaskIds()) {
    final photos = await db.simple.getPendingSimplePhotos(id);
    final photoDeletes = await db.simple.getSimplePhotoDeletes(id);
    final comment = await db.simple.getSimpleComment(id);
    final start = await db.simple.getSimpleStartEntry(id);
    final finish = await db.simple.getSimpleFinishEntry(id);
    final parts = <String>[
      if (photos.isNotEmpty) '${photos.length} фото',
      if (photoDeletes.isNotEmpty)
        '${_count(photoDeletes.length, 'удаление', 'удаления', 'удалений')} фото',
      if (comment != null) 'комментарий',
      if (start != null) 'начало работы',
      if (finish != null) 'завершение',
    ];
    if (parts.isEmpty) continue;
    ops.add(UnsentOp(
      kind: UnsentKind.simple,
      taskId: id,
      title: titleOf(id),
      detail: 'Выполнение: ${parts.join(', ')}',
      queuedAt: earliest([
        for (final r in [...photos, ...photoDeletes]) at(r['createdAt']),
        at(comment?['createdAt']),
        at(start?['createdAt']),
        at(finish?['createdAt']),
      ]),
    ));
  }

  // смены статуса
  for (final e in (await db.tasks.getOutbox()).values) {
    ops.add(UnsentOp(
      kind: UnsentKind.status,
      taskId: e.taskId,
      title: titleOf(e.taskId),
      detail: e.statusName == null
          ? 'Смена статуса'
          : 'Статус → «${e.statusName}»',
      queuedAt: at(e.createdAt),
    ));
  }

  // взятия и возвраты
  for (final r in await db.tasks.getTakeOutbox()) {
    final id = r['taskId'] as String;
    ops.add(UnsentOp(
      kind: UnsentKind.take,
      taskId: id,
      title: titleOf(id),
      detail: r['action'] == 'take' ? 'Взять на себя' : 'Вернуть в пул',
      queuedAt: at(r['createdAt']),
    ));
  }

  // подписки и отписки (#37136)
  for (final r in await db.tasks.getWatchOutbox()) {
    final id = r['taskId'] as String;
    ops.add(UnsentOp(
      kind: UnsentKind.watch,
      taskId: id,
      title: titleOf(id),
      detail: r['action'] == 'follow'
          ? 'Следить за задачей'
          : 'Не следить за задачей',
      queuedAt: at(r['createdAt']),
    ));
  }

  // решения по сданным задачам (#37158)
  for (final r in await db.tasks.getDecisionOutbox()) {
    final id = r['taskId'] as String;
    ops.add(UnsentOp(
      kind: UnsentKind.decision,
      taskId: id,
      title: titleOf(id),
      detail: r['action'] == 'accept'
          ? 'Принять результат'
          : 'Вернуть на доработку',
      queuedAt: at(r['createdAt']),
    ));
  }

  // сообщения ленты — по задаче, сколько бы их ни было
  final commentRows = await db.comments.getAllCommentOutbox();
  final byTask = <String, List<Map<String, Object?>>>{};
  for (final r in commentRows) {
    byTask.putIfAbsent(r['taskId'] as String, () => []).add(r);
  }
  for (final e in byTask.entries) {
    ops.add(UnsentOp(
      kind: UnsentKind.comment,
      taskId: e.key,
      title: titleOf(e.key),
      detail: _count(e.value.length, 'сообщение', 'сообщения', 'сообщений'),
      queuedAt: earliest([for (final r in e.value) at(r['createdAt'])]),
    ));
  }

  // снимки, досланные к задаче
  final fileRows = await db.queues.getAllTaskFileOutbox();
  final filesByTask = <String, List<Map<String, Object?>>>{};
  for (final r in fileRows) {
    filesByTask.putIfAbsent(r['taskId'] as String, () => []).add(r);
  }
  for (final e in filesByTask.entries) {
    ops.add(UnsentOp(
      kind: UnsentKind.file,
      taskId: e.key,
      title: titleOf(e.key),
      detail: '${e.value.length} фото к задаче',
      queuedAt: earliest([for (final r in e.value) at(r['createdAt'])]),
    ));
  }

  // сообщения чатов — по переписке, сколько бы их ни было (#37369). Якорь — не
  // задача, а сам чат: имя из кэша списка, у диалога без связи — из кэша коллег
  final chatRows = await db.chats.getAllOutbox();
  final byChat = <String, List<Map<String, Object?>>>{};
  for (final r in chatRows) {
    final key = chatOutboxKey(r['chatId'] as int?, r['userId'] as int? ?? 0);
    byChat.putIfAbsent(key, () => []).add(r);
  }
  for (final e in byChat.entries) {
    final key = e.key;
    final byUser = key.startsWith('u');
    final id = int.tryParse(byUser ? key.substring(1) : key);
    final String title;
    if (id == null) {
      title = 'Чат';
    } else if (byUser) {
      title = (await db.chats.getContact(id))?.name ?? 'Новый диалог';
    } else {
      title = (await db.chats.getChat(id))?.name ?? 'Чат';
    }
    ops.add(UnsentOp(
      kind: UnsentKind.chat,
      taskId: key,
      title: title,
      detail: _count(e.value.length, 'сообщение', 'сообщения', 'сообщений'),
      queuedAt: earliest([for (final r in e.value) at(r['createdAt'])]),
    ));
  }

  // причины последних неудач — к своим операциям; причины уехавших вычищаются
  final errors = await db.queues.getSyncErrors();
  await db.queues.pruneSyncErrors({for (final o in ops) o.key});
  final result = [
    for (final o in ops)
      errors.containsKey(o.key)
          ? UnsentOp(
              kind: o.kind,
              taskId: o.taskId,
              title: o.title,
              detail: o.detail,
              queuedAt: o.queuedAt,
              error: errors[o.key]!.message,
              refused: errors[o.key]!.refused,
            )
          : o
  ];

  // старейшие первыми — это очередь, и читается она как очередь; без времени — в конец
  result.sort((a, b) {
    final x = a.queuedAt, y = b.queuedAt;
    if (x == null) return y == null ? 0 : 1;
    if (y == null) return -1;
    return x.compareTo(y);
  });
  return result;
}

/// «1 ответ, 2 ответа, 5 ответов» — счётные формы русского.
String _count(int n, String one, String few, String many) {
  final mod100 = n % 100, mod10 = n % 10;
  final String form;
  if (mod100 >= 11 && mod100 <= 14) {
    form = many;
  } else if (mod10 == 1) {
    form = one;
  } else if (mod10 >= 2 && mod10 <= 4) {
    form = few;
  } else {
    form = many;
  }
  return '$n $form';
}
