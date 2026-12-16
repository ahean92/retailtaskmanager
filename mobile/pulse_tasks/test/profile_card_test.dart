import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:pulse_tasks/app_controllers.dart';
import 'package:pulse_tasks/data/api_client.dart';
import 'package:pulse_tasks/data/session.dart';
import 'package:pulse_tasks/data/settings.dart';
import 'package:pulse_tasks/ui/brand.dart';
import 'package:pulse_tasks/ui/profile_screen.dart';
import 'package:pulse_tasks/ui/theme.dart';

/// Профиль говорит, кто вошёл, куда подключён телефон и что на нём стоит: роли на
/// объектах под логином, адрес сервера целиком, версия приложения со сборкой.
///
/// Контроллеры — настоящие, но без сети и базы, и одни на файл, как в
/// profile_exit_test: профиль читает из них только сессию, адрес и счётчики.
final _settings = Settings(baseUrl: 'http://test.local:9080');
final _session = Session(login: 'ivanov', name: 'Иванов И.И.', signedIn: true);
final _app = AppControllers(
  api: ApiClient(_settings, _session),
  settings: _settings,
  session: _session,
);

void main() {
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    PackageInfo.setMockInitialValues(
      appName: 'ESB Tasks',
      packageName: 'by.luxsoft.esb.tasks',
      version: '1.0.4',
      buildNumber: '6',
      buildSignature: '',
    );
    Wms.brand = Brand.pulse;
    await Wms.setMode(ThemeMode.light);
    _session.roles = '';
    _settings.baseUrl = 'http://test.local:9080';
  });

  Future<void> open(WidgetTester tester) async {
    // ширина телефона: адрес в строке «Подключение» делит её с состоянием связи
    tester.view.physicalSize = const Size(390, 1700);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MultiProvider(
      providers: _app.providers,
      child: const MaterialApp(home: ProfileScreen()),
    ));
    await tester.pumpAndSettle();
  }

  testWidgets('роли на объектах — под логином, строка на роль', (tester) async {
    _session.roles = 'Директор · Магазин 12\nИнженер · Склад 3';
    await open(tester);
    expect(find.text('ivanov'), findsOneWidget);
    expect(find.text('Директор · Магазин 12\nИнженер · Склад 3'), findsOneWidget);
  });

  testWidgets('без ролей на объектах строк о ролях нет', (tester) async {
    await open(tester);
    expect(find.textContaining(' · '), findsNothing);
  });

  testWidgets('адрес сервера — целиком, без многоточия', (tester) async {
    const url = 'http://192.168.42.133:8080/esb-tasks/stand';
    _settings.baseUrl = url;
    await open(tester);
    expect(find.text(url), findsOneWidget);
    expect(tester.renderObject<RenderParagraph>(find.text(url)).didExceedMaxLines,
        isFalse,
        reason: 'длинный адрес переносится, а не обрезается');
  });

  testWidgets('версия приложения — с номером сборки', (tester) async {
    await open(tester);
    expect(find.text('Версия приложения'), findsOneWidget);
    expect(find.text('1.0.4 (6)'), findsOneWidget);
  });
}
