import 'dart:typed_data';

import '../../models/place.dart';
import '../../models/task.dart';
import '../../models/task_status.dart';
import '../api_client.dart';

/// Сколько задач просить у сервера за один запрос (#37346). Двести строк — ответ
/// порядка 150 КБ против 1,4 МБ за две тысячи задач одним куском: доезжает по плохой
/// сети за один таймаут, а обычный список (десятки задач) по-прежнему укладывается в
/// единственный запрос.
const tasksPageSize = 200;

/// Задачи: список и статусы, взятие из пула (#36836), подписка (#37136), рождённые на
/// телефоне (#36716), снимки задачи (#36914), решение по сданной задаче (#37158).
extension TaskApi on ApiClient {
  /// Fetches the open tasks assigned to the signed-in user. The server filters by
  /// `currentUser()`, so what arrives is already this person's list.
  ///
  /// Место выдачу НЕ сужает (#36837): сервер отдаёт всё назначенное, а «здесь или не
  /// здесь» телефон решает сам ([TaskView.elsewhere]). Координаты и [objectId] всё же
  /// уезжают: по ним сервер считает `distance` каждой строки и ведёт гео-журнал.
  ///
  /// Список приходит страницами — см. [_fetchTaskPages].
  Future<List<Task>> fetchTasks(
      {double? lat, double? lon, String? objectId}) async {
    final params = {
      if (lat != null) 'lat': '$lat',
      if (lon != null) 'lon': '$lon',
      if (objectId != null && objectId.isNotEmpty) 'objectId': objectId,
      'limit': '$tasksPageSize',
    };
    return _fetchTaskPages(params);
  }

  /// Архив закрытых задач — «Выполненные» (15.10): выполненные и отменённые за
  /// последние 30 дней, где человек участник. Координаты не нужны: архив не
  /// сортируется по расстоянию и на «здесь/не здесь» не делится — смотреть
  /// закрытое можно отовсюду.
  Future<List<Task>> fetchArchiveTasks() async =>
      _fetchTaskPages({'archive': '1', 'limit': '$tasksPageSize'});

  /// Одна задача по id (ST-номеру или UUID рождённой на телефоне) — любым статусом,
  /// включая закрытую: переход из уведомления по задаче, которой нет в кэше, —
  /// закрытая исчезает из выдачи в момент закрытия, а запись в ленте живёт 30 дней.
  /// null — задачи нет или человек в ней не участвует.
  Future<Task?> fetchTaskById(String taskId) async {
    final r = await get(exec('apiTasks', {'taskId': taskId}));
    final page = decodeList(r.bodyBytes);
    return page.isEmpty ? null : Task.fromJson(page.first);
  }

  /// Страницы apiTasks одним циклом (#37346): по [tasksPageSize] строк, следующая —
  /// за `cursor` последней строки предыдущей, пока не придёт неполная. Наружу —
  /// только весь список: страница, которая не доехала, роняет вызов целиком, и до
  /// замены кэша (`replaceTasks`) дело не доходит — половины списка в кэше не
  /// бывает.
  Future<List<Task>> _fetchTaskPages(Map<String, String> params) async {
    final tasks = <Task>[];
    Object? after;
    while (true) {
      final r = await get(
          exec('apiTasks', {...params, if (after != null) 'after': '$after'}));
      final page = decodeList(r.bodyBytes);
      tasks.addAll(page.map(Task.fromJson));
      final cursor = page.isEmpty ? null : page.last['cursor'];
      if (cursor == null || page.length < tasksPageSize) return tasks;
      // курсор обязан двигаться: сервер, отдающий одну и ту же страницу, иначе держал
      // бы телефон в этом цикле, пока не кончится память
      if (cursor == after) throw ApiException('Список задач: страница повторилась');
      after = cursor;
    }
  }

  // --- объекты и статусы ---

  /// Which objects are near a point, nearest first.
  ///
  /// When nothing is inside the server's radius the answer still carries one object — the
  /// nearest there is, marked `far` — so «рядом объектов с координатами нет» and
  /// «до ближайшего 12 км» stay two different answers instead of one empty list. An empty
  /// list therefore means the first of those; an empty *body* (which lsFusion sends when
  /// the coordinates are missing) means neither, and is never asked for here: this is
  /// called with a fix in hand or not at all.
  Future<List<NearbyObject>> fetchNearbyObjects(double lat, double lon) async {
    final r = await get(
      exec('apiNearbyObjects', {'lat': '$lat', 'lon': '$lon'}),
      timeout: ApiTimeouts.nearby,
    );
    return decodeList(r.bodyBytes).map(NearbyObject.fromJson).toList();
  }

  Future<List<TaskStatus>> fetchStatuses() async {
    final r = await get(exec('apiStatuses'));
    return decodeList(r.bodyBytes).map(TaskStatus.fromJson).toList();
  }

  /// [madeAt] здесь и у остальных действий из очереди — см. [ApiClient.postJson].
  Future<void> setStatus(String id, String statusId, {String? madeAt}) =>
      postJson('apiSetStatus', {'id': id, 'statusId': statusId}, madeAt: madeAt);

  // --- взятие задачи из пула подразделения (#36836) ---

  /// Взять задачу на себя. null — принято (в том числе повтор своего же взятия и
  /// no-op по уже закрытой), [TakeRefusal] — задачу держит другой или в праве
  /// отказано; прочие статусы — исключение, как у любой ручки.
  Future<TakeRefusal?> takeTask(String id, {String? madeAt}) =>
      _takeCall('apiTakeTask', id, madeAt);

  /// Вернуть задачу в пул. Те же исходы; несуществующий id и ничья задача отвечают
  /// пустым 200 — очередь ретраит снятие и не должна на них застревать.
  Future<TakeRefusal?> releaseTask(String id, {String? madeAt}) =>
      _takeCall('apiReleaseTask', id, madeAt);

  Future<TakeRefusal?> _takeCall(
      String action, String id, String? madeAt) async {
    final r = await postJson(action, {'id': id},
        accept: const {403, 409}, madeAt: madeAt);
    if (r.statusCode < 400) return null;
    return TakeRefusal.fromJson(r.statusCode, ApiClient.refusalJson(r));
  }

  // --- подписка на задачу (#37136) ---

  /// Следить за задачей. null — принято (в том числе повтор уже принятой подписки и
  /// no-op по закрытой задаче); строка — отказ по существу (403: задача больше не видна),
  /// который от повтора не изменится: очередь по нему снимает строку и говорит человеку,
  /// а не ретраит вечно. Прочие статусы — исключение, как у любой ручки.
  Future<String?> followTask(String id) async {
    final r = await postJson('apiFollowTask', {'id': id}, accept: const {403});
    if (r.statusCode < 400) return null;
    final human = ApiClient.refusalText(r);
    return human.isEmpty ? 'Нет доступа к задаче' : human;
  }

  /// Перестать следить. Отказов по существу у ручки нет: не подписан (и несуществующий
  /// id) — тот же пустой 200, поэтому ретрай уже принятой отписки безопасен.
  Future<void> unfollowTask(String id) =>
      postJson('apiUnfollowTask', {'id': id});

  // --- решение по сданной задаче (#37158) ---

  /// Принять результат. null — принято (в том числе повтор своего [clientId]: ретрай с
  /// потерянным ответом сервер узнаёт по ключу), [DecisionConflict] — решение успел
  /// принять другой. Прочие отказы — исключение, как у любой ручки.
  Future<DecisionConflict?> acceptTask(String id, String clientId,
          {String? madeAt}) =>
      _decide('apiAcceptTask', {'id': id, 'clientId': clientId}, madeAt);

  /// Вернуть на доработку с причиной — те же исходы. Причина обязательна: без неё
  /// сервер отказывает, и экран пустой возврат не отправляет вовсе.
  Future<DecisionConflict?> returnTask(
          String id, String clientId, String reason, {String? madeAt}) =>
      _decide('apiReturnTask',
          {'id': id, 'clientId': clientId, 'reason': reason}, madeAt);

  Future<DecisionConflict?> _decide(
      String action, Map<String, dynamic> body, String? madeAt) async {
    final r =
        await postJson(action, body, accept: const {409}, madeAt: madeAt);
    if (r.statusCode < 400) return null;
    return DecisionConflict.fromJson(ApiClient.refusalJson(r));
  }

  // --- задачи, рождённые на телефоне, и файлы задачи ---

  /// Создать задачу, рождённую на телефоне (#36716). Тело — отложенный payload из
  /// task_outbox: clientId (UUID, на нём держится идемпотентность повторов), typeId,
  /// objectId, name и опциональные created/deadline/priorityId/description/assigneeId/
  /// templateId/requirePhoto. Снимки автора едут следом, своей ручкой (#36914). Повтор
  /// уже созданного clientId — тот же 200 без тела, поэтому ретраи безопасны.
  Future<void> createTask(Map<String, dynamic> body, {String? madeAt}) =>
      postJson('apiCreateTask', body, madeAt: madeAt);

  /// Создать задачу из сообщения чата (#37441): то же тело, что у [createTask],
  /// плюс messageId — по нему сервер кладёт текст и фото сообщения в задачу
  /// (sourceMessage) и отвечает в чат «Создана задача ST…». Идемпотентность та же
  /// (clientId), поэтому ретраи очереди безопасны и здесь.
  Future<void> createTaskFromMessage(Map<String, dynamic> body,
          {String? madeAt}) =>
      postJson('apiCreateTaskFromMessage', body,
          timeout: ApiTimeouts.normal, madeAt: madeAt);

  /// Приложить снимок к самой задаче — без комментария (#36914). Одна ручка на оба
  /// места: кадры, снятые при создании (уезжают следом за apiCreateTask), и дозагрузка
  /// к задаче, которая давно на сервере. clientId — ключ идемпотентности: повтор уже
  /// принятого снимка сервер отвечает пустым 200, поэтому ретрай очереди безопасен.
  /// Тайм-аут — загрузочный: base64 на канале дальнего магазина в общие двадцать
  /// секунд не укладывается.
  Future<void> addTaskFile(String taskId, String clientId, String photoBase64,
          {String? madeAt}) =>
      postJson(
          'apiAddTaskFile',
          {'id': taskId, 'clientId': clientId, 'photo': photoBase64},
          timeout: ApiTimeouts.upload,
          madeAt: madeAt);

  /// Файл задачи по id (#36844, общая ручка с файлами задачи #36842): миниатюра для
  /// ленты или полный размер по явному тапу. Сырые байты, не base64 — см. apiTaskFile.
  Future<Uint8List> fetchTaskFile(String fileId, {bool thumb = false}) async {
    final r = await get(
      exec('apiTaskFile', {'id': fileId, if (thumb) 'thumb': '1'}),
      timeout: thumb ? ApiTimeouts.normal : ApiTimeouts.slow,
    );
    return r.bodyBytes;
  }
}
