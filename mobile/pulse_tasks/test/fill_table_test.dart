import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;
import 'package:pulse_tasks/data/api_client.dart';
import 'package:pulse_tasks/data/fill_controller.dart';
import 'package:pulse_tasks/data/local_db.dart';
import 'package:pulse_tasks/data/session.dart';
import 'package:pulse_tasks/data/settings.dart';
import 'package:pulse_tasks/data/unsent.dart';
import 'package:pulse_tasks/models/fill.dart';
import 'package:pulse_tasks/ui/widgets/fill_field_tile.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'support/test_env.dart';
import 'support/fake_server.dart';

/// Заполнение таблиц в приложении (#36943).
///
/// Здесь проверяется то, чего в клиенте не было: адресация строки КЛЮЧОМ вместо
/// индекса, состав строк (добавить/убрать) своей очередью и расчёт колонок на самом
/// телефоне. Сервер-заглушка ведёт строки ровно как lsFusion — по `rowKey`, с
/// идемпотентным `apiAddRow` и upsert'ом в `apiSetCell`: на моке «одна строка = один
/// вызов» ни дубль после ретрая, ни правка мимо строки видны бы не были.

/// Сервер-заглушка: строки заполнения по ключу, как `row = GROUP AGGR ... BY rowKey`.
class _Server {
  /// rowKey → {subjectId, subject, cells}
  final Map<String, Map<String, dynamic>> rows = {};
  final calls = <String>[];
  bool offline = false;

  /// Дата заполнения: есть — выполнение на сервере уже начато.
  String? date;

  /// Порядок ручек — им проверяется, что строка создаётся раньше правки её ячеек.
  List<String> get order => calls;

  int countOf(String action) => calls.where((c) => c == action).length;

  /// Колонки табличного поля: по умолчанию числовые [_columns], тест на ячейки-тексты
  /// и даты добавляет свои.
  List<Map<String, Object?>> columns = _columns;

  /// Строки плоским списком, как их отдаёт агрегат открытия (rows).
  List<Map<String, dynamic>> get rowsOut {
    final out = <Map<String, dynamic>>[];
    var i = 0;
    for (final e in rows.entries) {
      i++;
      final cells = e.value['cells'] as Map<String, double>;
      for (final col in columns) {
        out.add({
          'fieldCode': 'positions',
          'rowIndex': i,
          'rowKey': e.key,
          'subjectId': e.value['subjectId'],
          'subject': e.value['subject'],
          'offSystem': e.value['offSystem'],
          if (e.value['code'] != null) 'subjectCode': e.value['code'],
          'colCode': col['colCode'],
          if (cells[col['colCode']] != null) 'number': cells[col['colCode']],
        });
      }
    }
    return out;
  }

  /// Тела apiSetCell как есть — по ним видно, каким ключом уехало значение.
  final cellBodies = <Map<String, dynamic>>[];

  /// Справочник канала: доступные на объекте и один товар за его пределами.
  /// Штрихкоды (#37192) — строкой через запятую, как barcodes(RefValue) на сервере:
  /// у молока их два (штука и упаковка), у хлеба нет вовсе.
  final catalog = const [
    {
      'subjectId': 'ITM-1',
      'name': 'Молоко 3,2 %',
      'available': true,
      'barcodes': '4810000000011,4810000000028',
    },
    {'subjectId': 'ITM-2', 'name': 'Хлеб «Нарочанский»', 'available': true},
    {
      'subjectId': 'ITM-9',
      'name': 'Кефир 1 %',
      'available': false,
      'barcodes': '4810000000066',
    },
  ];

  void seedRow(String key, String subjectId, String subject,
      {Map<String, double>? cells, bool offSystem = false, String? code}) {
    rows[key] = {
      'subjectId': subjectId,
      'subject': subject,
      'offSystem': offSystem,
      'cells': <String, double>{...?cells},
      if (code != null) 'code': code,
    };
  }

  http.Client get client => MockClient((request) async {
        final action = actionOf(request);
        if (offline) throw const SocketException('нет связи');
        calls.add(action);
        switch (action) {
          case 'apiAddRow':
            final b = jsonDecode(request.body) as Map<String, dynamic>;
            final key = b['rowKey'] as String;
            // идемпотентность сервера: тот же ключ — та же строка, а не вторая
            if (!rows.containsKey(key)) {
              // код хранится как есть; предмет по нему сервер НЕ ищет — что нашлось,
              // решает телефон и присылает subjectId (#37192)
              seedRow(key, (b['subjectId'] ?? '') as String,
                  (b['subjectName'] ?? '') as String,
                  offSystem: b['subjectId'] == 'ITM-9',
                  code: b['code'] as String?);
            }
            return okJson('[]');
          case 'apiDeleteRow':
            // повтор по уже удалённой — no-op, как на сервере
            rows.remove((jsonDecode(request.body) as Map)['rowKey']);
            return okJson('[]');
          case 'apiSetCell':
            final b = jsonDecode(request.body) as Map<String, dynamic>;
            cellBodies.add(b);
            // «Не меньше 0» у колонки — отказ словами, ячейка прежняя (CONSTRAINT в
            // FillRow.lsf)
            final banned = columns.any(
                (c) => c['colCode'] == b['col'] && c['nonNegative'] == true);
            if (banned && ((b['number'] as num?) ?? 0) < 0) {
              return http.Response.bytes(
                  utf8.encode(jsonEncode({'message': negativeRefusal})), 422,
                  headers: {'content-type': 'application/json; charset=utf-8'});
            }
            final key = b['rowKey'] as String;
            final row = rows.putIfAbsent(
                key,
                () => {
                      'subjectId': '',
                      'subject': '',
                      'offSystem': false,
                      'cells': <String, double>{}
                    });
            if (b['number'] != null) {
              (row['cells'] as Map<String, double>)[b['col'] as String] =
                  (b['number'] as num).toDouble();
            }
            return okJson('[]');
          case 'apiRowSubjects':
            final all = request.url.queryParameters['allItems'] != null;
            final q =
                (request.url.queryParameters['query'] ?? '').toLowerCase();
            // те же правила, что exactSubject/matchSubject/subjectRank на сервере
            // (#37192): точно — по коду или штрихкоду, подстрокой — по названию и
            // коду; точные первыми
            bool exact(Map<String, Object> c) =>
                q.isNotEmpty &&
                ((c['subjectId'] as String).toLowerCase() == q ||
                    ((c['barcodes'] as String?) ?? '').split(',').contains(q));
            bool match(Map<String, Object> c) =>
                q.isEmpty ||
                (c['name'] as String).toLowerCase().contains(q) ||
                (c['subjectId'] as String).toLowerCase().contains(q) ||
                exact(c);
            final found = [
              for (final c in catalog)
                if ((all || c['available'] == true) && match(c))
                  {...c, 'exact': exact(c)}
            ];
            return okJson(jsonEncode([
              ...found.where((c) => c['exact'] == true),
              ...found.where((c) => c['exact'] != true),
            ]));
          case 'apiExecutionInfo':
            return okJson(jsonEncode([
              {
                if (date != null) 'date': date,
                'object': 'Магазин №1',
                'template': 'Пересчёт',
                'answered': 0,
                'total': 1,
                'finished': false,
              }
            ]));
          case 'apiExecutionBundle':
            return okJson(bundleJson(
              info: {
                if (date != null) 'date': date,
                'object': 'Магазин №1',
                'template': 'Пересчёт',
                'answered': 0,
                'total': 1,
                'finished': false,
              },
              fields: [
                {
                  'sectionIndex': 1,
                  'section': 'Позиции',
                  'fieldIndex': 1,
                  'code': 'positions',
                  'name': 'Позиции',
                  'type': 'table',
                  'refKind': 'item',
                  'rowSource': 'host',
                  'allowManual': true,
                }
              ],
              columns: columns,
              rows: rowsOut,
              // первый эшелон, как фильтрует сервер: только доступные на объекте
              subjects: [
                for (final c in catalog)
                  if (c['available'] == true) {'fieldCode': 'positions', ...c}
              ],
            ));
          default:
            return okJson('[]');
        }
      });

  static const negativeRefusal =
      'В этой колонке значение не может быть меньше 0';

  static const _columns = [
    {
      'fieldCode': 'positions',
      'colCode': 'plan',
      'name': 'Учёт',
      'type': 'number',
      'readonly': true,
      'colIndex': 1,
    },
    {
      'fieldCode': 'positions',
      'colCode': 'fact',
      'name': 'Факт',
      'type': 'number',
      'compareTo': 'plan',
      'colIndex': 2,
    },
    {
      'fieldCode': 'positions',
      'colCode': 'diff',
      'name': 'Расхожд.',
      'type': 'number',
      'readonly': true,
      'calcKind': 'diff',
      'operandA': 'fact',
      'operandB': 'plan',
      'totalMode': 'sum',
      'colIndex': 3,
    },
    {
      'fieldCode': 'positions',
      'colCode': 'cost',
      'name': 'Стоимость',
      'type': 'number',
      'readonly': true,
      'calcKind': 'product',
      'operandA': 'fact',
      'constB': 2.5,
      'totalMode': 'sum',
      'colIndex': 4,
    },
  ];

}

/// Строка со всеми колонками — заготовка для проверок расчёта без сервера.
FillRowData _row(Map<String, double?> numbers, {Map<String, double?>? prev}) {
  final r = FillRowData(1, rowKey: 'k1');
  r.numbers.addAll(numbers);
  if (prev != null) r.prevNumbers.addAll(prev);
  return r;
}

/// Табличное поле с одной строкой, разобранное из ответа сервера: [columns] — колонки
/// как в агрегате, [cells] — числа строки по коду колонки.
FillField _parsed(
        List<Map<String, Object?>> columns, Map<String, double?> cells) =>
    assembleFillFields(
      const [
        {'sectionIndex': 1, 'fieldIndex': 1, 'code': 'positions', 'type': 'table'}
      ],
      const [],
      [
        for (final c in columns) {'fieldCode': 'positions', ...c}
      ],
      [
        for (final c in columns)
          {
            'fieldCode': 'positions',
            'rowIndex': 1,
            'rowKey': 'k',
            'colCode': c['colCode'],
            'number': cells[c['colCode']],
          }
      ],
    ).single;

FillField _tableField(List<FillColumn> columns, List<FillRowData> rows,
        {bool allowManual = false}) =>
    FillField(
      sectionIndex: 1,
      fieldIndex: 1,
      code: 'positions',
      name: 'Позиции',
      type: 'table',
      allowManual: allowManual,
      columns: columns,
      rows: rows,
    );

int _seq = 0;

void main() {
  initTestEnv();

  late Settings settings;
  late Session session;
  late _Server server;

  setUp(() {
    resetMockStores();
    settings = Settings(baseUrl: 'http://test.local:9080');
    session = Session(
        login: 'ivanov', name: 'Иванов И.И.', token: 'token', signedIn: true);
    server = _Server();
  });

  Future<LocalDb> openDb() async {
    final db = await LocalDb.open(
        't36943_${DateTime.now().microsecondsSinceEpoch}_${_seq++}');
    addTearDown(() async => db.close());
    return db;
  }

  FillController controller(LocalDb db) {
    final c = FillController(
      db: db,
      api: ApiClient(settings, session, client: server.client),
      taskId: 'ST1',
    );
    addTearDown(c.dispose);
    return c;
  }

  // ===== расчёт: та же арифметика, что в ColumnCalc.lsf =====

  group('расчёт', () {
    test('произведение колонки на константу — цена одна на всю таблицу', () {
      const cost = FillColumn(
          fieldCode: 'f',
          code: 'cost',
          type: 'number',
          calcKind: 'product',
          operandA: 'fact',
          constB: 2.5);
      final r = _row({'fact': 4});
      expect(r.cellValue(cost), 10);
    });

    test('расхождение — разность двух колонок', () {
      const diff = FillColumn(
          fieldCode: 'f',
          code: 'diff',
          type: 'number',
          calcKind: 'diff',
          operandA: 'fact',
          operandB: 'plan');
      expect(_row({'fact': 7, 'plan': 10}).cellValue(diff), -3);
    });

    test('незаполненный операнд оставляет ячейку пустой, а не нулём', () {
      const diff = FillColumn(
          fieldCode: 'f',
          code: 'diff',
          type: 'number',
          calcKind: 'diff',
          operandA: 'fact',
          operandB: 'plan');
      expect(_row({'plan': 10}).cellValue(diff), isNull);
    });

    test('расход прибора — разность с прошлой проверкой', () {
      const used = FillColumn(
          fieldCode: 'f',
          code: 'used',
          type: 'number',
          calcKind: 'reading',
          operandA: 'reading');
      final r = _row({'reading': 1250}, prev: {'reading': 1200});
      expect(r.cellValue(used), 50);
    });

    test('на первой проверке расхода нет — прошлого показания не существует', () {
      const used = FillColumn(
          fieldCode: 'f',
          code: 'used',
          type: 'number',
          calcKind: 'reading',
          operandA: 'reading');
      expect(_row({'reading': 1250}).cellValue(used), isNull);
    });

    test('стоимость расхода — расход на тариф колонки', () {
      const cost = FillColumn(
          fieldCode: 'f',
          code: 'cost',
          type: 'number',
          calcKind: 'readingCost',
          operandA: 'reading',
          constB: 0.2);
      final r = _row({'reading': 1250}, prev: {'reading': 1200});
      expect(r.cellValue(cost), closeTo(10, 0.0001));
    });

    test('неизвестный вид расчёта не выдумывает число', () {
      const weird = FillColumn(
          fieldCode: 'f',
          code: 'x',
          type: 'number',
          calcKind: 'quantumFlux',
          operandA: 'fact');
      expect(_row({'fact': 4}).cellValue(weird), isNull);
    });
  });

  group('итоги', () {
    const fact = FillColumn(
        fieldCode: 'f', code: 'fact', type: 'number', totalMode: 'sum');
    const avg = FillColumn(
        fieldCode: 'f', code: 'fact', type: 'number', totalMode: 'avg');
    const cnt = FillColumn(
        fieldCode: 'f', code: 'fact', type: 'number', totalMode: 'count');
    const plain = FillColumn(fieldCode: 'f', code: 'fact', type: 'number');

    List<FillRowData> rows() =>
        [_row({'fact': 2}), _row({'fact': 5}), _row({})];

    test('сумма считается по заполненным строкам', () {
      expect(_tableField([fact], rows()).columnTotal(fact), 7);
    });

    test('среднее делит на заполненные, а не на все строки', () {
      expect(_tableField([avg], rows()).columnTotal(avg), 3.5);
    });

    test('количество считает заполненные ячейки', () {
      expect(_tableField([cnt], rows()).columnTotal(cnt), 2);
    });

    test('у колонки без режима итога итога нет', () {
      expect(_tableField([plain], rows()).columnTotal(plain), isNull);
    });

    test('итог вычисляемой колонки суммирует посчитанное на телефоне', () {
      const cost = FillColumn(
          fieldCode: 'f',
          code: 'cost',
          type: 'number',
          calcKind: 'product',
          operandA: 'fact',
          constB: 2,
          totalMode: 'sum');
      // ни одной ячейки cost в данных нет — сумма берётся из расчёта
      expect(_tableField([cost], rows()).columnTotal(cost), 14);
    });
  });

  // ===== сборка строк: ключ, а не индекс =====

  // ===== расхождение: то же правило, что mismatch в ColumnCalc.lsf =====

  group('расхождение', () {
    /// Колонка «Снято» из ответа сервера и строка с остатком [stock] и фактом [fact].
    bool bad(Map<String, Object?> column, {double? stock, double? fact}) {
      final f = _parsed([
        {'colCode': 'stock', 'type': 'number', 'colIndex': 1},
        {'colCode': 'fact', 'type': 'number', 'colIndex': 2, ...column},
      ], {
        'stock': stock,
        'fact': fact
      });
      return f.rows.single.cellMismatch(f.columns.last, f.columns);
    }

    test('норма с одной границей: вторая не проверяется, граница — в норме', () {
      const from0 = {'minNorm': 0};
      expect(bad(from0, fact: -0.5), isTrue);
      expect(bad(from0, fact: 0), isFalse);
      expect(bad(from0, fact: 1000), isFalse);
      const to10 = {'maxNorm': 10};
      expect(bad(to10, fact: 10.5), isTrue);
      expect(bad(to10, fact: 10), isFalse);
      expect(bad(to10, fact: -1000), isFalse);
    });

    test('норма с двумя границами; пустая ячейка — не нарушение', () {
      const norm = {'minNorm': 2, 'maxNorm': 6};
      expect(bad(norm, fact: 1.9), isTrue);
      expect(bad(norm, fact: 2), isFalse);
      expect(bad(norm, fact: 6), isFalse);
      expect(bad(norm, fact: 6.1), isTrue);
      expect(bad(norm), isFalse);
    });

    test('режимы: равно — любое отличие, не больше — выше образца, не меньше — '
        'ниже', () {
      // режим → расхождение при факте 8, 10 и 12 против остатка 10
      const expected = {
        'eq': [true, false, true],
        'le': [false, false, true],
        'ge': [true, false, false],
      };
      for (final MapEntry(key: mode, value: want) in expected.entries) {
        final column = {'compareTo': 'stock', 'compareMode': mode};
        expect([for (final v in [8.0, 10.0, 12.0]) bad(column, stock: 10, fact: v)],
            want,
            reason: mode);
      }
    });

    test('пустой образец и пустая ячейка — не расхождение ни в одном режиме', () {
      for (final mode in ['eq', 'le', 'ge']) {
        final column = {'compareTo': 'stock', 'compareMode': mode};
        expect(bad(column, fact: 5), isFalse, reason: '$mode, нет образца');
        expect(bad(column, stock: 5), isFalse, reason: '$mode, нет значения');
      }
    });

    test('норма проверяется и там, где сравнение прошло', () {
      const column = {
        'minNorm': 0,
        'compareTo': 'stock',
        'compareMode': 'le',
      };
      expect(bad(column, stock: 10, fact: -1), isTrue);
      expect(bad(column, fact: -1), isTrue, reason: 'образца нет, норма есть');
    });

    test('образец — расчётная колонка: сравнивается её расчёт', () {
      final f = _parsed([
        {'colCode': 'qty', 'type': 'number', 'colIndex': 1},
        {
          'colCode': 'sum',
          'type': 'number',
          'colIndex': 2,
          'calcKind': 'product',
          'operandA': 'qty',
          'constB': 3,
        },
        {
          'colCode': 'fact',
          'type': 'number',
          'colIndex': 3,
          'compareTo': 'sum',
          'compareMode': 'le',
        },
      ], {
        'qty': 1.1,
        'fact': 3.3
      });
      final row = f.rows.single;
      // 1,1 × 3 в двоичной арифметике — 3,3000000000000003
      expect(row.cellMismatch(f.columns.last, f.columns), isFalse);
      row.numbers['fact'] = 3.4;
      expect(row.cellMismatch(f.columns.last, f.columns), isTrue);
    });

    test('старый сервер: без ключей — сравнение на равенство, минус разрешён', () {
      const column = {'compareTo': 'stock'};
      expect(bad(column, stock: 10, fact: 8), isTrue);
      expect(bad(column, stock: 10, fact: 12), isTrue);
      expect(bad(column, stock: 10, fact: 10), isFalse);
      final col = FillColumn.fromJson(const {'colCode': 'fact', 'type': 'number'});
      expect(col.compareMode, CompareMode.eq);
      expect(col.nonNegative, isFalse);
    });

    test('«да/нет» под норму не попадает: единица в модели — не число', () {
      final f = _parsed([
        {'colCode': 'tag', 'type': 'boolean', 'colIndex': 1, 'minNorm': 5},
      ], {
        'tag': 1
      });
      expect(f.mismatchedRows, 0);
    });

    test('строка считается один раз; на обязательные фото и примечание '
        'расхождение таблицы не влияет', () {
      final f = _parsed([
        {'colCode': 'a', 'type': 'number', 'colIndex': 1, 'minNorm': 0},
        {'colCode': 'b', 'type': 'number', 'colIndex': 2, 'minNorm': 0},
      ], {
        'a': -1,
        'b': -1
      });
      expect(f.mismatchedRows, 1);
      expect(f.nonconformity, isFalse);
    });
  });

  test('строки разбираются по ключу: одинаковый индекс не склеивает их', () {
    final fields = assembleFillFields(
      [
        {
          'sectionIndex': 1,
          'fieldIndex': 1,
          'code': 'positions',
          'type': 'table'
        }
      ],
      const [],
      _Server._columns,
      [
        // две строки, созданные офлайн на разных устройствах: индекс у обеих 1
        {
          'fieldCode': 'positions',
          'rowIndex': 1,
          'rowKey': 'aaa',
          'subject': 'Молоко',
          'colCode': 'fact',
          'number': 3
        },
        {
          'fieldCode': 'positions',
          'rowIndex': 1,
          'rowKey': 'bbb',
          'subject': 'Хлеб',
          'offSystem': true,
          'colCode': 'fact',
          'number': 8
        },
      ],
    );
    final rows = fields.single.rows;
    expect(rows.length, 2);
    expect(rows.map((r) => r.subject), containsAll(['Молоко', 'Хлеб']));
    expect(rows.firstWhere((r) => r.rowKey == 'bbb').offSystem, isTrue);
  });

  test('прошлое показание приезжает в строку и участвует в расчёте', () {
    final fields = assembleFillFields(
      [
        {
          'sectionIndex': 1,
          'fieldIndex': 1,
          'code': 'positions',
          'type': 'table'
        }
      ],
      const [],
      const [
        {
          'fieldCode': 'positions',
          'colCode': 'reading',
          'type': 'number',
          'colIndex': 1
        },
        {
          'fieldCode': 'positions',
          'colCode': 'used',
          'type': 'number',
          'calcKind': 'reading',
          'operandA': 'reading',
          'colIndex': 2
        },
      ],
      const [
        {
          'fieldCode': 'positions',
          'rowIndex': 1,
          'rowKey': 'k',
          'colCode': 'reading',
          'number': 1250,
          'prevNumber': 1200
        },
      ],
    );
    final f = fields.single;
    expect(f.rows.single.cellValue(f.columns.last), 50);
  });

  // ===== очередь строк =====

  test('добавленная позиция уезжает целиком: строка, потом её ячейка', () async {
    final db = await openDb();
    server.seedRow('host-1', 'ITM-1', 'Молоко 3,2 %', cells: {'plan': 10});
    final c = controller(db);
    await c.load();
    final f = c.fields.single;

    final row = await c.addRow(f, subjectId: 'ITM-2', subjectName: 'Хлеб');
    await c.setCellNumber(f, row, f.columns[1], 4);
    await c.syncAll();

    expect(server.rows.length, 2);
    final added = server.rows[row.rowKey]!;
    expect(added['subject'], 'Хлеб');
    expect((added['cells'] as Map)['fact'], 4);
    // строка создаётся раньше, чем правятся её ячейки: имя товара живёт в apiAddRow
    expect(server.order.indexOf('apiAddRow'),
        lessThan(server.order.lastIndexOf('apiSetCell')));
    expect(await c.db.fill.getRowOutbox('ST1'), isEmpty);
  });

  test('повторная отправка той же строки не создаёт вторую', () async {
    final db = await openDb();
    final c = controller(db);
    await c.load();
    final f = c.fields.single;

    final row = await c.addRow(f, subjectId: 'ITM-1', subjectName: 'Молоко');
    await c.syncAll();
    // ретрай очереди: тот же ключ уходит второй раз
    await db.fill.enqueueAddRow('ST1', f.code, row.rowKey,
        subjectId: 'ITM-1',
        subjectName: 'Молоко',
        createdAtIso: DateTime.now().toIso8601String());
    await c.syncAll();

    expect(server.countOf('apiAddRow'), 2);
    expect(server.rows.length, 1);
  });

  test('позиция, добавленная офлайн, переживает перезапуск и доезжает',
      () async {
    final db = await openDb();
    final c = controller(db);
    await c.load();
    server.offline = true;
    final row = await c.addRow(f0(c), subjectId: 'ITM-1', subjectName: 'Молоко');
    await c.setCellNumber(f0(c), row, f0(c).columns[1], 6);

    // «перезапуск приложения»: новый контроллер на той же базе
    final c2 = controller(db);
    await c2.load();
    final restored = f0(c2).rows.singleWhere((r) => r.rowKey == row.rowKey);
    expect(restored.subject, 'Молоко');
    expect(restored.numbers['fact'], 6);
    expect(c2.pendingCount, greaterThan(0));

    server.offline = false;
    await c2.syncAll();
    expect(server.rows[row.rowKey]!['subject'], 'Молоко');
    expect((server.rows[row.rowKey]!['cells'] as Map)['fact'], 6);
    expect(c2.pendingCount, 0);
  });

  test('строка, созданная и убранная офлайн, на сервере не появляется вовсе',
      () async {
    final db = await openDb();
    final c = controller(db);
    await c.load();
    server.offline = true;
    final row = await c.addRow(f0(c), subjectId: 'ITM-1', subjectName: 'Молоко');
    await c.setCellNumber(f0(c), row, f0(c).columns[1], 6);
    await c.deleteRow(f0(c), row);

    expect(await db.fill.getRowOutbox('ST1'), isEmpty);
    expect(await db.fill.getCellOutbox('ST1'), isEmpty);

    server.offline = false;
    await c.syncAll();
    expect(server.rows, isEmpty);
    expect(server.countOf('apiAddRow'), 0);
    expect(server.countOf('apiDeleteRow'), 0);
  });

  test('серверная строка, удалённая офлайн, после синхронизации не воскресает',
      () async {
    final db = await openDb();
    server.seedRow('host-1', 'ITM-1', 'Молоко 3,2 %', cells: {'plan': 10});
    server.seedRow('host-2', 'ITM-2', 'Хлеб', cells: {'plan': 4});
    final c = controller(db);
    await c.load();
    server.offline = true;
    await c.deleteRow(f0(c), f0(c).rows.firstWhere((r) => r.rowKey == 'host-1'));

    // до связи строка уже ушла с экрана — и не возвращается при перезагрузке кэша
    final c2 = controller(db);
    await c2.load();
    expect(f0(c2).rows.map((r) => r.rowKey), ['host-2']);

    server.offline = false;
    await c2.syncAll();
    expect(server.rows.keys, ['host-2']);
    await c2.load();
    expect(f0(c2).rows.map((r) => r.rowKey), ['host-2']);
  });

  test('повтор удаления уже удалённой строки очередь не роняет', () async {
    final db = await openDb();
    server.seedRow('host-1', 'ITM-1', 'Молоко', cells: {'plan': 10});
    final c = controller(db);
    await c.load();
    await c.deleteRow(f0(c), f0(c).rows.single);
    await c.syncAll();
    await db.fill.enqueueDeleteRow('ST1', 'positions', 'host-1',
        createdAtIso: DateTime.now().toIso8601String());
    await c.syncAll();

    expect(server.countOf('apiDeleteRow'), 2);
    expect(await db.fill.getRowOutbox('ST1'), isEmpty);
    expect(c.lastSyncError, isNull);
  });

  test('состав строк виден на экране «Не отправлено»', () async {
    final db = await openDb();
    final c = controller(db);
    await c.load();
    server.offline = true;
    await c.addRow(f0(c), subjectId: 'ITM-1', subjectName: 'Молоко');

    final ops = await loadUnsentOps(db);
    expect(ops.single.detail, contains('строка'));
  });

  // ===== поиск предмета =====

  test('кандидаты табличного поля кэшируются вместе с бланком — офлайн-выбор', () async {
    final db = await openDb();
    final c = controller(db);
    await c.load();
    // связь пропала после загрузки: пикер обязан остаться рабочим, иначе позицию в
    // пересчёт офлайн не добавить вовсе — а это ровно тот случай, ради которого
    // очередь и заведена
    server.offline = true;
    c.online = false;
    final found = await c.searchRowSubjects(f0(c), 'молоко');
    expect(found.single.id, 'ITM-1');
  });

  test('«показать все» открывает то, чего в остатках объекта нет', () async {
    final db = await openDb();
    final c = controller(db);
    await c.load();
    final f = f0(c);

    final near = await c.searchRowSubjects(f, 'кефир');
    expect(near, isEmpty);
    final all = await c.searchRowSubjects(f, 'кефир', allItems: true);
    expect(all.single.id, 'ITM-9');
    expect(all.single.available, isFalse);
  });

  // ===== ввод по штрихкоду и коду (#37192) =====

  test('кэш кандидатов несёт коды и штрихкоды — поиск по ним без связи', () async {
    final db = await openDb();
    final c = controller(db);
    await c.load();
    server.offline = true;
    c.online = false;

    // по штрихкоду упаковки — молоко, и это точное совпадение
    final byBarcode = await c.searchRowSubjects(f0(c), '4810000000028');
    expect(byBarcode.single.id, 'ITM-1');
    expect(byBarcode.single.matchesCode('4810000000028'), isTrue);
    // по коду в другом регистре
    final byId = await c.searchRowSubjects(f0(c), 'itm-2');
    expect(byId.single.id, 'ITM-2');
    expect(byId.single.matchesCode('itm-2'), isTrue);
    // по началу кода — оба доступных, ни один не точный
    final byPrefix = await c.searchRowSubjects(f0(c), 'ITM');
    expect(byPrefix.map((x) => x.id), ['ITM-1', 'ITM-2']);
    expect(byPrefix.any((x) => x.matchesCode('ITM')), isFalse);
    // кэш — только доступное на объекте: кефир по штрихкоду без связи не находится,
    // и «весь справочник» офлайн честно отвечает тем же кэшем
    expect(await c.searchRowSubjects(f0(c), '4810000000066', allItems: true),
        isEmpty);
    // а по названию, как раньше
    expect((await c.searchRowSubjects(f0(c), 'молоко')).single.id, 'ITM-1');
  });

  test('при связи точные совпадения приходят первыми, с exact от сервера', () async {
    final db = await openDb();
    final c = controller(db);
    await c.load();
    final found = await c.searchRowSubjects(f0(c), 'ITM-1');
    expect(found.first.id, 'ITM-1');
    expect(found.first.exact, isTrue);
    expect(found.first.barcodes, ['4810000000011', '4810000000028']);
  });

  test('код, по которому позицию внесли, уезжает со строкой и переживает перезапуск',
      () async {
    final db = await openDb();
    final c = controller(db);
    await c.load();
    server.offline = true;
    // найденная по штрихкоду — со ссылкой; неизвестная — только код, без названия
    final milk = await c.addRow(f0(c),
        subjectId: 'ITM-1', subjectName: 'Молоко', code: '4810000000028');
    final unknown = await c.addRow(f0(c), code: '4810000000998');
    // выбранная по названию — без кода вовсе
    final bread = await c.addRow(f0(c), subjectId: 'ITM-2', subjectName: 'Хлеб');
    expect(milk.subjectCode, '4810000000028');
    expect(milk.title, 'Молоко');
    expect(unknown.title, '4810000000998',
        reason: 'позиция без названия подписана своим кодом');
    expect(bread.subjectCode, isNull);

    final queued = await db.fill.getRowOutbox('ST1');
    expect(queued.map((e) => e['subjectCode']),
        containsAll(['4810000000028', '4810000000998', null]));

    // «перезапуск»: код виден в строке, поднятой из очереди
    final c2 = controller(db);
    await c2.load();
    expect(
        f0(c2).rows.firstWhere((r) => r.rowKey == unknown.rowKey).subjectCode,
        '4810000000998');

    server.offline = false;
    await c2.syncAll();
    expect(server.rows[milk.rowKey]!['code'], '4810000000028');
    expect(server.rows[unknown.rowKey]!['code'], '4810000000998');
    // сервер код только хранит: строка без ссылки остаётся без ссылки (#37192)
    expect(server.rows[unknown.rowKey]!['subjectId'], '');
    expect(server.rows[bread.rowKey]!.containsKey('code'), isFalse,
        reason: 'без кода ключ code не шлётся');

    // и после перезагрузки с сервера код на месте
    await c2.load();
    expect(
        f0(c2).rows.firstWhere((r) => r.rowKey == unknown.rowKey).subjectCode,
        '4810000000998');
    expect(f0(c2).rows.firstWhere((r) => r.rowKey == unknown.rowKey).title,
        '4810000000998');
  });

  test('база версии 28: очередь строк получает колонку кода', () async {
    final key = 'mig37192_${DateTime.now().microsecondsSinceEpoch}';
    final path = p.join(await getDatabasesPath(), 'pulse_tasks_$key.db');
    // очередь строк, какой её оставила версия 28: без колонки кода
    final old = await databaseFactory.openDatabase(path,
        options: OpenDatabaseOptions(
          version: 28,
          onCreate: (db, _) async {
            await db.execute('''
              CREATE TABLE fill_row_outbox (
                taskId TEXT NOT NULL, fieldCode TEXT NOT NULL, rowKey TEXT NOT NULL,
                op TEXT NOT NULL, subjectId TEXT, subjectName TEXT,
                createdAt TEXT NOT NULL,
                PRIMARY KEY (taskId, fieldCode, rowKey)
              )''');
          },
        ));
    await old.insert('fill_row_outbox', {
      'taskId': 'ST1',
      'fieldCode': 'positions',
      'rowKey': 'k0',
      'op': 'add',
      'subjectName': 'Молоко',
      'createdAt': DateTime.now().toIso8601String(),
    });
    await old.close();

    final db = await LocalDb.open(key);
    // старая строка очереди цела — без кода
    final kept = (await db.fill.getRowOutbox('ST1')).single;
    expect(kept['subjectName'], 'Молоко');
    expect(kept['subjectCode'], isNull);
    // а новая ставится уже с кодом
    await db.fill.enqueueAddRow('ST1', 'positions', 'k1',
        subjectCode: '4810000000998',
        createdAtIso: DateTime.now().toIso8601String());
    expect(
        (await db.fill.getRowOutbox('ST1'))
            .firstWhere((e) => e['rowKey'] == 'k1')['subjectCode'],
        '4810000000998');
    await db.close();
    await databaseFactory.deleteDatabase(path);
  });

  // ===== экран =====

  testWidgets('«+ позиция» показана только полю с ручным добавлением',
      (tester) async {
    const cols = [
      FillColumn(fieldCode: 'positions', code: 'fact', type: 'number'),
    ];
    Future<void> pump(bool allowManual) async {
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: FillFieldTile(
            field: _tableField(cols, [
              _row({'fact': 1})
            ], allowManual: allowManual),
            onComment: (_) {},
            actions: FieldActions(
              onOption: (_) {},
              onNumber: (_) {},
              onText: (_) {},
              onBool: (_) {},
              onDatePick: () {},
              onScan: () {},
              onPhoto: () {},
              onRemovePhoto: () {},
              onDeleteShot: (_) {},
              onCell: (_, __, ___) {},
              onAddRow: (_, __, {code}) async => null,
              onDeleteRow: (_) {},
              onRowSubjectSearch: (_, {allItems = false}) async => const [],
              onRef: (_, __) {},
              onRefSearch: (_) async => const [],
            ),
          ),
        ),
      ));
      await tester.pump();
    }

    await pump(true);
    expect(find.text('позиция'), findsOneWidget);

    await pump(false);
    expect(find.text('позиция'), findsNothing);
  });

  testWidgets('расчёт и итог обновляются на вводе, не дожидаясь отправки',
      (tester) async {
    const cols = [
      FillColumn(fieldCode: 'positions', code: 'fact', type: 'number'),
      FillColumn(
          fieldCode: 'positions',
          code: 'cost',
          type: 'number',
          readonly: true,
          calcKind: 'product',
          operandA: 'fact',
          constB: 2,
          totalMode: 'sum'),
    ];
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: FillFieldTile(
          field: _tableField(cols, [_row({})], allowManual: true),
          onComment: (_) {},
          actions: FieldActions(
            onOption: (_) {},
            onNumber: (_) {},
            onText: (_) {},
            onBool: (_) {},
            onDatePick: () {},
            onScan: () {},
            onPhoto: () {},
            onRemovePhoto: () {},
            onDeleteShot: (_) {},
            onCell: (_, __, ___) {},
            onAddRow: (_, __, {code}) async => null,
            onDeleteRow: (_) {},
            onRowSubjectSearch: (_, {allItems = false}) async => const [],
            onRef: (_, __) {},
            onRefSearch: (_) async => const [],
          ),
        ),
      ),
    ));
    await tester.pump();

    await tester.enterText(find.byType(TextField).first, '3');
    await tester.pump();
    // 3 × 2 = 6 — и в ячейке стоимости, и в итоге под таблицей, до всякой отправки
    expect(find.text('6'), findsNWidgets(2));
  });

  testWidgets('тап мимо числовой ячейки закрывает ввод и уносит значение',
      (tester) async {
    // Цифровая клавиатура iOS не имеет «Готово» — тап в сторону там единственный
    // жест «закончил»; значение обязано уехать, как будто нажали return.
    const cols = [
      FillColumn(fieldCode: 'positions', code: 'fact', type: 'number'),
    ];
    final sent = <double?>[];
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: FillFieldTile(
          field: _tableField(cols, [_row({})], allowManual: true),
          onComment: (_) {},
          actions: FieldActions(
            onOption: (_) {},
            onNumber: (_) {},
            onText: (_) {},
            onBool: (_) {},
            onDatePick: () {},
            onScan: () {},
            onPhoto: () {},
            onRemovePhoto: () {},
            onDeleteShot: (_) {},
            onCell: (_, __, v) => sent.add(v),
            onAddRow: (_, __, {code}) async => null,
            onDeleteRow: (_) {},
            onRowSubjectSearch: (_, {allItems = false}) async => const [],
            onRef: (_, __) {},
            onRefSearch: (_) async => const [],
          ),
        ),
      ),
    ));
    await tester.pump();

    await tester.enterText(find.byType(TextField).first, '7');
    await tester.pump();
    // тап по заголовку поля — мимо ячейки: клавиатуру надо погасить
    await tester.tapAt(const Offset(20, 40));
    await tester.pump();

    expect(sent, [7]);
  });

  // ===== миграция =====

  test('база версии 24: очередь ячеек переезжает на ключ, строки появляются',
      () async {
    final key = 'mig36943_${DateTime.now().microsecondsSinceEpoch}';
    final path = p.join(await getDatabasesPath(), 'pulse_tasks_$key.db');
    // база, какой её оставила версия 24: ячейки адресуются индексом строки,
    // очереди состава строк нет вовсе
    final old = await databaseFactory.openDatabase(path,
        options: OpenDatabaseOptions(
          version: 24,
          onCreate: (db, _) async {
            await db.execute('''
              CREATE TABLE fill_cell_outbox (
                taskId TEXT NOT NULL, fieldCode TEXT NOT NULL,
                rowIndex INTEGER NOT NULL, colCode TEXT NOT NULL,
                number REAL, text TEXT, createdAt TEXT NOT NULL,
                PRIMARY KEY (taskId, fieldCode, rowIndex, colCode)
              )''');
          },
        ));
    await old.insert('fill_cell_outbox', {
      'taskId': 'ST1',
      'fieldCode': 'positions',
      'rowIndex': 1,
      'colCode': 'fact',
      'number': 5,
      'createdAt': DateTime.now().toIso8601String(),
    });
    await old.close();

    final db = await LocalDb.open(key);
    // правка, адресованная индексом, теряется намеренно: индекс в ключ не
    // превращается, а угадывать, какой строке она принадлежала, значит записать её
    // в чужую — сервер с #36779 индексов не знает вовсе
    expect(await db.fill.getCellOutbox('ST1'), isEmpty);

    // а обе очереди работают в новой адресации
    await db.fill.enqueueCell('ST1', 'positions', 'k1', 'fact',
        number: 5, createdAtIso: DateTime.now().toIso8601String());
    expect((await db.fill.getCellOutbox('ST1')).single['rowKey'], 'k1');
    await db.fill.enqueueAddRow('ST1', 'positions', 'k1',
        subjectName: 'Молоко', createdAtIso: DateTime.now().toIso8601String());
    expect((await db.fill.getRowOutbox('ST1')).single['subjectName'], 'Молоко');
    await db.close();
    await databaseFactory.deleteDatabase(path);
  });

  // ===== ячейки: текст и дата =====

  // ===== «Не меньше 0» и сравнение: сервер и офлайн =====

  group('ограничения ячейки', () {
    const taken = {
      'fieldCode': 'positions',
      'colCode': 'taken',
      'name': 'Снято',
      'type': 'number',
      'minNorm': 0,
      'compareTo': 'plan',
      'compareMode': 'le',
      'nonNegative': true,
      'colIndex': 2,
    };

    test('отказ по ячейке: его слова — у ячейки и в «Не отправлено»; исправленное '
        'уезжает, отметка снимается', () async {
      server.columns = [_Server._columns.first, taken];
      server.seedRow('host-1', 'ITM-1', 'Молоко 3,2 %',
          cells: {'plan': 10, 'taken': 3});
      final db = await openDb();
      final c = controller(db);
      await c.load();

      // минус из очереди прежней версии приложения: экран его теперь не вводит
      await db.fill.enqueueCell('ST1', 'positions', 'host-1', 'taken',
          number: -5, createdAtIso: DateTime.now().toIso8601String());
      await c.load();
      FillRowData row() => f0(c).rows.single;
      expect(row().numbers['taken'], -5, reason: 'значение на месте — исправить');
      expect(row().refused, {'taken': _Server.negativeRefusal});
      expect((server.rows['host-1']!['cells'] as Map)['taken'], 3);
      final op = (await loadUnsentOps(db)).single;
      expect(op.refused, isTrue);
      expect(op.error, 'Отклонено сервером: ${_Server.negativeRefusal}');

      await c.setCellNumber(f0(c), row(), f0(c).columns.last, 5);
      expect(row().refused, isEmpty);
      await c.syncAll();
      expect(row().refused, isEmpty);
      expect((server.rows['host-1']!['cells'] as Map)['taken'], 5);
      expect(await loadUnsentOps(db), isEmpty);
    });

    test('связь вернулась при открытом бланке: очередь дожал другой контроллер, а '
        'бланк показывает отказ и то, что он снова на связи', () async {
      server.date = '2026-12-29T09:28:00';
      server.columns = [_Server._columns.first, taken];
      server.seedRow('host-1', 'ITM-1', 'Молоко 3,2 %', cells: {'plan': 10});
      server.seedRow('host-2', 'ITM-2', 'Хлеб', cells: {'plan': 10});
      final db = await openDb();
      await controller(db).load();

      server.offline = true;
      final c = controller(db);
      await c.load();
      await db.fill.enqueueCell('ST1', 'positions', 'host-1', 'taken',
          number: -5, createdAtIso: DateTime.now().toIso8601String());
      await c.setCellNumber(f0(c), f0(c).rows[1], f0(c).columns.last, 12);
      await c.syncAll();
      expect(c.online, isFalse);
      expect(c.pendingCount, 2);

      // при возврате сети очередь отправляет SyncCoordinator — своим контроллером
      server.offline = false;
      await controller(db).syncAll();
      await c.reconnect();
      expect(c.online, isTrue);
      expect(c.pendingCount, 1, reason: 'осталась отвергнутая ячейка');
      expect(f0(c).rows[0].refused, {'taken': _Server.negativeRefusal});
      expect(f0(c).rows[1].refused, isEmpty);
    });

    test('без связи расхождение считается по бланку из кэша', () async {
      server.columns = [_Server._columns.first, taken];
      server.seedRow('host-1', 'ITM-1', 'Молоко 3,2 %', cells: {'plan': 10});
      server.seedRow('host-2', 'ITM-2', 'Хлеб', cells: {'plan': 10});
      final db = await openDb();
      await controller(db).load();

      server.offline = true;
      final c = controller(db);
      await c.load();
      final f = f0(c);
      expect(f.columns.last.nonNegative, isTrue);
      expect(f.mismatchedRows, 0);
      await c.setCellNumber(f, f.rows[0], f.columns.last, 12);
      await c.setCellNumber(f, f.rows[1], f.columns.last, 9);
      expect(f.mismatchedRows, 1);
      expect(c.online, isFalse);

      final again = controller(db);
      await again.load();
      expect(f0(again).mismatchedRows, 1, reason: 'и после переоткрытия');
    });
  });

  group('текстовые ячейки и ячейки-даты', () {
    test('правятся текст, код и дата; вариант и расчёт — по-прежнему подписью', () {
      const text = FillColumn(fieldCode: 'x', code: 'lot', type: 'text');
      const scan = FillColumn(fieldCode: 'x', code: 'code', type: 'scan');
      const date = FillColumn(fieldCode: 'x', code: 'until', type: 'date');
      const option = FillColumn(fieldCode: 'x', code: 'grade', type: 'choice');
      const roText =
          FillColumn(fieldCode: 'x', code: 'item', type: 'text', readonly: true);
      expect([text, scan, date].every((c) => c.editable), isTrue);
      expect(option.editable, isFalse);
      expect(roText.editable, isFalse);
      expect(date.isDate, isTrue);
      expect(date.isText, isFalse);
    });

    test('дата ячейки приезжает с сервера строкой ГГГГ-ММ-ДД', () {
      final fields = assembleFillFields(
        [
          {
            'sectionIndex': 1,
            'fieldIndex': 1,
            'code': 'expired',
            'type': 'table'
          }
        ],
        const [],
        const [
          {'fieldCode': 'expired', 'colCode': 'until', 'type': 'date', 'colIndex': 1},
        ],
        const [
          {
            'fieldCode': 'expired',
            'rowIndex': 1,
            'rowKey': 'k',
            'colCode': 'until',
            'date': '2026-07-25',
          },
        ],
      );
      final row = fields.single.rows.single;
      expect(row.texts['until'], '2026-07-25');
      expect(row.hasValue('until'), isTrue);
    });

    test('дата уезжает ключом date, текст — ключом text, очистка — пустым text',
        () async {
      server.columns = [
        ..._Server._columns,
        const {'fieldCode': 'positions', 'colCode': 'until', 'name': 'Годен до', 'type': 'date', 'colIndex': 5},
        const {'fieldCode': 'positions', 'colCode': 'lot', 'name': 'Партия', 'type': 'text', 'colIndex': 6},
      ];
      final db = await openDb();
      server.seedRow('host-1', 'ITM-1', 'Молоко 3,2 %', cells: {'plan': 10});
      final c = controller(db);
      await c.load();
      final f = c.fields.single;
      final row = f.rows.single;
      final until = f.columns.firstWhere((col) => col.code == 'until');
      final lot = f.columns.firstWhere((col) => col.code == 'lot');

      await c.setCellText(f, row, until, '2026-07-25');
      await c.setCellText(f, row, lot, 'П-17');
      await c.syncAll();
      final sentDate = server.cellBodies.firstWhere((b) => b['col'] == 'until');
      expect(sentDate['date'], '2026-07-25');
      expect(sentDate.containsKey('text'), isFalse);
      final sentText = server.cellBodies.firstWhere((b) => b['col'] == 'lot');
      expect(sentText['text'], 'П-17');
      expect(sentText.containsKey('date'), isFalse);

      server.cellBodies.clear();
      await c.setCellText(f0(c), f0(c).rows.single, until, null);
      await c.syncAll();
      final cleared = server.cellBodies.single;
      expect(cleared['text'], '');
      expect(cleared.containsKey('date'), isFalse);
      expect(await c.db.fill.getCellOutbox('ST1'), isEmpty);
    });

    test('дата, поставленная офлайн, видна после перезапуска бланка', () async {
      server.columns = [
        ..._Server._columns,
        const {'fieldCode': 'positions', 'colCode': 'until', 'name': 'Годен до', 'type': 'date', 'colIndex': 5},
      ];
      final db = await openDb();
      server.seedRow('host-1', 'ITM-1', 'Молоко 3,2 %', cells: {'plan': 10});
      final c = controller(db);
      await c.load();
      final until = f0(c).columns.firstWhere((col) => col.code == 'until');
      server.offline = true;
      await c.setCellText(f0(c), f0(c).rows.single, until, '2026-07-25');

      final again = controller(db);
      await again.load();
      expect(f0(again).rows.single.texts['until'], '2026-07-25');
    });
  });
}

/// Единственное табличное поле бланка — читается после каждой перезагрузки заново:
/// `load()` собирает поля с нуля, и ссылка, взятая до неё, указывает на прошлый разбор.
FillField f0(FillController c) => c.fields.single;
