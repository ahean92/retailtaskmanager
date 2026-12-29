// Табличное поле бланка (#36943): колонки с расчётом и строки с предметом.

import '../json.dart';

/// Вариант колонки-выбора: код уезжает на сервер, подпись — в ячейку.
class FillColumnOption {
  final String code;
  final String name;
  const FillColumnOption(this.code, this.name);
}

/// Как ячейка сравнивается с колонкой-образцом ([FillColumn.compareTo]): что считать
/// расхождением. Коды — контракт с сервером (`compareModeCode` в `fillable/Column.lsf`).
enum CompareMode {
  /// Равно: расхождение — любое отличие. Он же — когда ключа нет (старый сервер).
  eq,

  /// Не больше: расхождение — значение больше образца («снято больше остатка»).
  le,

  /// Не меньше: расхождение — значение меньше образца.
  ge;

  static CompareMode parse(String? code) => switch (code) {
        'le' => le,
        'ge' => ge,
        _ => eq,
      };
}

/// A column of a `table`-typed field (from the bundle's columns).
class FillColumn {
  final String fieldCode;
  final String code;
  final String? name;
  final String type; // number/text/scale/…
  final String? unit;
  final double? minNorm;
  final double? maxNorm;
  final bool readonly;
  final int colIndex;
  final String? compareTo; // code of the column this one is compared against
  final CompareMode compareMode;

  /// «Не меньше 0»: минус в колонке — ошибка ввода, сервер такую ячейку не примет. Нет
  /// ключа — минус разрешён: 6.2 не шлёт BOOLEAN при false, так что о старом сервере
  /// отсутствие ключа не говорит.
  final bool nonNegative;

  /// Вид расчёта колонки (#36943): `product` / `diff` / `sum` / `reading` /
  /// `readingCost`; null — колонка вводится, а не считается. Набор — контракт с
  /// сервером (`fillable/ColumnCalc.lsf`): та же арифметика написана здесь, чтобы
  /// стоимость и расхождение появлялись у полки, а не после синхронизации. Новый
  /// вид на сервере — это новый релиз приложения, и так задумано (дизайн, раздел 6).
  final String? calcKind;

  /// Операнды расчёта: код соседней колонки либо, если кода нет, константа колонки —
  /// «расход × тариф», где тариф один на всю таблицу, иначе не выражается.
  final String? operandA;
  final String? operandB;
  final double? constA;
  final double? constB;

  /// Итог по колонке: `sum` / `avg` / `count`; null — итога у колонки нет.
  final String? totalMode;

  /// Обязательная колонка: в каждой строке таблицы у неё должно быть значение, иначе
  /// бланк не завершается — то же правило, что `tableIncomplete` на сервере.
  final bool required;

  /// Варианты колонки-выбора (код и подпись). Старый сервер их не шлёт — тогда ячейка
  /// показывает подпись, пришедшую со строкой, и не редактируется.
  final List<FillColumnOption> options;

  /// Колонка считается, а не вводится: телефон её не правит, apiSetCell ввод в неё не
  /// принимает. На сервере приоритет у записанного числа (`cellValue = OVERRIDE
  /// cellNumber, calcCell` — первое не-NULL), поэтому число, внесённое в такую колонку
  /// другим путём (десктоп), телефон не покажет: здесь всегда расчёт.
  bool get computed => calcKind != null && calcKind!.isNotEmpty;

  /// Ячейку можно править: не помечена только для чтения, не вычисляемая и вводится
  /// с клавиатуры (число, текст, код), выбором даты, варианта из набора колонки или
  /// «да/нет». Выбор без вариантов — только подписью.
  bool get editable =>
      !readonly &&
      !computed &&
      (isNumber || isText || isDate || isBool || (isChoice && options.isNotEmpty));

  /// Обязательная ячейка — та, в которую можно что-то вписать: колонка только для
  /// чтения и расчётная обязательной быть не могут, их заполняет не человек.
  bool get requiredInput => required && !readonly && !computed;

  /// Выбор из набора: «Выбор» и прежняя «Шкала». Значение — код варианта в
  /// [FillRowData.texts], тем же видом едет в офлайн-очереди ячеек.
  bool get isChoice => type == 'choice' || type == 'scale';

  /// «Да/нет»: в [FillRowData.numbers] — 1 или 0, в очереди ячеек — числом, его сервер
  /// и принимает (apiSetCell).
  bool get isBool => type == 'boolean';

  /// Подпись варианта по коду; неизвестный код показывается как есть.
  String? optionName(String? code) {
    if (code == null) return null;
    for (final o in options) {
      if (o.code == code) return o.name;
    }
    return null;
  }

  bool get isNumber => type == 'number';

  /// Текст и код: код в ячейке набирают руками, сканер — у строки, а не у ячейки.
  bool get isText => type == 'text' || type == 'scan';

  /// Дата хранится в [FillRowData.texts] строкой ГГГГ-ММ-ДД — тем же видом, в котором
  /// её отдаёт сервер и держит офлайн-очередь ячеек.
  bool get isDate => type == 'date';

  const FillColumn({
    required this.fieldCode,
    required this.code,
    this.name,
    this.type = 'text',
    this.unit,
    this.minNorm,
    this.maxNorm,
    this.readonly = false,
    this.colIndex = 0,
    this.compareTo,
    this.compareMode = CompareMode.eq,
    this.nonNegative = false,
    this.calcKind,
    this.operandA,
    this.operandB,
    this.constA,
    this.constB,
    this.totalMode,
    this.required = false,
    this.options = const [],
  });

  factory FillColumn.fromJson(Map<String, dynamic> j) => FillColumn(
        fieldCode: j['fieldCode']?.toString() ?? '',
        code: j['colCode']?.toString() ?? '',
        name: j['name']?.toString(),
        type: j['type']?.toString() ?? 'text',
        unit: j['unit']?.toString(),
        minNorm: jsonNum(j['minNorm']),
        maxNorm: jsonNum(j['maxNorm']),
        readonly: j['readonly'] == true,
        colIndex: jsonInt(j['colIndex']) ?? 0,
        compareTo: j['compareTo']?.toString(),
        compareMode: CompareMode.parse(jsonStr(j['compareMode'])),
        nonNegative: j['nonNegative'] == true,
        calcKind: jsonStr(j['calcKind']),
        operandA: jsonStr(j['operandA']),
        operandB: jsonStr(j['operandB']),
        constA: jsonNum(j['constA']),
        constB: jsonNum(j['constB']),
        totalMode: jsonStr(j['totalMode']),
        required: j['required'] == true,
        options: [
          for (final o in jsonMaps(j['options']))
            if (jsonStr(o['code']) != null)
              FillColumnOption(jsonStr(o['code'])!,
                  jsonStr(o['name']) ?? jsonStr(o['code'])!),
        ],
      );
}

/// One row of a table field, holding a cell value per column code (local state).
///
/// Адресуется [rowKey] — uuid, сгенерированный на телефоне в момент создания строки
/// (#36943), ровно как `clientId` задачи в #36714. Индекс остался только для порядка
/// показа: две строки, созданные офлайн на разных устройствах, получают один и тот же
/// индекс, и правка по нему уходит мимо строки.
class FillRowData {
  final int rowIndex;

  /// Ключ строки.
  final String rowKey;

  /// Предмет строки: ссылка в справочник ([subjectId]) и имя-снимок ([subject]).
  /// Свободно введённый предмет — имя без ссылки.
  final String? subjectId;
  final String? subject;

  /// Позиции нет в остатках объекта (#36780) — находка, ради которой в пикере есть
  /// «показать все». Считает сервер: телефон остатков объекта не знает.
  final bool offSystem;

  /// Код, по которому позицию внесли у полки (#37192): отсканированный штрихкод или
  /// набранный код, как есть. Есть и у строки без ссылки на справочник — код
  /// неизвестного товара и есть то, что нужно при разборе расхождения.
  final String? subjectCode;

  final Map<String, double?> numbers = {};
  final Map<String, String?> texts = {};

  /// Подпись варианта, пришедшая со строкой с сервера (`optionName`): ею ячейка-выбор
  /// показывается, когда вариантов колонки у телефона нет.
  final Map<String, String?> optionNames = {};

  /// Значение той же ячейки в ПРОШЛОЙ проверке — операнд расчёта расхода прибора
  /// (`reading`): расход есть разность с прошлым показанием, и без этой карты телефон
  /// посчитать его не может. Пусто на первой проверке — тогда расход честно пуст.
  final Map<String, double?> prevNumbers = {};

  /// Ячейки, значение которых сервер не принял, — код колонки и его слова. Значение
  /// остаётся в ячейке, чтобы его исправили, но сохранённым не выглядит.
  final Map<String, String> refused = {};

  FillRowData(this.rowIndex,
      {this.rowKey = '',
      this.subjectId,
      this.subject,
      this.offSystem = false,
      this.subjectCode});

  /// Заголовок строки: название предмета, а у позиции без названия — её код.
  String? get title {
    if ((subject ?? '').isNotEmpty) return subject;
    if ((subjectCode ?? '').isNotEmpty) return subjectCode;
    return null;
  }

  bool hasValue(String colCode) =>
      numbers[colCode] != null ||
      (texts[colCode] != null && texts[colCode]!.isNotEmpty);

  /// Значение ячейки так, как его видит сервер: введённое число, а для вычисляемой
  /// колонки — результат расчёта. Одна формула на показ ячейки, итог колонки и
  /// сравнение. Расчёт округляется до четырёх знаков, как `NUMERIC[18,4]` на сервере:
  /// иначе 1,1 × 3 давало 3,3000000000000003 и расходилось с колонкой, где стоит 3,3.
  double? cellValue(FillColumn col) {
    if (!col.computed) return numbers[col.code];
    final v = _calc(col);
    return v == null ? null : (v * 10000).roundToDouble() / 10000;
  }

  /// Расхождение ячейки — то же правило, что `mismatch` в `fillable/ColumnCalc.lsf`:
  /// значение вне нормы колонки либо не прошло сравнение с колонкой-образцом
  /// ([columns] — колонки таблицы, образец ищется среди них). Незаданная граница, пустая
  /// ячейка и пустой образец расхождения не дают. Обе стороны — через [cellValue]:
  /// образец бывает и расчётной колонкой.
  bool cellMismatch(FillColumn col, List<FillColumn> columns) {
    final v = _measured(col);
    if (v == null) return false;
    if (col.minNorm != null && v < col.minNorm!) return true;
    if (col.maxNorm != null && v > col.maxNorm!) return true;
    for (final c in columns) {
      if (c.code != col.compareTo) continue;
      final sample = _measured(c);
      if (sample == null) return false;
      return switch (col.compareMode) {
        CompareMode.eq => v != sample,
        CompareMode.le => v > sample,
        CompareMode.ge => v < sample,
      };
    }
    return false;
  }

  /// Расхождение строки — хотя бы в одной ячейке (`rowMismatch` на сервере).
  bool mismatch(List<FillColumn> columns) =>
      columns.any((c) => cellMismatch(c, columns));

  /// «Да/нет» лежит в [numbers] единицей и нулём, но числом не является: на сервере это
  /// отдельное значение, под норму и сравнение оно не попадает.
  double? _measured(FillColumn col) => col.isBool ? null : cellValue(col);

  /// В ячейке есть значение любого вида — введённое (число, текст, вариант, дата,
  /// «да/нет») или посчитанное. По нему итог `count`, как `columnCount` на сервере.
  bool hasAnyValue(FillColumn col) => hasValue(col.code) || cellValue(col) != null;

  /// Та же арифметика, что `calcCell` в `fillable/ColumnCalc.lsf`. Незаполненный
  /// операнд оставляет ячейку пустой — сервер на NULL тоже не считает, и «0» вместо
  /// пусто читалось бы как «посчитано и вышел ноль».
  ///
  /// Операнд-колонка читается СЫРОЙ ячейкой, а не своим расчётом: `operandValue` на
  /// сервере тоже берёт `cellNumber`, а не `cellValue`, и расчёт по расчёту не
  /// цепляется — иначе две стороны разошлись бы на первом же таком шаблоне.
  double? _calc(FillColumn col) {
    double? operand(String? code, double? constant) {
      if (code == null) return constant;
      return numbers[code];
    }

    final a = operand(col.operandA, col.constA);
    final b = operand(col.operandB, col.constB);
    switch (col.calcKind) {
      case 'product':
        return (a == null || b == null) ? null : a * b;
      case 'diff':
        return (a == null || b == null) ? null : a - b;
      case 'sum':
        return (a == null || b == null) ? null : a + b;
      case 'reading':
        return _consumption(col);
      case 'readingCost':
        final used = _consumption(col);
        return (used == null || col.constB == null) ? null : used * col.constB!;
      default:
        // вид расчёта, которого это приложение ещё не знает: показываем пусто, а
        // после синхронизации значение приедет с сервера — молча врать хуже
        return null;
    }
  }

  /// Расход прибора: текущее показание минус показание прошлой проверки. Прошлого
  /// нет — расхода нет (первая проверка), ровно как `consumption` на сервере.
  double? _consumption(FillColumn col) {
    final readingCode = col.operandA;
    if (readingCode == null) return null;
    final now = numbers[readingCode];
    final was = prevNumbers[readingCode];
    return (now == null || was == null) ? null : now - was;
  }
}
