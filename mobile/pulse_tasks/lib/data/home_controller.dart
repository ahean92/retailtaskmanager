import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../models/ai_draft.dart';
import '../models/chat.dart';
import '../models/external_app.dart';
import '../models/fill.dart';
import '../models/home.dart';
import '../models/json.dart';
import '../models/quick_create.dart';
import '../models/task_view.dart';
import 'api_client.dart';
import 'local_db.dart';
import 'location_controller.dart';
import 'quiet_after_dispose.dart';
import 'session.dart';
import 'settings.dart';
import 'task_repository.dart';
import 'user_base.dart';

/// Главная страница и то, чем человек создаёт задачи: блоки главной и её объект, пресеты
/// создания со справочниками, внешние приложения, разбор списка, постановка задачи
/// текстом. Всё это приезжает с сервера при синхронизации и живёт в базе вошедшего —
/// главная открывается в подвале без сети с вчерашними числами, а не со спиннером.
class HomeController extends ChangeNotifier with QuietAfterDispose {
  final ApiClient api;
  final Settings settings;
  final Session session;
  final UserBase base;
  final LocationController location;
  final TaskRepository repo;

  /// Человек выбрал объект главной: строка «прошлая проверка» уже перечитана из кэша,
  /// а из сети её дотянет префетч — кого звать, решает SyncCoordinator.
  Future<void> Function()? onObjectSelected;

  HomeController(
      {required this.api,
      required this.settings,
      required this.session,
      required this.base,
      required this.location,
      required this.repo}) {
    base.onChange(_onBase);
  }

  /// Главная, какой её настроили этому человеку в бэк-офисе; пустая — блока «задачи»
  /// хватит, см. HomeScreen.
  HomeLayout layout = const HomeLayout();

  /// Каталог объектов проверки целиком (#37047) — из базы вошедшего, куда его фоном
  /// кладёт [refreshCatalog]. Пустой — каталог ещё не качали: тогда выбор на главной
  /// ограничен объектами из ответа apiHome.
  List<HomeObject> catalog = const [];

  /// Версия, под которой каталог скачан, — сверяется с catalogVersion профиля; null —
  /// каталог не качали.
  String? catalogVersion;

  /// Что этот человек может создать прямо в магазине, вместе со справочниками под это
  /// (шаблоны, исполнители). Пустое — кнопки «создать» нет; наполняется настройкой в
  /// бэк-офисе, без пересборки клиента.
  QuickCreateData quickCreate = const QuickCreateData();

  /// Внешние приложения, настроенные на сервере (#36840). Пустое — секции «Приложения»
  /// на главной нет; наполняется модулем ExternalApp, которого в сборке сервера может
  /// и не быть, — клиент обязан пережить это молча.
  List<ExternalApp> externalApps = const [];

  /// Как этот человек разобрал свой список (#36915) — из его базы, при входе. Экран
  /// «Мои задачи» стартует с этого и записывает каждое изменение через [saveListPrefs];
  /// список, открытый с плитки главной, живёт своим фильтром и сюда не пишет.
  ListPrefs listPrefs = const ListPrefs();

  /// Итог последней завершённой проверки текущего объекта — то, что рисует строка
  /// «Прошлая проверка» на главном. Держится здесь, а не читается виджетом из
  /// sqlite на каждый rebuild: главная перерисовывается каждым notifyListeners
  /// (таймер уведомлений — раз в минуту), и строка не должна дёргать базу и мигать.
  FillSummary? objectPastCheck;

  /// База сменилась: the dashboard is as personal as the tasks under it — it goes with
  /// the base; и набор «что мне разрешено создавать», и внешние приложения — они
  /// отфильтрованы по ролям ушедшего; и разбор списка — следующий раскладывает свой
  /// список сам (#36915). Из новой базы всё это читается обратно: главная, пресеты,
  /// приложения, разбор и строка «прошлая проверка» на главном — из кэша этого же
  /// пользователя, чтобы офлайн-запуск открывался с работающим входом в просмотр.
  Future<void> _onBase(LocalDb? db) async {
    layout = const HomeLayout();
    catalog = const [];
    catalogVersion = null;
    quickCreate = const QuickCreateData();
    externalApps = const [];
    listPrefs = const ListPrefs();
    if (db == null) {
      objectPastCheck = null;
      return;
    }
    await _loadHome(db);
    await _loadCatalog(db);
    await _loadQuickCreate(db);
    await _loadExternalApps(db);
    await _loadListPrefs(db);
    await refreshObjectPastLine();
  }

  /// Pulls the home screen configured for this user. Silent on failure for the same
  /// reason as the brand: the cached layout is a fine answer, and an error banner about
  /// the dashboard must not push the tasks off the screen.
  ///
  /// С координатами места (#37047): сервер отдаёт не весь каталог, а объекты рядом,
  /// объекты открытых задач и выбранный на главной — координаты те же, что уходят в
  /// apiTasks. Без них (роль без геопривязки, место ещё не определяли) — только
  /// объекты открытых задач и выбранный (scope=self): выбирать есть из чего — каталог
  /// лежит в базе, а полный разрез по сети в тысячи мест — сотни килобайт на каждый
  /// возврат на главную. Каталога ещё нет (первый запуск, сервер без apiObjects) —
  /// как раньше, весь список с сервера: иначе выбирать было бы не из чего.
  Future<void> refreshHome() async {
    final db = base.db;
    if (!settings.isConfigured || !session.isActive || db == null) return;
    try {
      final lat = location.place.latitude ?? session.latitude;
      final lon = location.place.longitude ?? session.longitude;
      final j = await api.fetchHome(
          lat: lat,
          lon: lon,
          objectId: settings.objectId,
          self: (lat == null || lon == null) && catalog.isNotEmpty);
      if (j == null) return;
      var layout = HomeLayout.fromJson(j);
      // An empty answer means "not configured on this server" — keep whatever we had
      // rather than replacing a working home screen with a blank one. Числа дня
      // («сегодня сделано N из M» над списком задач) сервер считает и без блоков —
      // их берём, остальное остаётся прежним.
      if (layout.isEmpty) {
        if (layout.todayDone == null &&
            layout.todayTotal == null &&
            layout.pastCheck == null) {
          return;
        }
        layout = HomeLayout(
            blocks: this.layout.blocks,
            objects: this.layout.objects,
            todayDone: layout.todayDone,
            todayTotal: layout.todayTotal,
            pastCheck: layout.pastCheck);
      }
      this.layout = layout;
      await db.cache.saveHome(
          jsonEncode(layout.toJson()), DateTime.now().toIso8601String());
      notifyListeners();
      await refreshObjectPastLine();
    } catch (_) {
      // offline or refused — the cached layout stands
    }
  }

  /// Фоновая докачка каталога объектов (#37047): версия — из профиля
  /// (apiCurrentUser), сам каталог — apiObjects, и только если версия не та, под
  /// которой он лежит в базе. Профиль спрашивается заново, а не берётся из сессии:
  /// там он от момента входа, а каталог меняется и после. Из ответа читаются версия и
  /// роли на объектах — их показывает профиль, и роль, сменённая посреди смены, должна
  /// дойти без перевхода; geoRequired и имя не трогаются, их момент — вход.
  ///
  /// Ошибки тихие, как у главной: офлайн и отказ оставляют то, что лежит в кэше, —
  /// выбор на главной живёт им.
  Future<void> refreshCatalog() async {
    final db = base.db;
    if (!settings.isConfigured || !session.isActive || db == null) return;
    try {
      final profile = await api.fetchCurrentUser();
      // ответ о том, кто спрашивал: пока шёл запрос, на телефоне могли выйти из
      // учётной записи или войти другим — роли чужого профиля ему не записываются
      if (profile != null && jsonStr(profile['id']) == session.performerId) {
        final roles = jsonStr(profile['roles']) ?? '';
        if (roles != session.roles) {
          session.roles = roles;
          await session.save();
          notifyListeners();
        }
      }
      final version = jsonStr(profile?['catalogVersion']);
      if (version == null || version == catalogVersion) return;
      final raw = await api.fetchObjectsRaw();
      catalog = HomeObject.parseList(raw);
      catalogVersion = version;
      await db.cache
          .saveCatalog(raw, version, DateTime.now().toIso8601String());
      notifyListeners();
    } catch (_) {
      // офлайн, отказ или нечитаемое тело — остаётся то, что лежит в кэше
    }
  }

  /// Каталог, который этот человек забрал в прошлый раз, — из его базы: выбор
  /// объекта на главной работает и в подвале без сети.
  Future<void> _loadCatalog(LocalDb db) async {
    final cached = await db.cache.getCatalog();
    if (cached == null) return;
    try {
      catalog = HomeObject.parseList(cached.$1);
      catalogVersion = cached.$2;
    } catch (_) {
      // нечитаемый кэш — версия не запоминается, следующая синхронизация перекачает
    }
  }

  /// Забирает пресеты создания и справочники под них (шаблоны, исполнителей) — три
  /// ручки одним заходом, потому что порознь они бессмысленны: кнопка без бланка не
  /// нарисует форму, бланк без людей не даст выбрать исполнителя.
  ///
  /// Пустой ответ, в отличие от главной, ЗАПИСЫВАЕТСЯ: пресеты выключили в бэк-офисе —
  /// кнопка обязана пропасть при следующей синхронизации. Кэш переживает только ошибку
  /// (офлайн, отказ) — тогда телефон продолжает жить тем, что успел забрать.
  Future<void> refreshQuickCreate() async {
    final db = base.db;
    if (!settings.isConfigured || !session.isActive || db == null) return;
    try {
      final actions = await api.fetchQuickActionsRaw();
      final templates = await api.fetchTemplatesRaw();
      final performers = await api.fetchPerformersRaw();
      quickCreate = QuickCreateData.parse(actions, templates, performers);
      await db.cache.saveQuickCreate(
          actions, templates, performers, DateTime.now().toIso8601String());
      notifyListeners();
    } catch (_) {
      // офлайн или сервер без ручек — остаётся то, что лежит в кэше
    }
  }

  /// Забирает список внешних приложений (#36840). Семантика ответов расходится с
  /// главной и повторяет пресеты, но с одним отличием — 404:
  ///  - непустой и ПУСТОЙ 200 записываются: приложения выключили в бэк-офисе — секция
  ///    обязана пропасть при следующей синхронизации;
  ///  - 404 тоже записывается пустым: ручки нет — модуль ExternalApp из сборки сервера
  ///    убран, и кэш, показывающий секцию вечно, был бы враньём;
  ///  - прочие ошибки (офлайн, 5xx) оставляют кэш — телефон живёт тем, что успел
  ///    забрать.
  Future<void> refreshExternalApps() async {
    final db = base.db;
    if (!settings.isConfigured || !session.isActive || db == null) return;
    String raw;
    try {
      raw = await api.fetchExternalAppsRaw();
    } on ApiException catch (e) {
      if (e.status != 404) return;
      raw = '';
    } catch (_) {
      return; // офлайн или невнятный отказ — остаётся то, что лежит в кэше
    }
    try {
      externalApps = ExternalApp.parseList(raw);
      await db.cache.saveApps(raw, DateTime.now().toIso8601String());
      notifyListeners();
    } catch (_) {
      // нечитаемое тело — кэш и текущий список не трогаем
    }
  }

  /// Приложения, которые этот человек забрал в прошлый раз, — из его собственной базы:
  /// секция главной работает и в подвале без сети.
  Future<void> _loadExternalApps(LocalDb db) async {
    final cached = await db.cache.getApps();
    if (cached == null) return;
    try {
      externalApps = ExternalApp.parseList(cached);
    } catch (_) {
      // нечитаемый кэш — секция появится после первой удачной синхронизации
    }
  }

  /// Разбор списка, каким этот человек его оставил (#36915), — из его базы.
  Future<void> _loadListPrefs(LocalDb db) async {
    final json = await db.cache.getListPrefs();
    if (json == null || json.isEmpty) return;
    try {
      listPrefs =
          ListPrefs.fromJson((jsonDecode(json) as Map).cast<String, dynamic>());
    } catch (_) {
      // нечитаемая настройка — список открывается как в первый раз
    }
  }

  /// Записать разбор списка (#36915): экран отдаёт сюда каждое изменение, чтобы
  /// перезапуск открыл список таким, каким человек его оставил.
  Future<void> saveListPrefs(ListPrefs p) async {
    listPrefs = p;
    final db = base.db;
    if (db == null) return;
    await db.cache.saveListPrefs(jsonEncode(p.toJson()));
  }

  // --- постановка задачи текстом (#AI-1) ---

  /// Доступен ли AI на этом сервере. Спрашивается вместе с пресетами, потому что это
  /// тот же вопрос — «чем этот человек может создать задачу», — и ответ на него так же
  /// приходит с сервера, а не зашит в сборку.
  ///
  /// Правило то же, что у внешних приложений: 404 — ручки нет, пакет AI из сборки
  /// сервера убран, и пункт гаснет; офлайн и прочие отказы (5xx) не гасят
  /// известное — пункт меню остаётся, каким был.
  Future<void> refreshAi() async {
    if (!settings.isConfigured || !session.isActive) return;
    final enabled = await _sectionEnabled(
        () async => (await api.fetchAiInfo()).enabled);
    if (enabled == null || enabled == session.aiEnabled) return;
    session.aiEnabled = enabled;
    await session.save();
    notifyListeners();
  }

  /// Включён ли чат на этом сервере (#37369) и создаются ли в нём группы с телефона
  /// (#38158). Спрашивается тем же циклом, что и AI: это тот же вопрос — «какие
  /// разделы этому человеку показывает сервер», — и по тому же правилу: 404 (пакета
  /// чата на сервере нет) гасит иконку, офлайн и 5xx оставляют известное.
  Future<void> refreshChatInfo() async {
    if (!settings.isConfigured || !session.isActive) return;
    ChatInfo? info;
    final enabled = await _sectionEnabled(() async {
      info = await api.fetchChatInfo();
      return info!.enabled;
    });
    if (enabled == null) return;
    final groups = enabled && (info?.groupCreate ?? false);
    if (enabled == session.chatEnabled && groups == session.chatGroupCreate) {
      return;
    }
    session.chatEnabled = enabled;
    session.chatGroupCreate = groups;
    await session.save();
    notifyListeners();
  }

  /// Ответ сервера о разделе: включён, выключен (и 404 — ручки нет), null — ответа
  /// нет (офлайн, 5xx): телефон живёт тем, что знал.
  Future<bool?> _sectionEnabled(Future<bool> Function() ask) async {
    try {
      return await ask();
    } on ApiException catch (e) {
      return e.status == 404 ? false : null;
    } catch (_) {
      return null;
    }
  }

  /// Спросить AI о задаче. Место и координаты — те же, которыми живёт весь клиент:
  /// по ним сервер понимает «здесь» и подбирает кандидатов рядом.
  /// [card] — черновик на карточке с правками человека (см. [AiApi.aiDraft]).
  Future<AiDraft> aiDraft(String dialogId, String text, {AiDraft? card}) =>
      api.aiDraft(
        dialogId,
        text,
        objectId: location.place.objectId ?? objectId,
        lat: location.place.latitude ?? session.latitude,
        lon: location.place.longitude ?? session.longitude,
        card: card,
      );

  /// Шаблон по коду из кэша пресетов — им сеется бланк создаваемой задачи
  /// ([TaskRepository.createTask]); null — кода нет или шаблон не забирали.
  PresetTemplate? templateByCode(String? code) =>
      code == null ? null : quickCreate.templates[code];

  /// Создать задачу по подтверждённому черновику — обычным путём, той же очередью и
  /// той же ручкой apiCreateTask, что и пресет. Ключ задачи — ключ разговора, поэтому
  /// сервер связывает её с AI-запросом сам, и отдельной ручки подтверждения не нужно.
  ///
  /// Бланк здесь не открывается, даже если он у задачи есть: поручение уходит в чужой
  /// список, и заполнять его будет исполнитель, а не автор.
  Future<String> createFromAiDraft(AiDraft draft) => repo.createTask(
        typeId: draft.typeId!,
        objectId: draft.objectId!,
        name: draft.name!.trim(),
        templateCode: draft.templateCode,
        template: templateByCode(draft.templateCode),
        priorityId: draft.priorityId,
        requirePhoto: draft.photoRequired,
        objectName: draft.objectName,
        objectAddress: draft.objectAddress,
        deadline: draft.deadlineDate,
        description: draft.description,
        assigneeId: draft.performerId,
        assigneeName: draft.performerName,
        // исполнителя AI не назвал — решают правила назначения, как в бэк-офисе
        assignByRule: draft.performerId == null,
        clientId: draft.dialogId,
        startFilling: false,
      );

  /// Пресеты, которые этот человек забрал в прошлый раз, — из его собственной базы.
  /// Именно этот путь делает «создать проверку в подвале без сети» возможным.
  Future<void> _loadQuickCreate(LocalDb db) async {
    final cached = await db.cache.getQuickCreate();
    if (cached == null) return;
    try {
      quickCreate = QuickCreateData.parse(cached.$1, cached.$2, cached.$3);
    } catch (_) {
      // нечитаемый кэш — кнопка появится после первой удачной синхронизации
    }
  }

  /// Между какими объектами человек выбирает на главной: весь каталог, когда он
  /// скачан (#37047), иначе объекты из ответа apiHome — объекты рядом и объекты задач.
  List<HomeObject> get selectableObjects =>
      catalog.isNotEmpty ? catalog : layout.objects;

  /// Объект по ключу — из ответа главной или из каталога; null — нет нигде.
  HomeObject? objectById(String? id) {
    if (id == null) return null;
    for (final o in layout.objects) {
      if (o.id == id) return o;
    }
    for (final o in catalog) {
      if (o.id == id) return o;
    }
    return null;
  }

  /// The object whose numbers the home screen shows: the person's own choice while it is
  /// still valid, else the shop they are standing at, else the first one the server sent —
  /// a fresh install opens on a shop rather than on empty tiles.
  ///
  /// The located shop outranks the alphabet on purpose: for an account that works by
  /// location the task list is that shop's, and a dashboard defaulting to whichever shop
  /// sorts first would disagree with the list under every tile.
  ///
  /// «Valid» — известен главной или каталогу (#37047): выбранный из каталога объект вне
  /// радиуса в ответе apiHome появится только следующим запросом, с ним как objectId.
  String? get objectId {
    final saved = settings.objectId;
    if (saved.isNotEmpty && objectById(saved) != null) return saved;
    final located = location.place.objectId;
    if (located != null && objectById(located) != null) return located;
    return layout.objects.isEmpty ? null : layout.objects.first.id;
  }

  HomeObject? get currentObject => objectById(objectId);

  /// Объект для создаваемой задачи — «где я стою»: для работающего по геолокации —
  /// определённый по координатам, иначе выбранный на главной; свежая установка
  /// получает первый с сервера. Экран может подменить его выбором из [createObjectChoices].
  CreateObject? get createObject {
    final located = location.place.object;
    if (session.geoRequired && located != null) {
      return (id: located.id, name: located.name, address: located.address);
    }
    final current = currentObject;
    if (current != null) {
      return (id: current.id, name: current.name, address: current.address);
    }
    if (located != null) {
      return (id: located.id, name: located.name, address: located.address);
    }
    return null;
  }

  /// Между какими объектами можно выбирать, ставя задачу: для работающего по
  /// геолокации — соседи по координатам, для остальных — те же, что на главной
  /// ([selectableObjects]). Одно правило на экран создания по пресету и на AI-экран.
  List<CreateObject> get createObjectChoices {
    if (session.geoRequired) {
      return [
        for (final o in location.place.nearby)
          (id: o.id, name: o.name, address: o.address)
      ];
    }
    return [
      for (final o in selectableObjects)
        (id: o.id, name: o.name, address: o.address)
    ];
  }

  /// Создать задачу по черновику пресета — той же очередью и той же ручкой, что и
  /// прочие рождённые на телефоне (#36716). Кому уйдёт, решает черновик
  /// ([PresetDraft.assignee]); что не хватает — тоже он, и сюда приходит уже полный.
  ///
  /// Задача на соседний объект без переключения была бы «не здесь» — видимой, но
  /// только для чтения (#36837), — и бланк не открылся бы; выбор соседа на экране
  /// создания и есть ответ «я стою там», контекст переезжает за ним.
  Future<String> createFromPreset(PresetDraft d) async {
    final object = d.object!;
    final preset = d.preset;
    final assignee = d.assignee(quickCreate);
    final uuid = await repo.createTask(
      typeId: preset.typeId!,
      templateCode: preset.templateCode,
      template: d.template,
      priorityId: preset.priorityId,
      requirePhoto: preset.requirePhoto,
      executionKind: preset.executionKind,
      objectId: object.id,
      objectName: object.name,
      objectAddress: object.address,
      name: d.name.trim(),
      deadline: d.deadline,
      description: d.description.trim().isEmpty ? null : d.description.trim(),
      photoPaths: d.photoPaths,
      assigneeId: assignee?.id,
      assigneeName: assignee?.name,
      quickActionCode: preset.code,
      messageId: d.messageId,
      acceptance: preset.acceptance,
      assignByRule: preset.assign == 'byRule',
    );
    if (session.geoRequired &&
        object.id != location.place.objectId &&
        location.place.objects.any((o) => o.id == object.id)) {
      await location.selectNearby(object.id);
    }
    return uuid;
  }

  Future<void> selectObject(String id) async {
    settings.objectId = id;
    await settings.save();
    notifyListeners();
    // строка «прошлая проверка» — уже нового объекта: из кэша в этом же кадре, из
    // сети — как только префетч дотянется (иначе вход с карточки объекта появлялся
    // бы только после следующей полной синхронизации)
    await refreshObjectPastLine();
    unawaited(onObjectSelected?.call());
  }

  /// The dashboard this person last saw, straight out of their own base — so a phone
  /// opened in the aisle without a signal shows yesterday's numbers rather than a spinner,
  /// and shows *theirs*.
  Future<void> _loadHome(LocalDb db) async {
    var json = await db.cache.getHome();
    // an installation updated from the build that kept one home screen for the whole
    // device: it belongs to whoever signs in first, same as the base itself
    if (json == null) {
      json = await Settings.takeLegacyHomeJson();
      if (json != null && json.isNotEmpty) {
        await db.cache.saveHome(json, DateTime.now().toIso8601String());
      }
    }
    if (json == null || json.isEmpty) return;
    try {
      layout =
          HomeLayout.fromJson((jsonDecode(json) as Map).cast<String, dynamic>());
    } catch (_) {
      // stored layout unreadable — the app falls back to the plain task list
    }
  }

  /// Перечитать строку «прошлая проверка» текущего объекта из кэша — при смене
  /// объекта, после префетча и при входе (офлайн-старт живёт тем же кэшем).
  Future<void> refreshObjectPastLine() async {
    final db = base.db;
    final obj = objectId;
    if (db == null || obj == null || !layout.canSeePastChecks) {
      objectPastCheck = null;
      notifyListeners();
      return;
    }
    FillSummary? line;
    try {
      final row = await db.cache.getPastFillCache('object', obj);
      if (row != null) {
        final info = (jsonDecode((row['infoJson'] as String?) ?? '{}') as Map)
            .cast<String, dynamic>();
        final s = FillSummary.fromJson(info);
        if (s.date != null) line = s;
      }
    } catch (_) {
      // нечитаемый кэш — строки просто нет до следующей синхронизации
    }
    objectPastCheck = line;
    notifyListeners();
  }
}
