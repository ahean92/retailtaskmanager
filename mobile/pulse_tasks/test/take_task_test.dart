import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:pulse_tasks/app_controllers.dart';
import 'package:pulse_tasks/data/api_client.dart';
import 'package:pulse_tasks/data/session.dart';
import 'package:pulse_tasks/data/settings.dart';
import 'package:pulse_tasks/data/simple_controller.dart';
import 'package:pulse_tasks/models/task_view.dart';
import 'package:pulse_tasks/models/task.dart';
import 'support/test_env.dart';
import 'support/fake_server.dart';

/// Пул подразделения и взятие на себя (#36836): группировка списка — по серверным
/// флагам, взятие офлайн — с пометкой и откатом. Настоящий sqlite (ffi): очередь
/// взятий, REPLACE «передумал» и наложение на кэш живут в схеме.

int _seq = 0;

/// Сервер, который отвечает на взятие как настоящий: 200 без тела, 409 с именем и
/// временем успевшего, и умеет «пропадать».
class _Server {
  final calls = <String>[]; // POST-попытки, включая оборвавшиеся
  bool down = false;
  final conflict409 = <String, Map<String, Object?>>{}; // действие → тело 409
  List<Map<String, Object?>> tasks = const []; // выдача apiTasks для refresh
  Completer<void>? holdTasks; // придержать ответ apiTasks — fetch «в полёте»

  late final Session session;
  late final ApiClient api;

  _Server(Settings settings) {
    session = Session(
      login: 'ivanov${_seq++}', // логин уникален: имя базы содержит его
      name: 'Иванов И.И.',
      token: 'token',
      signedIn: true,
      performerId: 'p1',
    );
    api = ApiClient(settings, session, client: MockClient((request) async {
      final action = actionOf(request);
      if (request.method == 'POST') {
        calls.add(action); // попытка записывается до «обрыва сети»
        if (down) throw const SocketException('нет сети');
        final conflict = conflict409[action];
        if (conflict != null) {
          return http.Response.bytes(
              utf8.encode(jsonEncode(conflict)), 409,
              headers: {'content-type': 'application/json; charset=utf-8'});
        }
        return http.Response('', 200);
      }
      if (down) throw const SocketException('нет сети');
      if (action == 'apiTasks' &&
          request.url.queryParameters['archive'] == null) {
        final body = jsonEncode(tasks); // выдача собрана на момент запроса
        await holdTasks?.future;
        return okJson(body);
      }
      return okJson('[]');
    }));
  }
}

/// Репозиторий с открытой базой этого логина и серверной выдачей в кэше.
Future<AppControllers> _repo(Settings settings, _Server server,
    List<Map<String, Object?>> fetched) async {
  final app = AppControllers(
      api: server.api, settings: settings, session: server.session);
  await app.account.updateSettings(settings); // открывает базу этого логина
  for (final j in fetched) {
    await app.repo.db.tasks.insertLocalTask(Task.fromJson(j.cast<String, dynamic>()));
  }
  await app.repo.syncTakes(); // очередь пуста — это просто перечитать кэш в память
  return app;
}

TaskView _view(AppControllers app, String id) =>
    app.repo.tasks.firstWhere((v) => v.id == id);

void main() {
  initTestEnv();

  late Settings settings;
  late _Server server;

  setUp(() {
    resetMockStores();
    settings = Settings(baseUrl: 'http://test.local:9080');
    server = _Server(settings);
  });

  test('группировка — по серверным флагам, строка без ключей — «мои»', () async {
    final app = await _repo(settings, server, [
      {'id': 'ST1', 'name': 'Личная', 'mine': true},
      {'id': 'ST2', 'name': 'Пул', 'canTake': true},
      {
        'id': 'ST3',
        'name': 'Чужая',
        'takenById': 'p2',
        'takenBy': 'Петров П.П.',
        'takenAt': '2026-01-15T10:42:00',
      },
      {'id': 'ST4', 'name': 'Старый сервер'},
      {
        'id': 'ST5',
        'name': 'Взятая мной',
        'mine': true,
        'takenById': 'p1',
        'takenBy': 'Иванов И.И.',
      },
    ]);

    expect(_view(app, 'ST1').group, TaskGroup.mine);
    expect(_view(app, 'ST2').group, TaskGroup.free);
    expect(_view(app, 'ST3').group, TaskGroup.taken);
    expect(_view(app, 'ST4').group, TaskGroup.mine,
        reason: 'строка без ключей взятия назначена лично');
    expect(_view(app, 'ST5').group, TaskGroup.mine);

    // кнопки: «взять» — только по серверному canTake, «снять» — только у своей
    expect(_view(app, 'ST2').canTake, isTrue);
    expect(_view(app, 'ST3').canTake, isFalse);
    expect(_view(app, 'ST1').releasable, isFalse,
        reason: 'личная не взята — снимать нечего');
    expect(_view(app, 'ST5').releasable, isTrue);
    app.dispose();
  });

  test('взятие офлайн: пометка «ожидает подтверждения», со связью — доезжает',
      () async {
    final app = await _repo(settings, server, [
      {'id': 'ST2', 'name': 'Пул', 'canTake': true},
    ]);
    server.down = true;

    await app.repo.takeTask('ST2');
    await app.repo.syncTakes(); // присоединиться к дренажу, упёршемуся в «нет сети»

    var v = _view(app, 'ST2');
    expect(v.group, TaskGroup.mine, reason: 'взятая — сразу в «моих»');
    expect(v.takePending, isTrue);
    expect(v.takenBy, 'Иванов И.И.');
    expect(v.canTake, isFalse, reason: 'взятую не предлагают взять ещё раз');
    expect(app.repo.pendingCount, 1);
    expect(await app.repo.db.queues.pendingChanges(), 1,
        reason: 'предупреждение при выходе считает и взятие');

    // связь вернулась — уехало и подтвердилось
    server.down = false;
    await app.repo.syncTakes();

    expect(server.calls.where((a) => a == 'apiTakeTask'), hasLength(2),
        reason: 'попытка офлайн + доезд');
    v = _view(app, 'ST2');
    expect(v.takePending, isFalse);
    expect(v.group, TaskGroup.mine);
    expect(v.takenById, 'p1');
    expect(app.repo.pendingCount, 0);
    app.dispose();
  });

  test('конфликт: задача переезжает к коллеге с именем и временем, не молча',
      () async {
    final app = await _repo(settings, server, [
      {'id': 'ST2', 'name': 'Витрина', 'canTake': true},
    ]);
    server.conflict409['apiTakeTask'] = {
      'error': 'alreadyTaken',
      'takenById': 'p2',
      'takenBy': 'Петров П.П.',
      'takenAt': '2026-01-15T10:42:00',
    };

    await app.repo.takeTask('ST2');
    await app.repo.syncTakes();

    final v = _view(app, 'ST2');
    expect(v.group, TaskGroup.taken, reason: 'строка не исчезла, а переехала');
    expect(v.takenBy, 'Петров П.П.');
    expect(v.takePending, isFalse);
    expect(await app.repo.db.tasks.getTakeOutbox(), isEmpty,
        reason: 'проигранная гонка не ретраится');
    // заметное сообщение — с именем и временем того, кто успел
    expect(app.repo.takeNotice, contains('Витрина'));
    expect(app.repo.takeNotice, contains('Петров П.П.'));
    expect(app.repo.takeNotice, contains('15.01 10:42'));

    app.repo.dismissTakeNotice();
    expect(app.repo.takeNotice, isNull);
    app.dispose();
  });

  // --- возврат по приёмке (B5.2): полоса не переживает опровержение ---

  const petrov = <String, Object?>{
    'takenById': 'p2',
    'takenBy': 'Петров П.П.',
    'takenAt': '2026-01-15T10:42:00',
  };
  const free = <String, Object?>{'id': 'ST2', 'name': 'Витрина', 'canTake': true};
  const heldByPetrov = <String, Object?>{'id': 'ST2', 'name': 'Витрина', ...petrov};

  /// Проигранная гонка за ST2: полоса «уже взял Петров П.П.» на экране.
  Future<AppControllers> lostRace() async {
    final app = await _repo(settings, server, [free]);
    server.conflict409['apiTakeTask'] = {'error': 'alreadyTaken', ...petrov};
    await app.repo.takeTask('ST2');
    await app.repo.syncTakes();
    expect(app.repo.takeNotice, contains('Петров П.П.'));
    return app;
  }

  for (final (what, fetched) in [
    ('Петров снял — задача снова свободна', [free]),
    (
      'задачу перехватил третий',
      [
        <String, Object?>{
          'id': 'ST2',
          'name': 'Витрина',
          'takenById': 'p3',
          'takenBy': 'Сидоров С.С.',
        }
      ]
    ),
    ('задача ушла из выдачи', <Map<String, Object?>>[]),
  ]) {
    test('полоса опровергнута обновлением и гаснет: $what', () async {
      final app = await lostRace();
      server.tasks = fetched;

      await app.repo.refresh();

      expect(app.repo.takeNotice, isNull);
      app.dispose();
    });
  }

  test('Петров снял: после обновления строка в «свободных» с «Взять», полосы нет',
      () async {
    final app = await lostRace();
    expect(_view(app, 'ST2').group, TaskGroup.taken);
    server.tasks = [free];

    await app.repo.refresh();

    final v = _view(app, 'ST2');
    expect(v.group, TaskGroup.free);
    expect(v.canTake, isTrue);
    expect(app.repo.takeNotice, isNull,
        reason: '«Свободные — 1» и «уже взял Петров» на одном экране не живут');
    app.dispose();
  });

  test('Петров задачу не снимал: полоса переживает обновление, гаснет крестиком',
      () async {
    final app = await lostRace();
    server.tasks = [heldByPetrov];

    await app.repo.refresh();
    await app.repo.refresh(); // и второе, фоновое, — тем же путём

    expect(_view(app, 'ST2').group, TaskGroup.taken);
    expect(app.repo.takeNotice, contains('Петров П.П.'),
        reason: 'сообщение о своём нажатии не исчезает, пока оно верно');

    app.repo.dismissTakeNotice();
    expect(app.repo.takeNotice, isNull);
    app.dispose();
  });

  test('обновление без связи полосу не судит', () async {
    final app = await lostRace();
    server.tasks = [free];
    server.down = true;

    await app.repo.refresh();

    expect(app.repo.takeNotice, contains('Петров П.П.'),
        reason: 'список остался прежним — полоса с ним согласована');
    app.dispose();
  });

  test('fetch, ушедший до конфликта, родившуюся под ним полосу не гасит', () async {
    final app = await _repo(settings, server, [free]);
    server.tasks = [free]; // выдача собрана, когда Петров ещё не взял
    server.holdTasks = Completer<void>();
    final refreshing = app.repo.refresh();

    server.conflict409['apiTakeTask'] = {'error': 'alreadyTaken', ...petrov};
    await app.repo.takeTask('ST2');
    await app.repo.syncTakes();
    expect(app.repo.takeNotice, contains('Петров П.П.'));

    server.holdTasks!.complete();
    await refreshing;
    expect(app.repo.takeNotice, contains('Петров П.П.'),
        reason: 'устаревшая выдача — не опровержение');

    // следующее обновление несёт уже правду сервера — и судит по ней
    server.holdTasks = null;
    server.tasks = [heldByPetrov];
    await app.repo.refresh();
    expect(app.repo.takeNotice, contains('Петров П.П.'));
    server.tasks = [free];
    await app.repo.refresh();
    expect(app.repo.takeNotice, isNull);
    app.dispose();
  });

  test('снятие возвращает в «свободные», и взять можно снова', () async {
    final app = await _repo(settings, server, [
      {
        'id': 'ST5',
        'name': 'Взятая мной',
        'mine': true,
        'takenById': 'p1',
        'takenBy': 'Иванов И.И.',
        'takenAt': '2026-01-15T09:00:00',
      },
    ]);

    await app.repo.releaseTask('ST5');
    var v = _view(app, 'ST5');
    expect(v.group, TaskGroup.free, reason: 'в том же кадре, не после сервера');
    expect(v.takenBy, isNull);

    await app.repo.syncTakes(); // 200 доехал
    expect(server.calls, contains('apiReleaseTask'));
    v = _view(app, 'ST5');
    expect(v.group, TaskGroup.free);
    expect(v.canTake, isTrue, reason: 'снятую можно взять обратно сразу');
    expect(await app.repo.db.tasks.getTakeOutbox(), isEmpty);
    app.dispose();
  });

  test('«взял и передумал» офлайн: уезжает одно снятие, взятие не отправляется',
      () async {
    final app = await _repo(settings, server, [
      {'id': 'ST2', 'name': 'Пул', 'canTake': true},
    ]);
    server.down = true;

    await app.repo.takeTask('ST2');
    await app.repo.syncTakes();
    await app.repo.releaseTask('ST2'); // откат снимает пометку и ничего больше
    await app.repo.syncTakes();

    final queued = await app.repo.db.tasks.getTakeOutbox();
    expect(queued, hasLength(1), reason: 'REPLACE, а не две записи');
    expect(queued.single['action'], 'release');
    expect(_view(app, 'ST2').group, TaskGroup.free);

    server.down = false;
    server.calls.clear();
    await app.repo.syncTakes();
    // на сервер уехало только снятие; снятие невзятой задачи — пустой 200
    expect(server.calls, ['apiReleaseTask']);
    expect(await app.repo.db.tasks.getTakeOutbox(), isEmpty);
    app.dispose();
  });

  test('обрыв сети посреди дренажа: очередь цела и доезжает следующим циклом',
      () async {
    final app = await _repo(settings, server, [
      {'id': 'ST2', 'name': 'Пул', 'canTake': true},
      {'id': 'ST6', 'name': 'Пул-2', 'canTake': true},
    ]);
    server.down = true;

    await app.repo.takeTask('ST2');
    await app.repo.takeTask('ST6');
    await app.repo.syncTakes();
    expect(await app.repo.db.tasks.getTakeOutbox(), hasLength(2));
    expect(app.repo.online, isFalse);

    server.down = false;
    await app.repo.syncTakes();
    expect(await app.repo.db.tasks.getTakeOutbox(), isEmpty);
    expect(_view(app, 'ST2').takenById, 'p1');
    expect(_view(app, 'ST6').takenById, 'p1');
    app.dispose();
  });

  // Завершение закрывает задачу, а на закрытой сервер взятие не пишет и отвечает 200:
  // взятие, приехавшее вторым, пропадает молча. Отправляют двое — общий проход
  // (возврат связи, «Отправить сейчас») и дренаж после создания задачи или снимка.
  for (final (name, push) in <(String, Future<void> Function(AppControllers))>[
    ('общий проход', (app) => app.sync.pushPending()),
    ('дренаж задач', (app) => app.repo.pushLocalTasks!()),
  ]) {
    test('взял и выполнил без сети: взятие уезжает раньше завершения — $name',
        () async {
      final app = await _repo(settings, server, [
        {'id': 'ST2', 'name': 'Поручение', 'canTake': true, 'executionKind': 'simple'},
        {'id': 'ST6', 'name': 'Бланк', 'canTake': true, 'executionKind': 'fill'},
      ]);
      server.down = true;

      await app.repo.takeTask('ST2');
      await app.repo.takeTask('ST6');
      final simple = SimpleExecutionController(
          db: app.repo.db, api: server.api, taskId: 'ST2');
      await simple.load();
      expect(await simple.finish(), isTrue, reason: 'закрыто на телефоне');
      simple.dispose();
      await app.repo.db.queues
          .enqueueFinish('ST6', DateTime.now().toIso8601String());
      await app.repo.syncTakes(); // дождаться дренажа, упёршегося в «нет сети»

      server.down = false;
      server.calls.clear();
      await push(app);

      expect(server.calls.take(2), ['apiTakeTask', 'apiTakeTask']);
      expect(server.calls.skip(2),
          containsAll(['apiFinishSimple', 'apiFinishExecution']));
      expect(await app.repo.db.queues.pendingChanges(), 0);
      app.dispose();
    });
  }
}
