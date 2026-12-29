import 'dart:io';

import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';

import '../../../models/fill.dart';
import '../../theme.dart';

/// Что бланк умеет делать с полем — колбэки экрана заполнения одним значением, чтобы
/// редактор типа получал их разом, а не полутора десятками параметров. В просмотре
/// ([readOnly], #36778) их нет: экран просмотра отдаёт плитке только поле, и редактор
/// рисует значение, а не контрол. Собирает их FillFieldTile из своих параметров.
class FieldActions {
  /// null — ответ снят (повторное нажатие выбранного варианта).
  final void Function(String? optionCode)? onOption;
  final void Function(double? value)? onNumber;
  final void Function(String? text)? onText;
  final void Function(bool? value)? onBool;
  final VoidCallback? onDatePick;

  /// Стереть дату поля. null — кнопки «очистить» нет (просмотр).
  final VoidCallback? onDateClear;
  final VoidCallback? onScan;
  final VoidCallback? onPhoto;

  /// Снять кадр сразу из названного источника — плитки «Камера» и «Галерея»
  /// редизайна (#37411, п. 6) идут мимо листа-выбора. null — экран умеет только
  /// открывать выбор ([onPhoto]); в просмотре нет и его.
  final void Function(ImageSource source)? onPhotoSource;
  final VoidCallback? onRemovePhoto;
  final void Function(FillShot shot)? onDeleteShot;
  final void Function(FillRowData row, FillColumn col, double? value)? onCell;
  /// Текстовая ячейка или ячейка-дата (ГГГГ-ММ-ДД); null — очистка.
  final void Function(FillRowData row, FillColumn col, String? value)? onCellText;
  /// Добавить строку; возвращает созданную строку, чтобы редактор поставил курсор в
  /// её первую вводимую ячейку. [code] (#37192) — отсканированный или набранный код.
  final Future<FillRowData?> Function(String? subjectId, String? subjectName,
      {String? code})? onAddRow;
  final void Function(FillRowData row)? onDeleteRow;

  /// Сканер штрихкода для листа «Добавить позицию» (#37192): открыть камеру и вернуть
  /// код, null — человек вышел. null — кнопки сканера в листе нет.
  final Future<String?> Function()? scanCode;
  final Future<List<RefCandidate>> Function(String query, {bool allItems})?
      onRowSubjectSearch;
  final void Function(String? id, String? name)? onRef;
  final Future<List<RefCandidate>> Function(String query)? onRefSearch;

  /// Снимок поля с сервера (просмотр прошлой проверки): миниатюра для галереи,
  /// полный размер по тапу. null — сетевых фото у этого экрана нет.
  final Future<File?> Function(int index, {required bool thumb})? photoLoader;

  /// Байты снимка с сервера не декодировались — стереть его из кэша экрана, чтобы
  /// следующий показ скачал заново. null — стирать нечего.
  final void Function(int index)? onPhotoBroken;
  final bool readOnly;

  const FieldActions({
    this.onOption,
    this.onNumber,
    this.onText,
    this.onBool,
    this.onDatePick,
    this.onDateClear,
    this.onScan,
    this.onPhoto,
    this.onPhotoSource,
    this.onRemovePhoto,
    this.onDeleteShot,
    this.onCell,
    this.onCellText,
    this.onAddRow,
    this.onDeleteRow,
    this.scanCode,
    this.onRowSubjectSearch,
    this.onRef,
    this.onRefSearch,
    this.photoLoader,
    this.onPhotoBroken,
    this.readOnly = false,
  });
}

/// Редактор одного типа поля: как показать уже данный ответ в просмотре (#36778) и
/// каким контролом его вводить. Тип поля — [FillField.kind]; какой редактор какому
/// типу положен, записано в одном месте — `fieldEditors` (editors.dart). Новый тип
/// поля = новый файл с редактором и строка в той карте, плитка не меняется.
abstract class FillFieldEditor {
  const FillFieldEditor();

  /// Значение отвеченного поля — «— не отвечено» плитка показывает сама.
  Widget value(BuildContext context, FillField f, FieldActions actions);

  /// Контрол ввода.
  Widget input(BuildContext context, FillField f, FieldActions actions);
}

/// Число без хвоста «.0»: «6», но «6.5». Бесконечность, NaN и огромное — как есть:
/// toInt на них бросает или врёт, а вставить «1e999» в ячейку можно.
String trimNum(double v) => v.abs() < 1e15 && v == v.roundToDouble()
    ? v.toInt().toString()
    : v.toString();

/// Норма словами: «от 2 до 6», «от 0», «до 10»; без границ — пустая строка.
String normText(double? min, double? max) => [
      if (min != null) 'от ${trimNum(min)}',
      if (max != null) 'до ${trimNum(max)}',
    ].join(' ');

/// Запас докрутки к курсору у поля ввода бланка. Пока идёт набор, страница идёт
/// под кнопкой «Готово» над клавиатурой (FillScreen), и Scaffold отдаёт высоту
/// кнопки телу нижним отступом MediaQuery. Без него докрутка останавливает поле у
/// самой клавиатуры, за кнопкой. В остальное время отступ нулевой, запас обычный.
EdgeInsets fillScrollPadding(BuildContext context) => EdgeInsets.fromLTRB(
    20, 20, 20, 20 + MediaQuery.paddingOf(context).bottom);

/// Значение в просмотре — крупно; [warn] — замечание, красным.
Widget fieldValue(String text, {bool warn = false}) => Text(
      text,
      style: TextStyle(
        fontSize: 16,
        fontWeight: FontWeight.w600,
        color: warn ? Wms.warn : Wms.text,
      ),
    );

/// Пометка на плитке: «обязательное», «критичное», «в норме», «вне системы».
class FieldBadge extends StatelessWidget {
  final String text;
  final Color color;
  const FieldBadge(this.text, this.color, {super.key});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 1),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(999),
      ),
      child: Text(text, style: TextStyle(fontSize: 11, color: color)),
    );
  }
}
