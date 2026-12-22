import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:pulse_tasks/data/api_client.dart';
import 'package:pulse_tasks/data/fill_cache_store.dart';
import 'package:pulse_tasks/data/fill_controller.dart';
import 'package:pulse_tasks/data/geo.dart';
import 'package:pulse_tasks/data/local_db.dart';
import 'package:pulse_tasks/data/session.dart';
import 'package:pulse_tasks/data/settings.dart';
import 'package:pulse_tasks/models/fill.dart';
import 'support/fake_server.dart';
import 'support/test_env.dart';

/// Чек-лист без связи: заготовка бланка, которую кладёт префетч, открывает ещё не
/// начатую задачу; старт ложится в очередь с первым действием и уходит первым;
/// поля, которым без связи не из чего выбрать, помечены и не дают завершить.
///
/// Настоящий sqlite (ffi), как в geo_stamps_test: проверяется сама очередь.

int _seq = 0;

const _task = 'BL-1';

/// Заготовка (blank=1): поля шаблона без значений, без даты заполнения.
/// r1 — большой справочник без свободного ввода, r2 — большой со свободным, r3 —
/// справочник, уместившийся в кэш, h1 — обязательная таблица учётной системы.
const _blankFields = [
  {'sectionIndex': 1, 'section': 'Зал', 'fieldIndex': 1, 'code': 'q1', 'name': 'Чистота', 'type': 'text'},
  {'sectionIndex': 1, 'section': 'Зал', 'fieldIndex': 2, 'code': 'r1', 'name': 'Товар', 'type': 'objectref', 'refKind': 'item', 'subjectsCut': true},
  {'sectionIndex': 1, 'section': 'Зал', 'fieldIndex': 3, 'code': 'r2', 'name': 'Поставщик', 'type': 'objectref', 'refKind': 'item', 'allowFreeSubject': true, 'subjectsCut': true},
  {'sectionIndex': 1, 'section': 'Зал', 'fieldIndex': 4, 'code': 'r3', 'name': 'Сотрудник', 'type': 'objectref', 'refKind': 'employee'},
  {'sectionIndex': 2, 'section': 'Склад', 'fieldIndex': 5, 'code': 'h1', 'name': 'Остатки', 'type': 'table', 'rowSource': 'host', 'required': true},
];

const _blankSubjects = [
  {'fieldCode': 'r3', 'subjectId': 'e1', 'name': 'Иванов', 'kind': 'employee'},
];

Map<String, dynamic> _blankBundle() => (jsonDecode(bundleJson(
      info: {'object': 'Магазин №1', 'template': 'Обход', 'total': 5},
      fields: _blankFields,
      subjects: _blankSubjects,
    )) as List)
        .first as Map<String, dynamic>;

/// Сервер, записывающий тела мутаций и умеющий «пропадать».
class _Server {
  final bodies = <(String, String)>[];
  bool down = false;

  late final ApiClient api;

  _Server(Settings settings) {
    final session = Session(
      login: 'blank${_seq++}',
      name: 'Петров П.П.',
      token: 'token',
      signedIn: true,
      performerId: 'p1',
    );
    api = ApiClient(settings, session, client: MockClient((request) async {
      if (down) throw const SocketException('нет сети');
      final action = actionOf(request);
      if (request.method == 'POST') {
        bodies.add((action, request.body));
        return http.Response('', 200);
      }
      if (action == 'apiExecutionBundle') {
        return okJson(bundleJson(
          info: {'date': '2026-12-22T10:00:00'},
          fields: _blankFields,
        ));
      }
      return okJson(action == 'apiExecutionInfo' ? '{}' : '[]');
    }));
  }

  List<String> get actions => [for (final b in bodies) b.$1];

  Map<String, dynamic> lastBody(String action) {
    final raw = bodies.lastWhere((e) => e.$1 == action).$2;
    return (jsonDecode(raw) as Map).cast<String, dynamic>();
  }
}

class _Device implements GeoPlatform {
  GeoFix? current;
  _Device(this.current);

  @override
  Future<bool> servicesEnabled() async => true;
  @override
  Future<GeoPermission> permission() async => GeoPermission.granted;
  @override
  Future<GeoPermission> requestPermission() async => GeoPermission.granted;
  @override
  Future<GeoFix?> lastKnown() async => current;
  @override
  Future<GeoFix?> fix(Duration timeout) async => current;
  @override
  Future<void> openSettings({required bool locationServices}) async {}
}

GeoFix _at(double lat, double lon) => GeoFix(lat, lon, DateTime.now());

FillField _field(String code, FillController c) =>
    c.fields.firstWhere((f) => f.code == code);

void main() {
  initTestEnv();

  late _Server server;

  setUp(() {
    resetMockStores();
    server = _Server(Settings(baseUrl: 'http://test.local:9080'));
  });

  Future<LocalDb> blankDb() async {
    final db = await LocalDb.open('blank_${_seq++}');
    addTearDown(db.close);
    await FillCacheStore(db).saveBlank(_task, _blankBundle());
    return db;
  }

  test('заготовка ложится только в пустое место и кандидатов несёт', () async {
    final db = await blankDb();
    final row = await FillCacheStore(db).read(_task);
    expect(jsonDecode(row!['subjectsJson'] as String), {
      'r3': [_blankSubjects.single]
    });
    // бланк тем временем завёл свою строку — заготовка её не заменяет
    await db.fill.saveFillCache(
        'BL-2', '[{"code":"x"}]', '[]', '{"date":"2026-12-22"}', 'now');
    await FillCacheStore(db).saveBlank('BL-2', _blankBundle());
    expect((await FillCacheStore(db).read('BL-2'))!['fieldsJson'],
        '[{"code":"x"}]');
  });

  test('без связи заготовка открывается; старт — с первым ответом и первым',
      () async {
    final db = await blankDb();
    final device = _Device(_at(53.9006, 27.5590)); // у витрины
    server.down = true;
    final c = FillController(
        db: db, api: server.api, taskId: _task, geo: Geo(platform: device));
    await c.load();

    expect(c.error, isNull);
    expect(c.fields.map((f) => f.code), ['q1', 'r1', 'r2', 'r3', 'h1']);
    expect(c.online, isFalse);
    expect(await db.queues.hasStart(_task), isFalse,
        reason: 'открыть бланк — ещё не начать работу');
    expect(c.pendingCount, 0);

    // час спустя и в другом месте человек отвечает на первый пункт
    device.current = _at(55.7558, 37.6173);
    await c.setText(_field('q1', c), 'чисто');
    expect(await db.queues.hasStart(_task), isTrue);
    final entry = (await db.queues.getStartEntry(_task))!;
    expect(entry['lat'], 53.9006, reason: 'точка — момента открытия');

    server.down = false;
    await c.syncAll(refreshSummary: false);
    expect(server.actions.take(2), ['apiStartExecution', 'apiSetField']);
    expect(server.lastBody('apiStartExecution')['lat'], 53.9006);
    expect(await db.queues.hasStart(_task), isFalse);
  });

  test('без связи: что помечено и почему не завершить', () async {
    final db = await blankDb();
    server.down = true;
    final c = FillController(db: db, api: server.api, taskId: _task);
    await c.load();

    expect(c.offlineLimit(_field('q1', c)), isNull);
    expect(c.offlineLimit(_field('r1', c)), OfflineLimit.needsNetwork);
    expect(c.offlineLimit(_field('r2', c)), OfflineLimit.freeTextOnly);
    expect(c.offlineLimit(_field('r3', c)), isNull,
        reason: 'справочник уместился — выбор из кэша честный');
    expect(c.offlineLimit(_field('h1', c)), OfflineLimit.rowsPending);
    expect(c.offlineBlockedFields.map((f) => f.code), ['r1', 'h1']);

    expect(await c.finish(), isFalse);
    expect(c.error, 'Без связи не заполнить: «Остатки» — завершите при связи');
    expect(await db.queues.hasFinish(_task), isFalse);
    expect(await db.queues.hasStart(_task), isFalse);
  });

  test('при связи пометок нет', () async {
    final db = await blankDb();
    final c = FillController(db: db, api: server.api, taskId: _task);
    await c.load();
    expect(c.online, isTrue);
    expect(c.started, isTrue);
    for (final f in c.fields) {
      expect(c.offlineLimit(f), isNull, reason: f.code);
    }
    expect(c.offlineBlockedFields, isEmpty);
  });

  test('связь вернулась при открытом бланке — бланк заводится и оживает',
      () async {
    final db = await blankDb();
    server.down = true;
    final c = FillController(db: db, api: server.api, taskId: _task);
    await c.load();
    expect(c.started, isFalse);

    server.down = false;
    await c.reconnect();
    expect(server.actions, contains('apiStartExecution'));
    expect(c.online, isTrue);
    expect(c.started, isTrue);
    expect(c.offlineBlockedFields, isEmpty);
  });

  test('отказ сервера на старте не откладывается в очередь', () async {
    final db = await LocalDb.open('blank_${_seq++}');
    addTearDown(db.close);
    await FillCacheStore(db).saveBlank(_task, _blankBundle());
    final api = ApiClient(
        Settings(baseUrl: 'http://test.local:9080'),
        Session(
            login: 'refuse${_seq++}',
            name: 'П',
            token: 't',
            signedIn: true,
            performerId: 'p1'),
        client: MockClient((request) async => http.Response.bytes(
            utf8.encode('{"message":"Задача закрыта"}'), 422,
            headers: {'content-type': 'application/json; charset=utf-8'})));
    final c = FillController(db: db, api: api, taskId: _task);
    await c.load();
    await c.setText(_field('q1', c), 'чисто');
    // дожим, начатый ответом, — до закрытия базы
    await c.syncAll(refreshSummary: false);
    expect(await db.queues.hasStart(_task), isFalse);
  });

  test('карточка не стирает признак неполного справочника', () async {
    final db = await blankDb();
    final store = FillCacheStore(db);
    await store.saveForCard(
        _task,
        {
          'info': {'date': '2026-12-22T10:00:00'},
          'fields': [
            for (final f in _blankFields) {...f}..remove('subjectsCut')
          ],
        },
        existing: true);
    final fields = jsonDecode((await store.read(_task))!['fieldsJson'] as String)
        as List;
    expect([
      for (final f in fields)
        if (f['subjectsCut'] == true) f['code']
    ], ['r1', 'r2']);
  });

  group('FillField.offlineLimit', () {
    FillField parse(Map<String, dynamic> j) => FillField.fromJson(j);

    test('таблица с ручными строками из большого справочника', () {
      final t = parse({
        'code': 't1',
        'type': 'table',
        'allowManual': true,
        'refKind': 'item',
        'subjectsCut': true,
      });
      expect(t.offlineLimit(started: true), OfflineLimit.addNeedsNetwork);
      expect(t.blockedOffline(started: true), isTrue,
          reason: 'строк нет и добавить не из чего');
      t.rows = [FillRowData(1, rowKey: 'k')];
      expect(t.blockedOffline(started: true), isFalse,
          reason: 'стоящие строки заполняются');
    });

    test('таблица учётной системы ждёт связи только до старта', () {
      final t = parse({'code': 'h', 'type': 'table', 'rowSource': 'host'});
      expect(t.offlineLimit(started: false), OfflineLimit.rowsPending);
      expect(t.offlineLimit(started: true), isNull);
    });

    test('выбранное значение большого справочника завершению не мешает', () {
      final r = parse({
        'code': 'r',
        'type': 'objectref',
        'refKind': 'item',
        'subjectsCut': true,
        'refId': 'i1',
        'ref': 'Молоко',
      })
        ..refId = 'i1'
        ..refName = 'Молоко';
      expect(r.offlineLimit(started: true), OfflineLimit.needsNetwork);
      expect(r.blockedOffline(started: true), isFalse);
    });

    test('старый сервер признака не шлёт — ограничений нет', () {
      final r = parse({'code': 'r', 'type': 'objectref', 'refKind': 'item'});
      expect(r.offlineLimit(started: false), isNull);
    });
  });
}
