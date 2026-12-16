import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:integration_test/integration_test.dart';
import 'package:pulse_tasks/ui/past_check_screen.dart';

import 'support/e2e_harness.dart';

const _login = String.fromEnvironment('E2E_LOGIN', defaultValue: 'lead_exec');
const _mode = String.fromEnvironment('E2E_PAST', defaultValue: '1');
const _object = String.fromEnvironment('E2E_OBJECT', defaultValue: 'i12');
const _reads = [
  'StoreTask.apiExecutionInfo',
  'StoreTask.apiExecutionBundle',
  'StoreTask.apiFieldPhoto',
];

class _Wire extends http.BaseClient {
  _Wire(this._inner, {required this.noKey});

  final http.Client _inner;
  final bool noKey;
  int objectReads = 0;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final path = request.url.path;
    if (_reads.any(path.endsWith) &&
        request.url.queryParameters['objectId'] != null) {
      objectReads++;
    }
    final res = await _inner.send(request);
    if (noKey && path.endsWith('StoreTask.apiHome')) {
      final body = (jsonDecode(utf8.decode(await res.stream.toBytes()))
              as Map)
          .cast<String, dynamic>();
      body.remove('pastCheck');
      return http.StreamedResponse(
          Stream.value(utf8.encode(jsonEncode(body))),
          res.statusCode,
          headers: res.headers,
          isRedirect: res.isRedirect,
          persistentConnection: res.persistentConnection,
          reasonPhrase: res.reasonPhrase);
    }
    return res;
  }
}

Finder _strip() => find.textContaining('Прошлая проверка:');

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('38168: строка прошлой проверки на главной — по праву роли',
      (tester) async {
    final inner = http.Client();
    final wire = _Wire(inner, noKey: _mode == 'nokey');
    final app = await http.runWithClient(
        () => bootApp(tester, login: _login, pass: e2ePass), () => wire);
    const granted = _mode != '0';
    await until(tester, 'первая синхронизация', () => !app.repo.loading);
    await app.sync.syncAndRefresh();
    expect(app.repo.error, isNull);

    expect(app.home.layout.pastCheck,
        _mode == 'nokey' ? isNull : int.parse(_mode));
    if (!granted) {
      await app.repo.db.cache.savePastFillCache(
          'object',
          _object,
          '[]',
          '[]',
          jsonEncode({'date': '2026-11-30T10:00:00'}),
          DateTime.now().toIso8601String());
    }

    wire.objectReads = 0;
    await app.home.selectObject(_object);
    await app.sync.syncAndRefresh();
    await app.sync.prefetchPastChecks();
    await settle(tester, frames: 20);
    debugPrint('E2E_PAST mode=$_mode object=$_object '
        'pastCheck=${app.home.layout.pastCheck} '
        'objectReads=${wire.objectReads} '
        'line=${app.home.objectPastCheck?.date}');
    expect(app.home.objectId, _object);

    if (granted) {
      expect(wire.objectReads, greaterThan(0));
      expect(app.home.objectPastCheck?.date, isNotNull);
      expect(_strip(), findsOneWidget);
      await shot(tester, 'SHOT_past_check_home');
      await tester.tap(_strip());
      await until(tester, 'просмотр прошлой проверки',
          () => find.byType(PastCheckScreen).evaluate().isNotEmpty);
      expect(find.textContaining('Проверено'), findsWidgets);
      await shot(tester, 'SHOT_past_check_open');
      Navigator.of(tester.element(find.byType(PastCheckScreen))).pop();
      await settle(tester);
    } else {
      expect(wire.objectReads, 0);
      expect(app.home.objectPastCheck, isNull);
      expect(_strip(), findsNothing);
      await shot(tester, 'SHOT_past_check_home');
      await app.repo.db.cache.savePastFillCache('object', _object, '[]', '[]',
          '{}', DateTime.now().toIso8601String());
      final nav = tester.state<NavigatorState>(find.byType(Navigator).first);
      nav.push(MaterialPageRoute(
          builder: (_) => PastCheckScreen.forObject(_object)));
      await until(
          tester,
          'отказ сервера словами',
          () => find
              .textContaining('Видеть прошлые проверки')
              .evaluate()
              .isNotEmpty);
      await shot(tester, 'SHOT_past_check_refused');
      Navigator.of(tester.element(find.byType(PastCheckScreen))).pop();
      await settle(tester);
    }
    debugPrint('ALL_OK_38168');
  });
}
