import 'dart:ui' show BoxHeightStyle;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_widget_from_html_core/flutter_widget_from_html_core.dart';
import 'package:pulse_tasks/models/home.dart';
import 'package:pulse_tasks/ui/widgets/home/text.dart';

/// Текст главной: свёрнутый длинный — без ошибки переполнения и с «Читать
/// полностью», короткому разворачивать нечего; ссылка обрабатывается приложением, и
/// не-http(s) никуда не открывается; свёрнутый вид кончается целой строкой, и
/// длинный затухает.

Widget _news(String body) => MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(
          child: HomeNewsBlock(
              block: HomeBlock(code: 'n', type: 'news', title: 'Новости', news: [
            HomeNewsItem(date: '2026-07-20', title: 'Итоги июля', body: body),
          ])),
        ),
      ),
    );

/// Низ свёрнутого вида [block] не проходит через строку текста, и часть строк им
/// скрыта.
void _expectWholeLines(WidgetTester t, Finder block) {
  final clip = find.descendant(
      of: block, matching: find.byType(SingleChildScrollView));
  final bottom = t.getRect(clip).bottom;
  var hidden = 0;
  for (final p in t.renderObjectList<RenderParagraph>(
      find.descendant(of: clip, matching: find.byType(RichText)))) {
    final dy = p.localToGlobal(Offset.zero).dy;
    final all =
        TextSelection(baseOffset: 0, extentOffset: p.text.toPlainText().length);
    for (final b
        in p.getBoxesForSelection(all, boxHeightStyle: BoxHeightStyle.max)) {
      final top = dy + b.top;
      expect(top < bottom - 0.5 && dy + b.bottom > bottom + 0.5, isFalse,
          reason: 'строка «${p.text.toPlainText()}» разрезана низом свёрнутого вида');
      if (top >= bottom - 0.5) hidden++;
    }
  }
  expect(hidden, greaterThan(0), reason: 'свёрнутый вид что-то скрывает');
}

Widget _host(String body) => MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(
          child: HomeTextBlock(
              block: HomeBlock(code: 't', type: 'text', title: 'Т', body: body)),
        ),
      ),
    );

void main() {
  const long = '<p>Первый</p><p>Второй</p><p>Третий</p><p>Четвёртый</p>'
      '<p>Пятый</p><p>Шестой</p><p>Седьмой</p>'
      '<p><a href="https://example.org/doc">Регламент</a></p>';

  testWidgets('длинный текст свёрнут без ошибки и разворачивается; у короткого '
      '«Читать полностью» нет', (t) async {
    await t.pumpWidget(_host(long));
    await t.pump();
    expect(t.takeException(), isNull, reason: 'свёрнутый текст не «переполнен»');
    expect(find.text('Читать полностью'), findsOneWidget);
    _expectWholeLines(t, find.byType(HomeTextBlock));
    await t.tap(find.text('Читать полностью'));
    await t.pump();
    expect(find.text('Свернуть'), findsOneWidget);
    await t.tap(find.text('Свернуть'));
    await t.pump();

    await t.pumpWidget(_host('<p>Одна строка</p>'));
    await t.pump();
    expect(find.text('Читать полностью'), findsNothing);
    expect(find.text('Свернуть'), findsNothing);
  });

  testWidgets('ссылку обрабатывает приложение; не-http(s) не открывается',
      (t) async {
    await t.pumpWidget(_host(long));
    final onTap = t.widget<HtmlWidget>(find.byType(HtmlWidget)).onTapUrl;
    expect(onTap, isNotNull, reason: 'без обработчика ссылка молчала');
    // обработана (true) — и отвергнута: пакет не пробует открыть её сам
    expect(await onTap!('file:///sdcard/secret.txt'), isTrue);
    expect(await onTap('intent://scan#Intent;end'), isTrue);
  });

  testWidgets('свёрнутая длинная новость кончается целой строкой и затухает; '
      'короткая и развёрнутая — без затухания', (t) async {
    // тело «Итогов июля» из демо: абзац и список — срез приходился на пункт списка
    await t.pumpWidget(_news('<p>Средний балл проверок — <b>84%</b>.</p>'
        '<ul><li>Лучший результат: Брест — 92%</li>'
        '<li>Больше всего замечаний: ценники</li></ul>'));
    await t.pump();
    expect(t.takeException(), isNull);
    expect(find.byType(ShaderMask), findsOneWidget);
    _expectWholeLines(t, find.byType(HomeNewsBlock));

    await t.tap(find.text('Итоги июля'));
    await t.pump();
    expect(find.byType(ShaderMask), findsNothing,
        reason: 'развёрнутая показана целиком');

    await t.pumpWidget(_news('<p>84%</p>'));
    await t.pump();
    expect(find.byType(ShaderMask), findsNothing,
        reason: 'короткой обрезать нечего — последняя строка не бледнеет');
  });
}
