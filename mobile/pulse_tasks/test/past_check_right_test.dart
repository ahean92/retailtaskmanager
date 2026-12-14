import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:pulse_tasks/models/home.dart';
import 'package:pulse_tasks/ui/home_screen.dart';

import 'support/app_host.dart';
import 'support/fake_pulse_server.dart';
import 'support/test_env.dart';

const _object = 'ZZZE2E';

Finder _strip() => find.textContaining('Прошлая проверка:');

int _objectReads(FakePulseServer srv) => srv.calls
    .where((c) => c == 'apiExecutionInfo' || c == 'apiExecutionBundle')
    .length;

void main() {
  initTestEnv();
  late FakePulseServer srv;

  setUp(() {
    resetMockStores();
    srv = FakePulseServer();
  });

  test('pastCheck: 1 — с правом, 0 — без права, без ключа — как раньше', () {
    final right = HomeLayout.fromJson({'pastCheck': 1});
    expect(right.pastCheck, 1);
    expect(right.canSeePastChecks, isTrue);

    final noRight = HomeLayout.fromJson({'pastCheck': 0});
    expect(noRight.pastCheck, 0);
    expect(noRight.canSeePastChecks, isFalse);
    expect(HomeLayout.fromJson(noRight.toJson()).pastCheck, 0);

    final noKey = HomeLayout.fromJson({});
    expect(noKey.pastCheck, isNull);
    expect(noKey.canSeePastChecks, isTrue,
        reason: 'сервер без ключа: строка как раньше');
    expect(noKey.toJson(), isNot(contains('pastCheck')));
  });

  test('главная без блоков несёт pastCheck, как числа дня, и хранит его в кэше',
      () async {
    final app = await appOf(srv.api, srv.settings, srv.session);
    await app.home.refreshHome();
    expect(app.home.layout.blocks, hasLength(2));
    expect(app.home.layout.pastCheck, isNull,
        reason: 'записанный ответ сервера ключа не знает');

    srv.home = {'blocks': <Object>[], 'pastCheck': 0};
    await app.home.refreshHome();
    expect(app.home.layout.blocks, hasLength(2),
        reason: 'рабочая главная не заменяется пустой');
    expect(app.home.layout.pastCheck, 0);

    srv.home = {'blocks': <Object>[], 'pastCheck': 1};
    await app.home.refreshHome();
    expect(app.home.layout.pastCheck, 1);
    final cached = await app.repo.db.cache.getHome();
    expect(
        HomeLayout.fromJson((jsonDecode(cached!) as Map).cast<String, dynamic>())
            .pastCheck,
        1);
    app.dispose();
  });

  test('сервер без ключа pastCheck: объектный префетч и строка как раньше',
      () async {
    srv.pastByObject[_object] = FakeFill.recorded('apiExecutionBundle_filled')
      ..finished = true;
    final app = await appOf(srv.api, srv.settings, srv.session);
    await app.home.refreshHome();
    await app.sync.prefetchPastChecks();

    expect(app.home.layout.pastCheck, isNull);
    expect(_objectReads(srv), 2, reason: 'шапка и агрегат по объекту');
    expect(app.home.objectPastCheck?.date, isNotNull);
    app.dispose();
  });

  testWidgets('без права строки прошлой проверки нет, даже при непустом кэше',
      (t) async {
    await t.runAsync(() async {
      srv.pastByObject[_object] = FakeFill.recorded('apiExecutionBundle_filled')
        ..finished = true;
      final app = await appOf(srv.api, srv.settings, srv.session);
      srv.home = {...srv.home, 'pastCheck': 1};
      await app.home.refreshHome();
      await app.sync.prefetchPastChecks();
      await t.pumpWidget(host(app, const HomeScreen()));
      await settle(t);
      expect(_strip(), findsOneWidget, reason: 'с правом строка на месте');
      expect(_objectReads(srv), 2);

      srv.home = {...srv.home, 'pastCheck': 0};
      await app.home.refreshHome();
      await app.sync.prefetchPastChecks();
      await settle(t);
      expect(_strip(), findsNothing,
          reason: 'право сняли: строка ушла без переустановки');
      expect(_objectReads(srv), 2,
          reason: 'объектный префетч не выполняется');

      srv.home = {...srv.home, 'pastCheck': 1};
      await app.home.refreshHome();
      await settle(t);
      expect(_strip(), findsOneWidget,
          reason: 'право вернули: строка вернулась из того же кэша');
      await closeScreen(t);
      app.dispose();
    });
  });

  testWidgets('вход после снятия права: строка не рисуется из кэша просмотра',
      (t) async {
    await t.runAsync(() async {
      srv.pastByObject[_object] = FakeFill.recorded('apiExecutionBundle_filled')
        ..finished = true;
      final first = await appOf(srv.api, srv.settings, srv.session);
      srv.home = {...srv.home, 'pastCheck': 1};
      await first.home.refreshHome();
      await first.sync.prefetchPastChecks();
      first.dispose();

      srv.home = {...srv.home, 'pastCheck': 0};
      final again = await appOf(srv.api, srv.settings, srv.session);
      await again.home.refreshHome();
      await t.pumpWidget(host(again, const HomeScreen()));
      await settle(t);
      expect(again.home.layout.pastCheck, 0);
      expect(again.home.objectPastCheck, isNull);
      expect(_strip(), findsNothing,
          reason: 'кэш просмотра остался, а права нет');
      expect(_objectReads(srv), 2, reason: 'новых запросов по объекту нет');
      await closeScreen(t);
      again.dispose();
    });
  });
}
