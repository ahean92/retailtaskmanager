import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:pulse_tasks/app_controllers.dart';
import 'package:pulse_tasks/data/api_client.dart';
import 'package:pulse_tasks/data/session.dart';
import 'package:pulse_tasks/data/settings.dart';
import 'package:pulse_tasks/models/task.dart';
import 'support/fake_server.dart';
import 'support/test_env.dart';

/// Сделанное без сети уходит, когда она появится, и с каждым действием, которое остаётся
/// в истории или ленте задачи, едет давность: сколько секунд прошло от действия до
/// отправки. По ней сервер пишет «Сделано на телефоне».
void main() {
  initTestEnv();

  late Settings settings;
  late Session session;
  late ApiClient api;
  final sent = <(String, Map<String, dynamic>)>[];

  setUp(() {
    resetMockStores();
    sent.clear();
    settings = Settings(baseUrl: 'http://test.local:9080');
    session = Session(
        login: 'delay',
        name: 'Иванов И.И.',
        token: 'token',
        signedIn: true,
        performerId: 'p1');
    api = ApiClient(settings, session, client: MockClient((request) async {
      if (request.method == 'POST') {
        final body = jsonDecode(request.body);
        if (body is Map) {
          sent.add((actionOf(request), body.cast<String, dynamic>()));
        }
        return http.Response('', 200);
      }
      return okJson('[]');
    }));
  });

  test('давность едет со всеми действиями из очередей', () async {
    final app = AppControllers(api: api, settings: settings, session: session);
    await app.account.updateSettings(settings);
    final db = app.repo.db;
    final ago = DateTime.now()
        .subtract(const Duration(minutes: 10))
        .toIso8601String();
    final shot = File('${Directory.systemTemp.createTempSync('delay').path}/s.jpg')
      ..writeAsBytesSync([1, 2, 3]);
    addTearDown(() => shot.parent.deleteSync(recursive: true));

    for (final (id, body) in [
      ('new-form', {'clientId': 'new-form', 'typeId': 'form'}),
      ('new-chat', {'clientId': 'new-chat', 'typeId': 'issue', 'messageId': 7}),
    ]) {
      await db.queues.createLocalTask(Task(id: id, clientId: id, name: id),
          payloadJson: jsonEncode(body),
          createdAtIso: ago,
          queueStart: id == 'new-form');
    }
    await db.queues.enqueueFinish('new-form', ago);
    await db.simple.enqueueSimpleStart('S1', ago);
    await db.simple.enqueueSimpleFinish('S1', ago);
    await db.queues.enqueueTaskFile('f1', 'T1', path: shot.path, createdAtIso: ago);
    await db.comments.enqueueComment('c1', 'T1', text: 'без сети', createdAtIso: ago);
    await db.tasks.enqueueTake('T2', 'take', ago);
    await db.tasks.enqueueTake('T3', 'release', ago);
    await db.tasks.enqueueDecision('T4', 'd1', 'accept', null, ago);
    await db.tasks.enqueueDecision('T5', 'd2', 'return', 'доделать', ago);
    await db.tasks.enqueue('T6', 'in progress', 'В работе', ago);

    await app.sync.pushPending();

    for (final action in [
      'apiCreateTask',
      'apiCreateTaskFromMessage',
      'apiStartExecution',
      'apiFinishExecution',
      'apiStartSimple',
      'apiFinishSimple',
      'apiAddTaskFile',
      'apiAddTaskComment',
      'apiTakeTask',
      'apiReleaseTask',
      'apiAcceptTask',
      'apiReturnTask',
      'apiSetStatus',
    ]) {
      final bodies = [
        for (final (a, b) in sent)
          if (a == action) b
      ];
      expect(bodies, hasLength(1), reason: action);
      expect(bodies.single['delay'], inInclusiveRange(600, 660), reason: action);
    }
    app.dispose();
  });

  test('при связи давность — ноль, у похода вне очереди её нет', () async {
    final app = AppControllers(api: api, settings: settings, session: session);
    await app.account.updateSettings(settings);

    await app.repo.takeTask('T2');
    await app.repo.syncTakes();
    expect(sent.singleWhere((e) => e.$1 == 'apiTakeTask').$2['delay'],
        inInclusiveRange(0, 5));

    await api.startSimple('S1', at: '2026-08-24T10:00:00');
    expect(sent.last.$2.containsKey('delay'), isFalse);
    app.dispose();
  });
}
