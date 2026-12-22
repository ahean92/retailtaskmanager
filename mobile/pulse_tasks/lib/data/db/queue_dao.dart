import 'dart:convert';

import 'package:sqflite/sqflite.dart';

import '../../models/task.dart';

import 'simple_dao.dart';

/// Жизненный цикл задачи, рождённой на телефоне (#36716): создание, старт,
/// завершение, снимки к задаче (#36914) — и всё, что про «ждёт отправки» по
/// задаче в целом: множество задач с очередями, счётчик неотправленного и
/// причины последних неудач (#36916).
class QueueDao {
  QueueDao(this._db, {required SimpleDao simple}) : _simple = simple;

  final Database _db;

  /// Старт поручения лежит в своей очереди — спросить о нём можно только её.
  final SimpleDao _simple;

  /// Строки всех очередей, ещё не подтверждённые сервером: статусы, ответы, ячейки,
  /// итог, снимки и их удаления, лента, чат, поручения. Человеку это число не
  /// показывается — он видит операции «Не отправлено» (loadUnsentOps), где заполненный
  /// бланк — одна строка. Здесь — «очереди пусты или нет» для проверок.
  Future<int> pendingChanges() async {
    final r = await _db.rawQuery('''
      SELECT (SELECT COUNT(*) FROM outbox)
           + (SELECT COUNT(*) FROM fill_outbox)
           + (SELECT COUNT(*) FROM fill_cell_outbox)
           + (SELECT COUNT(*) FROM fill_row_outbox)
           + (SELECT COUNT(*) FROM fill_resolution)
           + (SELECT COUNT(*) FROM fill_photos WHERE uploaded = 0)
           + (SELECT COUNT(*) FROM fill_photo_deletes)
           + (SELECT COUNT(*) FROM task_outbox)
           + (SELECT COUNT(*) FROM start_outbox)
           + (SELECT COUNT(*) FROM finish_outbox)
           + (SELECT COUNT(*) FROM take_outbox)
           + (SELECT COUNT(*) FROM watch_outbox)
           + (SELECT COUNT(*) FROM decision_outbox)
           + (SELECT COUNT(*) FROM comment_outbox)
           + (SELECT COUNT(*) FROM task_file_outbox)
           + (SELECT COUNT(*) FROM chat_outbox)
           + (SELECT COUNT(*) FROM simple_photos WHERE uploaded = 0)
           + (SELECT COUNT(*) FROM simple_photo_deletes)
           + (SELECT COUNT(*) FROM simple_comment_outbox)
           + (SELECT COUNT(*) FROM simple_start_outbox)
           + (SELECT COUNT(*) FROM simple_finish_outbox) AS pending''');
    return (r.first['pending'] as int?) ?? 0;
  }

  /// Everything a new offline task needs, in one transaction: the visible list row,
  /// the queued apiCreateTask body and — for a template preset — the queued start plus
  /// a fill cache seeded from the preloaded template, so the form opens with no server
  /// anywhere near. Half of this committed and half not would be a task that can be
  /// seen but not synced, or synced but not seen.
  /// [photos] — снятые при создании кадры (#36914), парами «clientId файла → путь».
  /// Ложатся в ту же транзакцию: задача, у которой в списке нарисованы три снимка, но
  /// в очереди их нет, — ровно та потеря, ради которой всё это одной транзакцией.
  Future<void> createLocalTask(
    Task task, {
    required String payloadJson,
    Map<String, String> photos = const {},
    required String createdAtIso,
    bool queueStart = false,
    double? startLat,
    double? startLon,
    String? seedFieldsJson,
    String? seedOptionsJson,
    String? seedColumnsJson,
    String? seedInfoJson,
  }) async {
    await _db.transaction((txn) async {
      await txn.insert('tasks', task.toMap(),
          conflictAlgorithm: ConflictAlgorithm.replace);
      await txn.insert(
        'task_outbox',
        {
          'clientId': task.id,
          'payload': payloadJson,
          'createdAt': createdAtIso,
        },
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
      for (final e in photos.entries) {
        await txn.insert(
          'task_file_outbox',
          {
            'clientId': e.key,
            'taskId': task.id,
            'path': e.value,
            'createdAt': createdAtIso,
          },
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
      }
      if (queueStart) {
        await txn.insert(
          'start_outbox',
          {
            'taskId': task.id,
            'createdAt': createdAtIso,
            'lat': startLat,
            'lon': startLon,
          },
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
      }
      if (seedFieldsJson != null) {
        await txn.insert(
          'fill_cache',
          {
            'taskId': task.id,
            'fieldsJson': seedFieldsJson,
            'optionsJson': seedOptionsJson ?? '[]',
            'infoJson': seedInfoJson ?? '{}',
            'columnsJson': seedColumnsJson ?? '[]',
            'rowsJson': '[]',
            'fetchedAt': createdAtIso,
          },
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
      }
    });
  }

  /// The queued apiCreateTask of one task, or null once it has gone up.
  Future<Map<String, Object?>?> getCreateEntry(String taskId) async {
    final rows = await _db
        .query('task_outbox', where: 'clientId = ?', whereArgs: [taskId]);
    return rows.isEmpty ? null : rows.first;
  }

  Future<void> dequeueCreate(String taskId) async {
    await _db
        .delete('task_outbox', where: 'clientId = ?', whereArgs: [taskId]);
  }

  /// Tasks whose creation is still queued — the rows replaceTasks keeps and the statuses
  /// syncOutbox must hold back (a status change cannot overtake the task itself).
  Future<Set<String>> getCreateTaskIds() async {
    final rows = await _db.query('task_outbox', columns: ['clientId']);
    return {for (final r in rows) r['clientId'] as String};
  }

  Future<bool> hasStart(String taskId) async {
    final rows = await _db
        .query('start_outbox', where: 'taskId = ?', whereArgs: [taskId]);
    return rows.isNotEmpty;
  }

  /// Кадр в очередь: снятый при создании — вместе с задачей (см. [createLocalTask]),
  /// досланный к готовой задаче — этим методом. [clientId] рождается вместе со
  /// снимком: по нему сервер узнаёт повтор, поэтому ретрай не двоит кадр на задаче.
  Future<void> enqueueTaskFile(String clientId, String taskId,
      {required String path, required String createdAtIso}) async {
    await _db.insert(
      'task_file_outbox',
      {
        'clientId': clientId,
        'taskId': taskId,
        'path': path,
        'createdAt': createdAtIso,
      },
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  /// Неотправленные снимки одной задачи, старейший первым — карточка рисует их
  /// «ожидает отправки» тем же виджетом, что и приехавшие с сервера.
  Future<List<Map<String, Object?>>> getTaskFileOutbox(String taskId) {
    return _db.query('task_file_outbox',
        where: 'taskId = ?', whereArgs: [taskId], orderBy: 'createdAt ASC');
  }

  /// Вся очередь снимков — для дренажа при синхронизации.
  Future<List<Map<String, Object?>>> getAllTaskFileOutbox() {
    return _db.query('task_file_outbox', orderBy: 'createdAt ASC');
  }

  Future<void> dequeueTaskFile(String clientId) async {
    await _db.delete('task_file_outbox',
        where: 'clientId = ?', whereArgs: [clientId]);
  }

  /// The queued start whole — the sync needs its lat/lon/createdAt, because they, not
  /// the send moment, are where and when the work actually began (#36838).
  /// Старт бланка, открытого без связи (FillController): в очередь он ложится с
  /// первым действием человека и несёт точку и время открытия. Уже лежащий старт
  /// не заменяется — работа началась при первом открытии.
  Future<void> enqueueStart(String taskId, String createdAtIso,
      {double? lat, double? lon}) async {
    await _db.insert(
      'start_outbox',
      {'taskId': taskId, 'createdAt': createdAtIso, 'lat': lat, 'lon': lon},
      conflictAlgorithm: ConflictAlgorithm.ignore,
    );
  }

  Future<Map<String, Object?>?> getStartEntry(String taskId) async {
    final rows = await _db
        .query('start_outbox', where: 'taskId = ?', whereArgs: [taskId]);
    return rows.isEmpty ? null : rows.first;
  }

  Future<void> dequeueStart(String taskId) async {
    await _db.delete('start_outbox', where: 'taskId = ?', whereArgs: [taskId]);
  }

  /// Tasks whose queued start is still owed — counted into the list's pending marks,
  /// so «create уехал, старт застрял» не выглядит синхронизированным. Оба вида
  /// выполнения разом (#36872): метка на карточке отвечает на вопрос «уехало ли»,
  /// а не «какой ручкой уедет», и очередь у поручения своя.
  Future<Set<String>> getStartTaskIds() async {
    final rows = await _db.query('start_outbox', columns: ['taskId']);
    final simple = await _db.query('simple_start_outbox', columns: ['taskId']);
    return {
      for (final r in [...rows, ...simple]) r['taskId'] as String,
    };
  }

  Future<void> enqueueFinish(String taskId, String createdAtIso,
      {double? lat, double? lon}) async {
    await _db.insert(
      'finish_outbox',
      {'taskId': taskId, 'createdAt': createdAtIso, 'lat': lat, 'lon': lon},
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  Future<bool> hasFinish(String taskId) async {
    final rows = await _db
        .query('finish_outbox', where: 'taskId = ?', whereArgs: [taskId]);
    return rows.isNotEmpty;
  }

  /// The queued finish whole — see [getStartEntry].
  Future<Map<String, Object?>?> getFinishEntry(String taskId) async {
    final rows = await _db
        .query('finish_outbox', where: 'taskId = ?', whereArgs: [taskId]);
    return rows.isEmpty ? null : rows.first;
  }

  Future<void> dequeueFinish(String taskId) async {
    await _db.delete('finish_outbox', where: 'taskId = ?', whereArgs: [taskId]);
  }

  /// Tasks marked done on the phone with the server still unaware — the list shows them
  /// as «завершена, не отправлена» until the finish goes up and the next refresh drops
  /// the row. Оба вида выполнения — см. [getStartTaskIds]; на этом же множестве стоит
  /// барьер очереди статусов, и поручение обязано его получить наравне с бланком.
  Future<Set<String>> getFinishTaskIds() async {
    final rows = await _db.query('finish_outbox', columns: ['taskId']);
    final simple = await _db.query('simple_finish_outbox', columns: ['taskId']);
    return {
      for (final r in [...rows, ...simple]) r['taskId'] as String,
    };
  }

  /// The task's own creation or start is still queued. While this is true, nothing else
  /// about the task may be sent — and a finish can only be queued, not performed.
  Future<bool> lifecyclePending(String taskId) async {
    return await getCreateEntry(taskId) != null || await hasStart(taskId);
  }

  /// То же для простого выполнения (#36872): создание задачи — общий барьер обоих
  /// видов, старт — свой.
  Future<bool> simpleLifecyclePending(String taskId) async {
    return await getCreateEntry(taskId) != null ||
        await _simple.hasSimpleStart(taskId);
  }

  /// Every task with any lifecycle step still queued — what the repository walks on
  /// reconnect, so an offline-born task drains to the server even if no screen of it
  /// is ever opened again.
  ///
  /// Ответы бланка — тоже (#36841): у СЕРВЕРНОЙ задачи, заполненной офлайн и
  /// закрытой без завершения, никакого шага жизненного цикла нет, и до этой правки
  /// её очередь полей уезжала только при следующем открытии бланка — «заполняется
  /// офлайн» держалось на том, что человек не выйдет с экрана до появления сети.
  Future<Set<String>> getLifecycleTaskIds() async {
    final create = await _db.query('task_outbox', columns: ['clientId']);
    final start = await _db.query('start_outbox', columns: ['taskId']);
    final finish = await _db.query('finish_outbox', columns: ['taskId']);
    final fields =
        await _db.query('fill_outbox', columns: ['taskId'], distinct: true);
    final cells = await _db.query('fill_cell_outbox',
        columns: ['taskId'], distinct: true);
    final rows =
        await _db.query('fill_row_outbox', columns: ['taskId'], distinct: true);
    final resolution = await _db.query('fill_resolution', columns: ['taskId']);
    final photos = await _db.query('fill_photos',
        columns: ['taskId'], where: 'uploaded = 0', distinct: true);
    final photoDeletes = await _db.query('fill_photo_deletes',
        columns: ['taskId'], distinct: true);
    return {
      for (final r in create) r['clientId'] as String,
      for (final r in start) r['taskId'] as String,
      for (final r in finish) r['taskId'] as String,
      for (final r in fields) r['taskId'] as String,
      for (final r in cells) r['taskId'] as String,
      for (final r in rows) r['taskId'] as String,
      for (final r in resolution) r['taskId'] as String,
      for (final r in photos) r['taskId'] as String,
      for (final r in photoDeletes) r['taskId'] as String,
    };
  }

  Future<List<String>> forgetTask(String taskId) =>
      _db.transaction((txn) async {
        final paths = <String>[];
        for (final (table, column) in _taskFiles) {
          for (final r in await txn.query(table,
              columns: [column],
              where: 'taskId = ? AND $column IS NOT NULL',
              whereArgs: [taskId])) {
            paths.add(r[column] as String);
          }
        }
        for (final table in _taskQueues) {
          await txn.delete(table, where: 'taskId = ?', whereArgs: [taskId]);
        }
        await txn.delete('task_outbox', where: 'clientId = ?', whereArgs: [taskId]);
        await txn.delete('tasks',
            where: 'id = ? OR clientId = ?', whereArgs: [taskId, taskId]);
        return paths;
      });

  /// Забыть кэши задач, которых больше нет ни в рабочем списке, ни в «Выполненных»,
  /// и по которым ничего не ждёт отправки. Архив сервер отдаёт за 30 дней после
  /// закрытия, и что в него не вошло, на телефоне не держится — строка задачи уже
  /// ушла при замене списка, а бланк, отчёт, лента и снимки так и лежали бы годами.
  /// Задача с любой строкой очереди не трогается: её неотправленное — работа человека.
  ///
  /// Звать только после того, как список задач заменён ответом сервера: иначе «нет в
  /// списке» значит лишь «список ещё не загружался». Возвращает, что удалить с диска:
  /// пути снимков из очередей (все они уже на сервере), id скачанных вложений ленты и
  /// задачи, чьи файлы лежат по префиксу имени.
  Future<({Set<String> tasks, List<String> paths, List<String> fileIds})>
      forgetGoneTasks() {
    return _db.transaction((txn) async {
      final keep = <String>{};
      for (final r in await txn.query('tasks', columns: ['id', 'clientId'])) {
        keep.add(r['id'] as String);
        final c = r['clientId'] as String?;
        if (c != null) keep.add(c);
      }
      for (final (table, column, where) in _queueSources) {
        for (final r in await txn.query(table,
            columns: [column], where: where, distinct: true)) {
          keep.add(r[column] as String);
        }
      }
      final gone = <String>{
        for (final table in _taskCaches)
          for (final r
              in await txn.query(table, columns: ['taskId'], distinct: true))
            r['taskId'] as String,
        for (final r in await txn.query('past_fill_cache',
            columns: ['key'], where: "kind IN ('task', 'result')"))
          r['key'] as String,
      }.difference(keep);
      if (gone.isEmpty) {
        return (tasks: gone, paths: <String>[], fileIds: <String>[]);
      }
      final marks = List.filled(gone.length, '?').join(',');
      final ids = [...gone];
      final paths = <String>[
        for (final table in const ['fill_photos', 'simple_photos'])
          for (final r in await txn.query(table,
              columns: ['path'],
              where: 'taskId IN ($marks) AND path IS NOT NULL',
              whereArgs: ids))
            r['path'] as String,
      ];
      final fileIds = <String>[];
      for (final r in await txn.query('comment_cache',
          columns: ['filesJson'],
          where: 'taskId IN ($marks) AND filesJson IS NOT NULL',
          whereArgs: ids)) {
        try {
          for (final f in jsonDecode(r['filesJson'] as String) as List) {
            final id = (f as Map)['id']?.toString();
            if (id != null && id.isNotEmpty) fileIds.add(id);
          }
        } catch (_) {
          // нечитаемая строка — её файлы просто останутся
        }
      }
      for (final table in _taskCaches) {
        await txn.delete(table, where: 'taskId IN ($marks)', whereArgs: ids);
      }
      await txn.delete('past_fill_cache',
          where: "kind IN ('task', 'result') AND key IN ($marks)",
          whereArgs: ids);
      return (tasks: gone, paths: paths, fileIds: fileIds);
    });
  }

  /// Таблицы, где у задачи лежит только кэш: ответ сервера и уже отправленное.
  /// Неотправленное в них ([_queueSources]) держит задачу от уборки.
  static const _taskCaches = [
    'fill_cache',
    'fill_photos',
    'simple_cache',
    'simple_photos',
    'comment_cache',
    'comment_read',
  ];

  /// Где у задачи лежит неотправленное: таблица, колонка задачи, условие строки.
  static const _queueSources = [
    ('task_outbox', 'clientId', null),
    ('outbox', 'taskId', null),
    ('start_outbox', 'taskId', null),
    ('finish_outbox', 'taskId', null),
    ('take_outbox', 'taskId', null),
    ('watch_outbox', 'taskId', null),
    ('decision_outbox', 'taskId', null),
    ('fill_outbox', 'taskId', null),
    ('fill_cell_outbox', 'taskId', null),
    ('fill_row_outbox', 'taskId', null),
    ('fill_resolution', 'taskId', null),
    ('fill_photos', 'taskId', 'uploaded = 0'),
    ('fill_photo_deletes', 'taskId', null),
    ('simple_photos', 'taskId', 'uploaded = 0'),
    ('simple_photo_deletes', 'taskId', null),
    ('simple_comment_outbox', 'taskId', null),
    ('simple_start_outbox', 'taskId', null),
    ('simple_finish_outbox', 'taskId', null),
    ('comment_outbox', 'taskId', null),
    ('comment_read', 'taskId', 'pending = 1'),
    ('task_file_outbox', 'taskId', null),
  ];

  static const _taskFiles = [
    ('task_file_outbox', 'path'),
    ('fill_photos', 'path'),
    ('simple_photos', 'path'),
    ('comment_outbox', 'photoPath'),
  ];

  static const _taskQueues = [
    'outbox',
    'start_outbox',
    'finish_outbox',
    'take_outbox',
    'watch_outbox',
    'decision_outbox',
    'fill_cache',
    'fill_outbox',
    'fill_cell_outbox',
    'fill_row_outbox',
    'fill_resolution',
    'fill_photos',
    'fill_photo_deletes',
    'simple_cache',
    'simple_photos',
    'simple_photo_deletes',
    'simple_comment_outbox',
    'simple_start_outbox',
    'simple_finish_outbox',
    'comment_cache',
    'comment_outbox',
    'comment_read',
    'task_file_outbox',
  ];

  /// Записать причину последней неудачи операции. REPLACE: интересна последняя, а не
  /// история — журнал попыток человеку в поле не нужен, ему нужно «почему не ушло».
  /// [refused] — сервер ОТВЕТИЛ отказом (ApiException), а не оборвал связь: у такой
  /// операции на «Не отправлено» появляется «Убрать из очереди» (#37349) — ждущая
  /// сети уедет сама, отклонённая — нет.
  Future<void> saveSyncError(String opKey, String message, String atIso,
      {bool refused = false}) async {
    await _db.insert(
      'sync_errors',
      {
        'opKey': opKey,
        'message': message,
        'at': atIso,
        'refused': refused ? 1 : 0,
      },
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  /// Все записанные причины, ключ → (текст, время, отказ ли сервера).
  Future<Map<String, ({String message, String at, bool refused})>>
      getSyncErrors() async {
    final rows = await _db.query('sync_errors');
    return {
      for (final r in rows)
        r['opKey'] as String: (
          message: r['message'] as String,
          at: r['at'] as String,
          refused: (r['refused'] as int? ?? 0) != 0,
        )
    };
  }

  /// Убрать причины, чьи операции уже уехали: успешный дожим не пишет «успех», он
  /// просто опустошает очередь — и причина без операции лишь пугала бы. Зовётся при
  /// каждой сборке списка операций, так что таблица не растёт бесконечно.
  Future<void> pruneSyncErrors(Set<String> liveKeys) async {
    if (liveKeys.isEmpty) {
      await _db.delete('sync_errors');
      return;
    }
    final marks = List.filled(liveKeys.length, '?').join(',');
    await _db.delete('sync_errors',
        where: 'opKey NOT IN ($marks)', whereArgs: [...liveKeys]);
  }

  /// Удалить строки очереди ОДНОЙ операции «Не отправлено» — то, что человек решил
  /// «убрать из очереди» у отклонённой сервером (#37349). Кэши (бланк, лента, сама
  /// задача) не трогаются — уезжает только неотправленное; создание задачи сюда не
  /// входит: его убирают [forgetTask] целиком, вместе с задачей. Фото-очереди чистим
  /// только неотправленные кадры (uploaded = 0): уехавшие — кэш, их экран показывает.
  /// Возвращает пути файлов неснятых кадров — вызывающий удаляет их с диска.
  Future<List<String>> discardOpRows(String kind, String taskId) =>
      _db.transaction((txn) async {
        const plain = {
          'fill': [
            'fill_outbox',
            'fill_cell_outbox',
            'fill_row_outbox',
            'fill_resolution',
            'fill_photo_deletes',
            'start_outbox',
            'finish_outbox',
          ],
          'simple': [
            'simple_photo_deletes',
            'simple_comment_outbox',
            'simple_start_outbox',
            'simple_finish_outbox',
          ],
          'status': ['outbox'],
          'take': ['take_outbox'],
          'watch': ['watch_outbox'],
          'decision': ['decision_outbox'],
          'comment': ['comment_outbox'],
          'file': ['task_file_outbox'],
        };
        final pendingPhotoTables = {
          'fill': ('fill_photos', 'path'),
          'simple': ('simple_photos', 'path'),
        };
        final fileColumns = {
          'comment': ('comment_outbox', 'photoPath'),
          'file': ('task_file_outbox', 'path'),
        };

        final paths = <String>[];
        final photoTable = pendingPhotoTables[kind];
        if (photoTable != null) {
          for (final r in await txn.query(photoTable.$1,
              columns: [photoTable.$2],
              where: 'taskId = ? AND uploaded = 0 AND ${photoTable.$2} IS NOT NULL',
              whereArgs: [taskId])) {
            paths.add(r[photoTable.$2] as String);
          }
          await txn.delete(photoTable.$1,
              where: 'taskId = ? AND uploaded = 0', whereArgs: [taskId]);
        }
        final fileColumn = fileColumns[kind];
        if (fileColumn != null) {
          for (final r in await txn.query(fileColumn.$1,
              columns: [fileColumn.$2],
              where: 'taskId = ? AND ${fileColumn.$2} IS NOT NULL',
              whereArgs: [taskId])) {
            paths.add(r[fileColumn.$2] as String);
          }
        }
        for (final table in plain[kind] ?? const <String>[]) {
          await txn.delete(table, where: 'taskId = ?', whereArgs: [taskId]);
        }
        await txn.delete('sync_errors',
            where: 'opKey = ?', whereArgs: ['$kind:$taskId']);
        return paths;
      });
}
