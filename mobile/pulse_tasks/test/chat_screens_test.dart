import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:provider/provider.dart';
import 'package:pulse_tasks/app_controllers.dart';
import 'package:pulse_tasks/data/api_client.dart';
import 'package:pulse_tasks/data/chat_controller.dart';
import 'package:pulse_tasks/data/session.dart';
import 'package:pulse_tasks/data/settings.dart';
import 'package:pulse_tasks/ui/chat_list_screen.dart';
import 'package:pulse_tasks/ui/chat_screen.dart';
import 'package:pulse_tasks/models/home.dart';
import 'package:pulse_tasks/models/quick_create.dart';
import 'support/fake_server.dart';
import 'support/test_env.dart';

/// Экраны чатов (#37369): правила видимости решает сервер — «только чтение»
/// вместо поля ввода, обычный диалог с полем, список с превью «Вы: …» и серым
/// непрочитанным у «без звука». Контроллеры проверены в chat_test.dart — здесь
/// только то, что рисуют экраны.

int _seq = 0;

class _Server {
  List<Map<String, Object?>> chats = [];
  final messages = <int, List<Map<String, Object?>>>{};

  /// Пока не null — apiChatMessages не отвечает (страница истории «в пути»).
  Completer<void>? hold;

  /// Параметры принятых запросов apiChatMessages — по порядку.
  final pageQueries = <Map<String, String>>[];

  /// Что сервер делает с принятым POST (действие, тело) — например, заводит диалог.
  void Function(String action, Map<String, dynamic> body)? onPost;

  /// Коллеги apiChatContacts и состав чатов apiChatMembers (#38158).
  List<Map<String, Object?>> contacts = [];
  final members = <int, List<Map<String, Object?>>>{};

  /// Запись не доходит до сервера: связи нет.
  bool postDown = false;

  /// Тела принятых POST — по порядку.
  final posts = <(String, Map<String, dynamic>)>[];

  late final Session session;
  late final ApiClient api;

  _Server(Settings settings) {
    session = Session(
      login: 'kuznetsov${_seq++}',
      name: 'Кузнецов К.К.',
      token: 'token',
      signedIn: true,
      performerId: 'p1',
    );
    api = ApiClient(settings, session, client: MockClient((request) async {
      final action = actionOf(request);
      if (request.method == 'POST') {
        if (postDown) throw const SocketException('нет сети');
        final body = (jsonDecode(request.body) as Map).cast<String, dynamic>();
        posts.add((action, body));
        onPost?.call(action, body);
        return http.Response('', 200);
      }
      switch (action) {
        case 'apiChats':
          return okJson(jsonEncode(chats));
        case 'apiChatMessages':
          final q = request.url.queryParameters;
          pageQueries.add(q);
          if (hold != null) await hold!.future;
          // как ChatApi.lsf: последние limit, с before — limit следующих старее
          final all = messages[int.parse(q['id']!)] ?? const [];
          final limit = (int.tryParse(q['limit'] ?? '') ?? 50).clamp(1, 200);
          final before = int.tryParse(q['before'] ?? '');
          final at =
              before == null ? -1 : all.indexWhere((m) => m['id'] == before);
          return okJson(jsonEncode(all.skip(at + 1).take(limit).toList()));
        case 'apiChatContacts':
          return okJson(jsonEncode(contacts));
        case 'apiChatMembers':
          final id = int.parse(request.url.queryParameters['id']!);
          return okJson(jsonEncode(members[id] ?? const []));
        default:
          return okJson('[]');
      }
    }));
  }
}

Future<AppControllers> _app(Settings settings, _Server server) async {
  final app = AppControllers(
      api: server.api, settings: settings, session: server.session);
  await app.account.updateSettings(settings); // открывает базу этого логина
  return app;
}

/// Дождаться [finder] на экране: переписка и список приезжают из sqlite и сети в
/// настоящем времени, и под нагрузкой полного прогона фиксированной паузы мало.
Future<void> _waitFor(WidgetTester tester, Finder finder) async {
  for (var i = 0; i < 100 && finder.evaluate().isEmpty; i++) {
    await Future<void>.delayed(const Duration(milliseconds: 20));
    await tester.pump();
  }
}

/// Дать доехать настоящему времени: ответу, записи в sqlite, прыжку после кадра.
Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 15; i++) {
    await Future<void>.delayed(const Duration(milliseconds: 20));
    await tester.pump();
  }
}

/// Долгое нажатие внутри runAsync (#37441): таймер распознавателя — настоящий,
/// и фейковые часы pump'а его не тикают — палец держим реальное время, лист
/// докручиваем уже часами теста. Сначала — дождаться самого сообщения.
Future<void> _longPressReal(WidgetTester tester, Finder finder) async {
  await _waitFor(tester, finder);
  final gesture = await tester.startGesture(tester.getCenter(finder));
  await Future<void>.delayed(const Duration(milliseconds: 600));
  await tester.pump();
  await gesture.up();
  await tester.pump(const Duration(milliseconds: 400));
}

void main() {
  initTestEnv();

  late Settings settings;
  late _Server server;
  late Directory docs;

  setUp(() {
    resetMockStores();
    docs = Directory.systemTemp.createTempSync('pulse_chat_ui');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
            const MethodChannel('plugins.flutter.io/path_provider'),
            (call) async => docs.path);
    settings = Settings(baseUrl: 'http://test.local:9080');
    server = _Server(settings);
  });

  tearDown(() async {
    if (docs.existsSync()) docs.deleteSync(recursive: true);
  });

  testWidgets('чата «только чтение»: строки «Только чтение», поля ввода нет',
      (tester) async {
    // runAsync — как у карточки задачи: ffi-sqlite под капотом контроллеров
    // живёт настоящим временем, и без него загрузка переписки не доезжает
    await tester.runAsync(() async {
      server.chats = [
        {
          'id': 7,
          'kind': 'role',
          'name': 'Роль: Продавец',
          'members': 200,
          'readonly': true,
          'today': '2026-11-02',
          'last': [ {'id': 5, 'author': 'Иванов И.И.', 'text': 'смена закрыта'}],
        },
      ];
      server.messages[7] = [
        {
          'id': 5,
          'authorId': 42,
          'author': 'Иванов И.И.',
          'dateTime': '2026-11-02 09:00:00',
          'text': 'смена закрыта',
        },
      ];
      final app = await _app(settings, server);
      await app.chat.refresh(); // список уже на телефоне — метаданные чата в кэше
      await tester.pumpWidget(MultiProvider(
        providers: app.providers,
        child: const MaterialApp(home: ChatScreen(chatId: 7)),
      ));
      // pumpAndSettle внутри runAsync не селится (см. task_elsewhere_test), а
      // данные идут настоящим временем — ждём, пока переписка доедет
      await tester.pump();
      await _waitFor(tester, find.text('смена закрыта'));

      expect(find.text('Роль: Продавец'), findsOneWidget);
      expect(find.text('смена закрыта'), findsOneWidget);
      expect(find.text('Только чтение'), findsOneWidget);
      expect(find.byType(TextField), findsNothing,
          reason: 'в ролевой чат писать нельзя (#37369)');
      app.dispose();
    });
  });

  testWidgets('диалог: пузыри с именем автора в группе и без него в диалоге, '
      'поле ввода на месте', (tester) async {
    await tester.runAsync(() async {
      server.chats = [
        {
          'id': 9,
          'kind': 'group',
          'name': 'Магазин 12',
          'members': 6,
          'today': '2026-11-02',
          'last': [ {'id': 20, 'mine': true, 'text': 'принято'}],
        },
      ];
      server.messages[9] = [
        {
          'id': 20,
          'authorId': 7,
          'author': 'Кузнецов К.К.',
          'mine': true,
          'dateTime': '2026-11-02 10:00:00',
          'text': 'принято',
          'status': 'seen',
        },
        {
          'id': 19,
          'authorId': 42,
          'author': 'Иванов И.И.',
          'dateTime': '2026-11-02 09:58:00',
          'text': 'примите накладную',
        },
      ];
      final app = await _app(settings, server);
      await app.chat.refresh(); // вид и имя чата переписка берёт из кэша списка
      await tester.pumpWidget(MultiProvider(
        providers: app.providers,
        child: const MaterialApp(home: ChatScreen(chatId: 9)),
      ));
      await tester.pump();
      await _waitFor(tester, find.text('примите накладную'));

      expect(find.text('примите накладную'), findsOneWidget);
      expect(find.text('Иванов И.И.'), findsOneWidget,
          reason: 'в группе чужое — с именем автора');
      expect(find.text('Кузнецов К.К.'), findsNothing,
          reason: 'своё в группе — без имени');
      expect(find.byType(TextField), findsOneWidget);
      expect(find.byIcon(Icons.done_all), findsOneWidget,
          reason: 'прочитанное — ✓✓ цветом');
      app.dispose();
    });
  });

  testWidgets('новый диалог: первое сообщение после отправки остаётся на экране, '
      'диалог — в списке, без синхронизации', (tester) async {
    await tester.runAsync(() async {
      // диалога нет: сервер заводит его первым сообщением, адресованным userId
      server.onPost = (action, body) {
        if (action != 'apiAddChatMessage' || body['userId'] != 42) return;
        final mine = {
          'id': 30,
          'clientId': body['clientId'],
          'authorId': 7,
          'author': 'Кузнецов К.К.',
          'mine': true,
          'dateTime': '2026-11-02 10:00:00',
          'text': body['text'],
          'status': 'sent',
        };
        server.chats = [
          {
            'id': 9,
            'kind': 'dialog',
            'name': 'Иванов И.И.',
            'peerId': 42,
            'members': 2,
            'today': '2026-11-02',
            'last': [mine],
          },
        ];
        server.messages[9] = [mine];
      };
      final app = await _app(settings, server);
      await app.chat.refresh();
      await tester.pumpWidget(MultiProvider(
        providers: app.providers,
        child: const MaterialApp(home: ChatScreen(userId: 42)),
      ));
      await tester.pump();
      const empty = 'Сообщений пока нет — напишите первым';
      await _waitFor(tester, find.text(empty));
      expect(find.text(empty), findsOneWidget);

      // страница с серверной копией придержана: сообщение уже снято из очереди, а
      // лента не должна мигнуть пустой, пока копия в пути
      server.hold = Completer<void>();
      await tester.enterText(find.byType(TextField), 'привет');
      await tester.pump();
      await tester.tap(find.byTooltip('Отправить'));
      await tester.pump();
      for (var i = 0; i < 100 && server.pageQueries.isEmpty; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
        await tester.pump();
      }
      await _settle(tester);
      expect(server.pageQueries, isNotEmpty, reason: 'страница запрошена');
      expect(find.text('привет'), findsOneWidget,
          reason: 'пока копия в пути — на экране свой пузырь');
      expect(find.text(empty), findsNothing);
      expect(find.byIcon(Icons.schedule), findsOneWidget,
          reason: 'не на сервере — часики');
      expect(find.textContaining('не отправлено'), findsNothing,
          reason: 'без подписи словами');

      server.hold!.complete();
      server.hold = null;
      await _waitFor(tester, find.byIcon(Icons.done));
      await _settle(tester);

      expect(find.text('привет'), findsOneWidget,
          reason: 'ушедшее сообщение не пропадает с экрана');
      expect(find.text(empty), findsNothing);
      expect(find.byIcon(Icons.done), findsOneWidget,
          reason: 'серверное сообщение — с галкой «отправлено»');
      expect(find.byIcon(Icons.schedule), findsNothing,
          reason: 'часики сменились галкой');
      expect(app.chat.chats.map((c) => c.id), [9],
          reason: 'диалог сразу в списке чатов');
      app.dispose();
    });
  });

  testWidgets('лента: внизу новое видно сразу, читающего историю оно не сдвигает, '
      'подгрузка старого встаёт сверху на месте, история — до первого', (tester) async {
    await tester.runAsync(() async {
      Map<String, Object?> row(int id) => {
            'id': id,
            'authorId': 42,
            'author': 'Иванов И.И.',
            'dateTime': '2026-11-02 10:00:00',
            'text': 'сообщение $id',
          };
      server.chats = [
        {
          'id': 9,
          'kind': 'dialog',
          'name': 'Иванов И.И.',
          'peerId': 42,
          'members': 2,
          'today': '2026-11-02',
          'last': [ {'id': 300, 'text': 'сообщение 300'}],
        },
      ];
      server.messages[9] = [for (var id = 300; id >= 1; id--) row(id)];
      final app = await _app(settings, server);
      await app.chat.refresh();
      await tester.pumpWidget(MultiProvider(
        providers: app.providers,
        child: const MaterialApp(home: ChatScreen(chatId: 9)),
      ));
      await tester.pump();
      await _waitFor(tester, find.text('сообщение 300'));
      await _settle(tester);

      final feed = find.byType(CustomScrollView);
      final view = tester.getRect(feed);
      bool onScreen(String text) {
        final f = find.text(text);
        if (f.evaluate().isEmpty) return false;
        final r = tester.getRect(f);
        return r.bottom > view.top && r.top < view.bottom;
      }

      final pos = tester
          .state<ScrollableState>(
              find.descendant(of: feed, matching: find.byType(Scrollable)).first)
          .position;
      expect(onScreen('сообщение 300'), isTrue,
          reason: 'переписка открывается на последнем');

      // человек внизу: пришедшее видно сразу
      server.messages[9]!.insert(0, row(301));
      OpenChatEntry.nudge(9);
      await _waitFor(tester, find.text('сообщение 301'));
      await _settle(tester);
      expect(onScreen('сообщение 301'), isTrue);

      // человек читает историю: пришедшее его не сдвигает
      pos.jumpTo(pos.pixels - 2000);
      await tester.pump();
      final reading = [for (var id = 101; id <= 301; id++) 'сообщение $id']
          .firstWhere(onScreen);
      final readingAt = tester.getTopLeft(find.text(reading)).dy;
      final pixels = pos.pixels;
      server.messages[9]!.insert(0, row(302));
      OpenChatEntry.nudge(9);
      await _settle(tester);
      expect(pos.pixels, pixels);
      expect(tester.getTopLeft(find.text(reading)).dy, readingAt);
      expect(onScreen('сообщение 302'), isFalse);

      // доскроллил до верха: страница истории встаёт над прочитанным, не сдвигая
      // его — ответ придерживаем, пока не замерили, где верхнее сообщение
      server.hold = Completer<void>();
      pos.jumpTo(pos.minScrollExtent);
      await tester.pump();
      pos.jumpTo(pos.minScrollExtent);
      await tester.pump();
      expect(onScreen('сообщение 101'), isTrue);
      final topAt = tester.getTopLeft(find.text('сообщение 101')).dy;
      server.hold!.complete();
      server.hold = null;
      await _waitFor(tester, find.text('сообщение 100'));
      await _settle(tester);
      expect(tester.getTopLeft(find.text('сообщение 101')).dy, topAt);
      expect(onScreen('сообщение 101'), isTrue);

      // и так до первого сообщения; каждая страница — один запрос
      for (var i = 0; i < 6 && !onScreen('сообщение 1'); i++) {
        pos.jumpTo(pos.minScrollExtent);
        await _settle(tester);
      }
      expect(onScreen('сообщение 1'), isTrue);
      final befores = [
        for (final q in server.pageQueries)
          if (q['before'] != null) q['before'],
      ];
      expect(befores.take(2), ['101', '51']);
      expect(befores.toSet(), hasLength(befores.length),
          reason: 'страница не запрашивается повторно');
      app.dispose();
    });
  });

  testWidgets('список: превью «Вы: …», серое непрочитанное у «без звука»',
      (tester) async {
    await tester.runAsync(() async {
      server.chats = [
        {
          'id': 7,
          'kind': 'dialog',
          'name': 'Иванов И.И.',
          'peerId': 42,
          'members': 2,
          'unread': 2,
          'today': '2026-11-02',
          'last': [ {'id': 50, 'author': 'Иванов И.И.', 'text': 'примите накладную'}],
        },
        {
          'id': 8,
          'kind': 'group',
          'name': 'Смена закрыта',
          'members': 5,
          'muted': true,
          'unread': 5,
          'today': '2026-11-02',
          'last': [ {'id': 51, 'mine': true, 'text': 'вышло'}],
        },
      ];
      final app = await _app(settings, server);
      await app.chat.refresh();
      await tester.pumpWidget(MultiProvider(
        providers: app.providers,
        child: const MaterialApp(home: ChatListScreen()),
      ));
      await tester.pump();
      await _waitFor(tester, find.text('Вы: вышло'));

      expect(find.text('Иванов И.И.'), findsOneWidget);
      expect(find.text('Иванов И.И.: примите накладную'), findsOneWidget);
      expect(find.text('Вы: вышло'), findsOneWidget);
      expect(find.text('2'), findsOneWidget,
          reason: 'непрочитанное обычного чата');
      expect(find.text('5'), findsOneWidget,
          reason: 'у «без звука» счётчик серым');
      expect(find.byIcon(Icons.notifications_off_outlined), findsOneWidget);
      expect(app.chat.unreadBadge, 2,
          reason: 'число на иконке «без звука» не считает');
      app.dispose();
    });
  });

  // Мост «сообщение → задача» (#37441, дизайн-док этап 2): долгое нажатие теперь
  // открывает меню — действий у сообщения стало два.

  testWidgets('меню сообщения: «Ответить» и «Создать задачу»', (tester) async {
    await tester.runAsync(() async {
      server.chats = [
        {
          'id': 9,
          'kind': 'group',
          'name': 'Магазин 12',
          'members': 6,
          'today': '2026-11-02',
          'last': [ {'id': 19, 'author': 'Иванов И.И.', 'text': 'примите накладную'}],
        },
      ];
      server.messages[9] = [
        {
          'id': 19,
          'authorId': 42,
          'author': 'Иванов И.И.',
          'dateTime': '2026-11-02 09:58:00',
          'text': 'примите накладную',
        },
      ];
      final app = await _app(settings, server);
      await app.chat.refresh();
      await tester.pumpWidget(MultiProvider(
        providers: app.providers,
        child: const MaterialApp(home: ChatScreen(chatId: 9)),
      ));
      await tester.pump();

      // _longPressReal ждёт сообщение на экране сам
      await _longPressReal(tester, find.text('примите накладную'));

      expect(find.text('Ответить'), findsOneWidget);
      expect(find.text('Создать задачу'), findsOneWidget);

      // прежний сценарий не сломан: ответ из меню ставит цитату над полем ввода
      await tester.tap(find.text('Ответить'));
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text('Иванов И.И.: примите накладную'), findsOneWidget,
          reason: '«Ответить» из меню — тот же путь, что long-press в #37369');
      app.dispose();
    });
  });

  testWidgets('ролевой чат «только чтение»: в меню только «Создать задачу»',
      (tester) async {
    await tester.runAsync(() async {
      server.chats = [
        {
          'id': 7,
          'kind': 'role',
          'name': 'Роль: Продавец',
          'members': 200,
          'readonly': true,
          'today': '2026-11-02',
          'last': [ {'id': 5, 'author': 'Иванов И.И.', 'text': 'смена закрыта'}],
        },
      ];
      server.messages[7] = [
        {
          'id': 5,
          'authorId': 42,
          'author': 'Иванов И.И.',
          'dateTime': '2026-11-02 09:00:00',
          'text': 'смена закрыта',
        },
      ];
      final app = await _app(settings, server);
      await app.chat.refresh();
      await tester.pumpWidget(MultiProvider(
        providers: app.providers,
        child: const MaterialApp(home: ChatScreen(chatId: 7)),
      ));
      await tester.pump();

      // _longPressReal ждёт сообщение на экране сам
      await _longPressReal(tester, find.text('смена закрыта'));
      // писать в ролевой нельзя (#37369), но превратить сообщение в задачу —
      // можно: создание — не письмо в чат, ответ туда сервер не поставит
      expect(find.text('Создать задачу'), findsOneWidget);
      expect(find.text('Ответить'), findsNothing);
      app.dispose();
    });
  });

  testWidgets('мост: «Создать задачу» открывает экран создания с текстом сообщения',
      (tester) async {
    await tester.runAsync(() async {
      server.chats = [
        {
          'id': 9,
          'kind': 'dialog',
          'name': 'Иванов И.И.',
          'peerId': 42,
          'members': 2,
          'today': '2026-11-02',
          'last': [ {'id': 19, 'author': 'Иванов И.И.', 'text': 'примите накладную'}],
        },
      ];
      server.messages[9] = [
        {
          'id': 19,
          'authorId': 42,
          'author': 'Иванов И.И.',
          'dateTime': '2026-11-02 09:58:00',
          'text': 'примите накладную',
        },
      ];
      final app = await _app(settings, server);
      await app.chat.refresh();
      // один пресет — выбор без листа, прямо экран создания (как у «+» на главной)
      app.home.layout = HomeLayout.fromJson({
        'objects': [
          {'id': 'A', 'name': 'Объект A'},
        ],
      });
      app.home.quickCreate = const QuickCreateData(actions: [
        QuickPreset(code: 'errand', title: 'Поручение', typeId: 'issue'),
      ]);
      await tester.pumpWidget(MultiProvider(
        providers: app.providers,
        child: const MaterialApp(home: ChatScreen(chatId: 9)),
      ));
      await tester.pump();

      // _longPressReal ждёт сообщение на экране сам
      await _longPressReal(tester, find.text('примите накладную'));
      await tester.tap(find.text('Создать задачу'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      // карточка-цитата источника и предзаполненное описание — человек видит,
      // что уедет в задачу, и правит на месте
      expect(find.text('Текст сообщения переносится в описание задачи'),
          findsOneWidget);
      expect(find.widgetWithText(TextField, 'примите накладную'), findsOneWidget,
          reason: 'описание предзаполнено текстом сообщения (#37441)');
      app.dispose();
    });
  });

  testWidgets('мост: вложение не-фото названо в карточке источника', (tester) async {
    await tester.runAsync(() async {
      server.chats = [
        {
          'id': 9,
          'kind': 'dialog',
          'name': 'Иванов И.И.',
          'peerId': 42,
          'members': 2,
          'today': '2026-11-02',
          'last': [ {'id': 19, 'author': 'Иванов И.И.', 'text': 'накладная'}],
        },
      ];
      server.messages[9] = [
        {
          'id': 19,
          'authorId': 42,
          'author': 'Иванов И.И.',
          'dateTime': '2026-11-02 09:58:00',
          'text': 'накладная',
          'file': {'name': 'накладная.pdf', 'image': false},
        },
      ];
      final app = await _app(settings, server);
      await app.chat.refresh();
      app.home.layout = HomeLayout.fromJson({
        'objects': [
          {'id': 'A', 'name': 'Объект A'},
        ],
      });
      app.home.quickCreate = const QuickCreateData(actions: [
        QuickPreset(code: 'errand', title: 'Поручение', typeId: 'issue'),
      ]);
      await tester.pumpWidget(MultiProvider(
        providers: app.providers,
        child: const MaterialApp(home: ChatScreen(chatId: 9)),
      ));
      await tester.pump();

      // _longPressReal ждёт сообщение на экране сам
      await _longPressReal(tester, find.text('накладная'));
      await tester.tap(find.text('Создать задачу'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      expect(find.text('Текст и вложение сообщения переносятся в задачу'),
          findsOneWidget);
      app.dispose();
    });
  });

  // --- групповые чаты с телефона (#38158) ---

  /// Сервер заводит группу, как ChatApi.apiCreateGroupChat: повтор ключа — без
  /// второй группы; в составе создатель и выбранные.
  void serveGroups() {
    server.contacts = [
      {'id': 42, 'name': 'Иванов И.И.', 'hint': 'Директор · Магазин 12'},
      {'id': 43, 'name': 'Петрова А.А.'},
      {'id': 44, 'name': 'Сидоров С.С.'},
    ];
    server.onPost = (action, body) {
      if (action != 'apiCreateGroupChat') return;
      if (server.chats.any((c) => c['clientId'] == body['clientId'])) return;
      final ids = (body['userIds'] as List).cast<int>();
      server.chats.add({
        'id': 70,
        'kind': 'group',
        'name': body['name'],
        'members': ids.length + 1,
        'clientId': body['clientId'],
        'today': '2026-11-02',
        'last': [
          {'id': 300, 'mine': true, 'text': body['text']}
        ],
      });
      server.messages[70] = [
        {
          'id': 300,
          'authorId': 7,
          'author': 'Кузнецов К.К.',
          'mine': true,
          'dateTime': '2026-11-02 10:00:00',
          'text': body['text'],
          'status': 'sent',
        },
      ];
      server.members[70] = [
        {'id': 7, 'name': 'Кузнецов К.К.'},
        for (final c in server.contacts)
          if (ids.contains(c['id'])) c,
      ];
    };
  }

  /// Докрутить переходы экранов: pump без времени анимацию не двигает, и
  /// закрытый экран оставался бы в дереве до конца перехода.
  Future<void> settleRoutes(WidgetTester tester) async {
    for (var i = 0; i < 10; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  /// Открыть пункт меню: тап, анимация меню, тап по пункту, переход экрана.
  Future<void> pickMenu(WidgetTester tester, Finder button, String item) async {
    await tester.tap(button);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    // пункт меню — поверх экрана, последним в дереве (у пустого списка та же
    // подпись есть и у кнопки под заголовком)
    await tester.tap(find.text(item).last);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
  }

  /// Список → «Новая группа» → Иванов и Петрова → «Далее» → имя и текст.
  Future<void> fillNewGroup(WidgetTester tester) async {
    await pickMenu(tester, find.byTooltip('Новый чат'), 'Новая группа');
    await _waitFor(tester, find.text('Петрова А.А.'));
    expect(find.text('Далее'), findsOneWidget);
    await tester.tap(find.text('Иванов И.И.'));
    await tester.pump();
    await tester.tap(find.text('Петрова А.А.'));
    await tester.pump();
    await tester.tap(find.text('Далее · 2'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    await tester.enterText(
        find.widgetWithText(TextField, 'Название группы'), 'Ночная смена');
    await tester.enterText(
        find.widgetWithText(TextField, 'Первое сообщение'), 'смена принята');
    await tester.pump();
  }

  testWidgets('список: «Новая группа» — только когда сервер умеет группы',
      (tester) async {
    await tester.runAsync(() async {
      final app = await _app(settings, server);
      await tester.pumpWidget(MultiProvider(
        providers: app.providers,
        child: const MaterialApp(home: ChatListScreen()),
      ));
      await tester.pump();
      expect(find.byTooltip('Новый диалог'), findsOneWidget);
      expect(find.byTooltip('Новый чат'), findsNothing);
      expect(find.text('Новая группа'), findsNothing,
          reason: 'сервер без groupCreate — пункта нет');

      server.session.chatGroupCreate = true;
      app.chat.loadLocal(); // список перерисовывается
      await _settle(tester);
      expect(find.text('Новая группа'), findsOneWidget,
          reason: 'в пустом списке — вторая кнопка');
      await tester.tap(find.byTooltip('Новый чат'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text('Новый диалог'), findsWidgets);
      expect(find.text('Новая группа'), findsWidgets);
      app.dispose();
    });
  });

  testWidgets('новая группа: два коллеги, имя и текст — группа открыта, в списке '
      'одна, «О группе» показывает троих и действия своей группы', (tester) async {
    await tester.runAsync(() async {
      serveGroups();
      final app = await _app(settings, server);
      server.session.chatGroupCreate = true;
      await tester.pumpWidget(MultiProvider(
        providers: app.providers,
        child: const MaterialApp(home: ChatListScreen()),
      ));
      await tester.pump();
      await fillNewGroup(tester);
      await tester.tap(find.text('Создать'));
      await tester.pump();
      await _waitFor(tester, find.byType(ChatScreen));
      await settleRoutes(tester);
      await _waitFor(tester, find.text('смена принята'));

      expect(find.text('Ночная смена'), findsOneWidget,
          reason: 'открыта переписка новой группы');
      expect(find.text('смена принята'), findsOneWidget);
      final created = [
        for (final p in server.posts)
          if (p.$1 == 'apiCreateGroupChat') p.$2
      ];
      expect(created, hasLength(1));
      expect(created.single['userIds'], [42, 43]);
      expect(created.single['name'], 'Ночная смена');
      expect(app.chat.chats.where((c) => c.clientId != null), hasLength(1),
          reason: 'в списке группа одна');

      await pickMenu(
          tester, find.byType(PopupMenuButton<String>), 'О группе');
      await _waitFor(tester, find.text('3 участника'));
      expect(find.text('3 участника'), findsOneWidget);
      expect(find.text('Петрова А.А.'), findsOneWidget);
      expect(find.text('Директор · Магазин 12'), findsOneWidget,
          reason: 'подсказка «кто это»');
      expect(find.text('Добавить участника'), findsOneWidget);
      expect(find.text('Выйти из группы'), findsOneWidget);
      app.dispose();
    });
  });

  testWidgets('новая группа без связи: «Создать» объясняет причину, введённое на '
      'экране; со связью — тем же ключом', (tester) async {
    await tester.runAsync(() async {
      serveGroups();
      final app = await _app(settings, server);
      server.session.chatGroupCreate = true;
      await tester.pumpWidget(MultiProvider(
        providers: app.providers,
        child: const MaterialApp(home: ChatListScreen()),
      ));
      await tester.pump();
      await fillNewGroup(tester);
      server.postDown = true;
      await tester.tap(find.text('Создать'));
      await tester.pump();
      await _waitFor(tester, find.textContaining('Нет связи'));

      expect(find.textContaining('Нет связи'), findsOneWidget);
      expect(find.text('Ночная смена'), findsOneWidget,
          reason: 'имя осталось в поле');
      expect(find.text('смена принята'), findsOneWidget,
          reason: 'текст остался в поле');
      expect(find.text('Создать'), findsOneWidget, reason: 'экран на месте');
      expect(server.chats, isEmpty);

      server.postDown = false;
      await tester.tap(find.text('Создать'));
      await tester.pump();
      await _waitFor(tester, find.byType(ChatScreen));
      await settleRoutes(tester);
      expect(server.chats, hasLength(1));
      expect(find.text('Создать'), findsNothing,
          reason: 'со связью создано — открыта переписка');
      app.dispose();
    });
  });

  testWidgets('«О группе»: в группе из веба — только состав; у диалога и у '
      'ролевого чата пункта нет', (tester) async {
    await tester.runAsync(() async {
      server.chats = [
        {'id': 8, 'kind': 'group', 'name': 'Смена закрыта', 'members': 2,
          'today': '2026-11-02'},
        {'id': 7, 'kind': 'dialog', 'name': 'Иванов И.И.', 'peerId': 42,
          'members': 2, 'today': '2026-11-02'},
        {'id': 6, 'kind': 'role', 'name': 'Роль: Продавец', 'members': 200,
          'readonly': true, 'today': '2026-11-02'},
      ];
      server.members[8] = [
        {'id': 7, 'name': 'Кузнецов К.К.'},
        {'id': 42, 'name': 'Иванов И.И.'},
      ];
      final app = await _app(settings, server);
      await app.chat.refresh();

      await tester.pumpWidget(MultiProvider(
        providers: app.providers,
        child: const MaterialApp(home: ChatScreen(chatId: 8)),
      ));
      await tester.pump();
      await _waitFor(tester, find.text('Смена закрыта'));
      await pickMenu(
          tester, find.byType(PopupMenuButton<String>), 'О группе');
      await _waitFor(tester, find.text('2 участника'));
      expect(find.text('Иванов И.И.'), findsOneWidget);
      expect(find.text('Добавить участника'), findsNothing,
          reason: 'группа из веба: составом управляет офис');
      expect(find.text('Выйти из группы'), findsNothing);

      for (final id in [7, 6]) {
        // чистое дерево: меню и переход прошлого чата не должны заслонять этот
        await tester.pumpWidget(const SizedBox());
        await tester.pumpWidget(MultiProvider(
          providers: app.providers,
          child: MaterialApp(home: ChatScreen(chatId: id)),
        ));
        await tester.pump();
        await _settle(tester);
        await tester.tap(find.byType(PopupMenuButton<String>));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        expect(find.text('Выключить звук'), findsOneWidget,
            reason: 'меню чата $id открыто');
        expect(find.text('О группе'), findsNothing, reason: 'чат $id');
      }
      app.dispose();
    });
  });

  testWidgets('выйти из своей группы: подтверждение, переписка закрыта, на '
      'телефоне от группы ничего не осталось', (tester) async {
    await tester.runAsync(() async {
      server.chats = [
        {'id': 9, 'kind': 'group', 'name': 'Ночная смена', 'members': 3,
          'clientId': 'k-9', 'today': '2026-11-02',
          'last': [ {'id': 40, 'author': 'Иванов И.И.', 'text': 'кто на смене?'}]},
      ];
      server.messages[9] = [
        {'id': 40, 'authorId': 42, 'author': 'Иванов И.И.',
          'dateTime': '2026-11-02 09:00:00', 'text': 'кто на смене?'},
      ];
      server.members[9] = [
        {'id': 7, 'name': 'Кузнецов К.К.'},
        {'id': 42, 'name': 'Иванов И.И.'},
        {'id': 43, 'name': 'Петрова А.А.'},
      ];
      server.onPost = (action, body) {
        if (action == 'apiLeaveChat') server.chats.clear();
      };
      final app = await _app(settings, server);
      await app.chat.refresh();
      await tester.pumpWidget(MultiProvider(
        providers: app.providers,
        child: const MaterialApp(home: ChatListScreen()),
      ));
      await tester.pump();
      await tester.tap(find.text('Ночная смена'));
      await tester.pump();
      await _waitFor(tester, find.text('кто на смене?'));
      await tester.pump(const Duration(milliseconds: 400));
      await pickMenu(
          tester, find.byType(PopupMenuButton<String>), 'О группе');
      await _waitFor(tester, find.text('Выйти из группы'));
      await tester.tap(find.text('Выйти из группы'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.textContaining('История останется у остальных'),
          findsOneWidget);
      await tester.tap(find.text('Выйти'));
      await tester.pump();
      await _waitFor(tester, find.textContaining('Вы вышли из группы'));
      await settleRoutes(tester);

      expect(find.text('Чаты'), findsOneWidget, reason: 'вернулись в список');
      expect(find.text('Ночная смена'), findsNothing,
          reason: 'группы в списке нет');
      expect(server.posts.where((p) => p.$1 == 'apiLeaveChat'), hasLength(1));
      final db = app.chat.base.db!;
      expect(await db.chats.getChat(9), isNull);
      expect(await db.chats.getMessages(9), isEmpty,
          reason: 'кэш переписки забыт');
      app.dispose();
    });
  });

  testWidgets('прочитал и ответил — по «Назад» чат в списке прочитан и с моим '
      'ответом, без синхронизации', (tester) async {
    await tester.runAsync(() async {
      final theirs = {'id': 40, 'authorId': 42, 'author': 'Иванов И.И.',
          'dateTime': '2026-11-02 09:00:00', 'text': 'примите накладную'};
      server.chats = [
        {'id': 7, 'kind': 'dialog', 'name': 'Иванов И.И.', 'peerId': 42,
          'members': 2, 'unread': 1, 'today': '2026-11-02', 'last': [theirs]},
      ];
      server.messages[7] = [theirs];
      // сервер как настоящий: отметка гасит непрочитанное, ответ становится
      // последним сообщением чата
      server.onPost = (action, body) {
        final chat = server.chats.single;
        if (action == 'apiMarkChatRead' && (body['upTo'] as int) >= 40) {
          chat.remove('unread');
        }
        if (action == 'apiAddChatMessage') {
          final mine = {'id': 41, 'clientId': body['clientId'], 'authorId': 7,
            'author': 'Кузнецов К.К.', 'mine': true,
            'dateTime': '2026-11-02 09:05:00', 'text': body['text'],
            'status': 'sent'};
          server.messages[7] = [mine, ...server.messages[7]!];
          chat['last'] = [mine];
        }
      };
      final app = await _app(settings, server);
      await app.chat.refresh();
      await tester.pumpWidget(MultiProvider(
        providers: app.providers,
        child: const MaterialApp(home: ChatListScreen()),
      ));
      await tester.pump();
      await _waitFor(tester, find.text('Иванов И.И.: примите накладную'));
      expect(find.text('1'), findsOneWidget, reason: 'пришло сообщение');

      await tester.tap(find.text('Иванов И.И.'));
      await tester.pump();
      await settleRoutes(tester);
      await _waitFor(tester, find.byType(TextField));
      await tester.enterText(find.byType(TextField), 'принял');
      await tester.pump();
      await tester.tap(find.byTooltip('Отправить'));
      await tester.pump();
      await _waitFor(tester, find.byIcon(Icons.done));
      await _settle(tester);
      await tester.pageBack();
      await settleRoutes(tester);
      await _waitFor(tester, find.text('Вы: принял'));

      expect(find.text('Вы: принял'), findsOneWidget,
          reason: 'последнее в строке чата — мой ответ');
      expect(find.text('1'), findsNothing,
          reason: 'прочитанный чат без счётчика непрочитанного');
      expect(app.chat.unreadBadge, 0, reason: 'на значке «Чаты» тоже пусто');
      app.dispose();
    });
  });
}
