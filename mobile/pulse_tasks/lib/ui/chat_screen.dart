import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../data/chat_controller.dart';
import '../data/home_controller.dart';
import '../data/task_repository.dart';
import '../data/unsent.dart';
import '../models/chat.dart';
import '../models/quick_create.dart';
import 'chat_group_screen.dart';
import 'quick_create_screen.dart';
import 'theme.dart';
import 'widgets/ds.dart';
import 'widgets/photo_picker.dart';
import 'widgets/preset_tile.dart';
import 'widgets/task_photo.dart';

/// Переписка одного чата (#37369): пузыри как в ленте задачи — свои справа, чужие
/// слева, в группе — с именем автора; между днями разделители. ✓ — отправлено,
/// ✓✓ — доставлено, ✓✓ цветом — прочитано; пока не на сервере — часики. Долгое
/// нажатие — меню сообщения: «Ответить» и «Создать задачу» (#37441, дизайн-док этап 2: сообщение превращается
/// в поручение, в чат уходит ответ «Создана задача ST…»); фото —
/// миниатюрой и во весь экран; в чате «только чтение» вместо поля ввода — строка
/// «Только чтение»; в меню — «Выключить звук»/«Включить звук» и у групп «О группе»
/// (#38158: состав, а в своей группе — добавить участника и выйти). Открытая переписка опрашивает сервер
/// каждые 10 секунд и гасит непрочитанное при показе; сообщение пишется и без
/// связи — пузырём с часиками (ChatConversationController).
class ChatScreen extends StatefulWidget {
  final int? chatId;
  final int? userId;

  const ChatScreen({super.key, this.chatId, this.userId})
      : assert(chatId != null || userId != null);

  @override
  State<ChatScreen> createState() => _ChatScreenState();
}

class _ChatScreenState extends State<ChatScreen> with WidgetsBindingObserver {
  /// null — базы нет (сессия умерла под открытой перепиской): экран рисует пустое
  /// место, а не роняет то, чему осталось жить один кадр.
  ChatConversationController? _controller;
  ChatConversationController get _c => _controller!;
  final TextEditingController _text = TextEditingController();
  final ScrollController _scroll = ScrollController();

  /// Снимок, выбранный к следующему сообщению, и сообщение, на которое отвечают,
  /// — показаны над полем ввода, пока не отправлены или не убраны.
  String? _photo;
  int? _replyTo;
  String? _replyAuthor;
  String? _replyText;
  bool _sending = false;

  /// Сколько серверных сообщений было на экране при последней отметке прочтения —
  /// отметка ставится, только когда их стало больше, а не на каждую перерисовку.
  int _markedCount = -1;

  /// Граница «история / новое» — самое свежее серверное сообщение, когда переписка
  /// загрузилась. История растёт вверх от нижнего края ленты: страница старых
  /// сообщений встаёт над ней и не сдвигает того, что человек читает. Новое и
  /// неотправленное — ниже границы: приходит, не трогая историю, и видно сразу,
  /// если человек внизу. null — серверных сообщений не было, всё — «новое».
  int? _splitId;
  bool _splitFixed = false;
  final Key _newKey = const ValueKey('new');

  /// Ближе к нижнему краю, чем на столько, — «внизу»: новое прокручивается в вид.
  static const double _bottomSlack = 48;

  /// Регистрация в реестре открытых переписок (#37370): по ней пуш чата решает,
  /// «просто обновиться» вместо плашки и не открыть вторую копию экрана.
  OpenChatEntry? _openEntry;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    final repo = context.read<TaskRepository>();
    final db = repo.localDb;
    if (db == null) return;
    final c = ChatConversationController(
        db: db, api: repo.api, chatId: widget.chatId, userId: widget.userId);
    _controller = c;
    // список и бейдж перечитываются очередями: отправка, дожим, отметка
    c.onQueueChanged = () {
      if (mounted) context.read<ChatListController>().loadLocal();
    };
    c.refreshChats = () async {
      if (mounted) {
        await context.read<ChatListController>().refresh(withContacts: false);
      }
    };
    c.addListener(_onChanged);
    _scroll.addListener(_onScroll);
    c.load();
    // приложение на экране (resumed) — опрос идёт; о чьём-то жизненном цикле
    // платформа не сказала (тесты) — опрос не заводится вовсе
    if (WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed) {
      c.startPolling();
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // маршрут появляется только здесь, а не в initState; серверный чат адресуем
    // по chatId — диалог по userId пушу ещё неизвестен (диалог станет серверным
    // после первого сообщения и синхронизации)
    if (_openEntry == null && widget.chatId != null) {
      final route = ModalRoute.of(context);
      if (route != null) {
        _openEntry = OpenChatEntry(widget.chatId!, () => route.isCurrent,
            () => unawaited(_controller?.refreshNow()));
      }
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _openEntry?.remove();
    _controller?.removeListener(_onChanged);
    _scroll.removeListener(_onScroll);
    _controller?.dispose();
    _text.dispose();
    _scroll.dispose();
    super.dispose();
  }

  /// Опрос живёт, пока переписка на экране: сворачивать приложение — не значит
  /// читать переписку, и опрос в фоне только жёг бы сеть. Приложение, о жизненном
  /// цикле которого платформа ещё не сказала (тесты), тоже не опрашивает.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _controller?.startPolling();
    } else if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.inactive) {
      _controller?.stopPolling();
    }
  }

  /// Новое прокручивается в вид, только если человек был внизу (или переписка
  /// только что открылась): читающего историю опрос с места не сдвигает.
  void _onChanged() {
    if (!mounted) return;
    final pos = _scroll.hasClients ? _scroll.position : null;
    final atBottom =
        pos == null || pos.maxScrollExtent - pos.pixels <= _bottomSlack;
    if (!_splitFixed) {
      // пока переписка грузится, всё пришедшее — история
      _splitId = _newestServerId();
      _splitFixed = !_c.loading;
    }
    final shown = _c.items.where((m) => !m.pending).length;
    setState(() {});
    if (_c.loading || shown == _markedCount) return;
    final first = _markedCount < 0;
    _markedCount = shown;
    _c.markRead();
    if (first || atBottom) _jumpToBottom();
  }

  int? _newestServerId() {
    int? max;
    for (final m in _c.items) {
      if (!m.pending && (max == null || m.id > max)) max = m.id;
    }
    return max;
  }

  /// Доскроллил до верха — подвезти историю; внизу ничего не ждём.
  void _onScroll() {
    final pos = _scroll.position;
    if (pos.pixels <= pos.minScrollExtent + 200 && !pos.outOfRange) {
      unawaited(_controller?.loadOlder() ?? Future.value());
    }
  }

  void _jumpToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scroll.hasClients) return;
      _scroll.jumpTo(_scroll.position.maxScrollExtent);
    });
  }

  @override
  Widget build(BuildContext context) {
    if (_controller == null) return const SizedBox.shrink();
    final chat = _c.chat;
    return Scaffold(
      appBar: AppBar(
        // заголовок — имя переписки; меняется, когда локальный диалог стал серверным
        title: Text(
          _c.title,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(fontSize: 16),
        ),
        actions: [
          if (_c.syncing)
            const Padding(
              padding: EdgeInsets.symmetric(horizontal: 8),
              child: Center(
                child: SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2)),
              ),
            ),
          // звук чата — у серверного чата; локальный диалог заглушить нельзя,
          // пока сервер его не создал. Действие всегда глаголом: что произойдёт
          // по тапу — «Выключить звук» у звучащего, «Включить звук» у тихого.
          // «О группе» — у группы и у своей группы, ставшей по составу диалогом
          if (_c.chatId != null)
            PopupMenuButton<String>(
              onSelected: (v) =>
                  v == 'group' ? _openGroupInfo() : _toggleMute(),
              itemBuilder: (_) => [
                if (chat?.hasGroupInfo ?? false)
                  PopupMenuItem(
                    value: 'group',
                    child: Row(
                      children: [
                        Icon(Icons.group_outlined,
                            size: 20, color: Wms.primary),
                        const SizedBox(width: 12),
                        const Text('О группе'),
                      ],
                    ),
                  ),
                PopupMenuItem(
                  value: 'mute',
                  child: Row(
                    children: [
                      Icon(
                        (chat?.muted ?? false)
                            ? Icons.notifications_outlined
                            : Icons.notifications_off_outlined,
                        size: 20,
                        color: Wms.primary,
                      ),
                      const SizedBox(width: 12),
                      Text((chat?.muted ?? false)
                          ? 'Включить звук'
                          : 'Выключить звук'),
                    ],
                  ),
                ),
              ],
            ),
        ],
      ),
      body: Column(
        children: [
          if (!_c.online)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
              child: Row(
                children: [
                  Icon(Icons.cloud_off, size: 14, color: Wms.muted),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      '${offlineLead(_c.serverDown)} — показана сохранённая '
                      'переписка; новое уйдёт при связи',
                      style: TextStyle(fontSize: 12, color: Wms.muted),
                    ),
                  ),
                ],
              ),
            ),
          Expanded(child: _feed(context)),
          if (_c.error != null && _c.items.isEmpty)
            Padding(
              padding: const EdgeInsets.all(16),
              child: Text(_c.error!,
                  style: TextStyle(fontSize: 13, color: Wms.muted)),
            ),
          _composerArea(context),
        ],
      ),
    );
  }

  Widget _feed(BuildContext context) {
    if (_c.loading && _c.items.isEmpty) {
      return const Center(child: CircularProgressIndicator());
    }
    // «Какое сегодня» — серверное today строки чата (#37125); нет строки — дата
    // устройства, разделители без неё честнее, чем никакие
    final today = _c.chat?.serverToday ?? DateTime.now();
    if (_c.items.isEmpty) {
      return Center(
        child: Text(_c.error ?? 'Сообщений пока нет — напишите первым',
            style: TextStyle(fontSize: 13, color: Wms.muted)),
      );
    }
    // Цитата ответа для своего неотправленного: автор и текст берутся из
    // исходного сообщения на экране — очередь хранит только id ответа
    final items = _c.items;
    final byId = {
      for (final m in items)
        if (!m.pending && m.id > 0) m.id: m,
    };
    // история — серверные не новее границы; в items они всегда первыми
    final split = _splitId;
    var s = 0;
    while (split != null &&
        s < items.length &&
        !items[s].pending &&
        items[s].id <= split) {
      s++;
    }
    // строка ленты — сообщение с разделителем дня над ним: индекс строки в своём
    // сливере не меняется, когда сверху встаёт страница истории
    Widget row(int i) {
      final m = items[i];
      final quoteSource = m.pending ? byId[m.replyId] : null;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (i == 0 || _dayOf(items[i - 1]) != _dayOf(m))
            _DaySeparator(label: _dayLabel(m.when, today)),
          _Bubble(
            message: m,
            controller: _c,
            // имя автора — в группе и ролевом чате; диалог и так знает обоих
            showAuthor:
                !m.mine && (_c.chat?.kind ?? ChatKind.dialog) != ChatKind.dialog,
            replyQuoteAuthor: m.pending
                ? (quoteSource == null
                    ? null
                    : (quoteSource.mine ? 'Вы' : quoteSource.author))
                : m.replyAuthor,
            replyQuoteText: m.pending ? quoteSource?.text : m.replyText,
            onReply: _canReplyTo(m) || _canTaskFrom(m)
                ? () => _messageActions(m)
                : null,
            onDiscard: m.pending && m.sendError != null && m.clientId != null
                ? () => _discard(m.clientId!)
                : null,
          ),
        ],
      );
    }

    // Нижний край ленты — граница: история над ней растёт вверх (свежая ближе
    // к краю), новое — вниз. Подгрузка истории добавляет строки сверху и не
    // сдвигает прочитанного; пришедшее снизу не трогает историю.
    return CustomScrollView(
      controller: _scroll,
      center: _newKey,
      anchor: 1,
      slivers: [
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
          sliver: SliverList(
            delegate: SliverChildBuilderDelegate(
              (context, k) => k < s
                  ? row(s - 1 - k)
                  : const Padding(
                      padding: EdgeInsets.symmetric(vertical: 8),
                      child: Center(
                          child: SizedBox(
                              width: 16,
                              height: 16,
                              child:
                                  CircularProgressIndicator(strokeWidth: 2))),
                    ),
              childCount: s + (_c.loadingOlder ? 1 : 0),
            ),
          ),
        ),
        SliverPadding(
          key: _newKey,
          padding: EdgeInsets.fromLTRB(16, 0, 16, s < items.length ? 8 : 0),
          sliver: SliverList(
            delegate: SliverChildBuilderDelegate(
              (context, k) => row(s + k),
              childCount: items.length - s,
            ),
          ),
        ),
      ],
    );
  }

  /// Ответить можно на серверное сообщение (его id уезжает в replyTo); свой ответ
  /// на неотправленное, которого на сервере нет, сервер отверг бы.
  bool _canReplyTo(ChatMessage m) =>
      _canInput && !m.pending && m.id > 0;

  /// Создать задачу можно из любого серверного сообщения (#37441) — своего тоже:
  /// «снимок полки себе в поручение» — тот же мост. Чат «только чтение» — не
  /// препятствие: создание задачи — не письмо в чат, из ролевого она рождается
  /// просто без ответа (решает сервер).
  bool _canTaskFrom(ChatMessage m) => !m.pending && m.id > 0;

  // --- меню сообщения: ответить / создать задачу (#37441) ---

  /// Долгое нажатие на пузырь. Пока действие было одно, меню не требовалось
  /// (#37369); теперь их два, и жест открывает список — «Ответить» идёт прежним
  /// путём, «Создать задачу» — мостом из дизайн-дока (этап 2).
  Future<void> _messageActions(ChatMessage m) async {
    final reply = _canReplyTo(m);
    final task = _canTaskFrom(m);
    if (!reply && !task) return;
    await showDsSheet<void>(
      context,
      title: 'Сообщение',
      children: [
        if (reply)
          _messageAction(Icons.reply, 'Ответить', () => _startReply(m)),
        if (task)
          _messageAction(Icons.add_task, 'Создать задачу',
              () => unawaited(_openTaskFromMessage(m))),
      ],
    );
  }

  /// Пункт меню сообщения: закрывает лист и выполняет действие.
  Widget _messageAction(IconData icon, String title, VoidCallback action) =>
      InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: () {
          Navigator.of(context).pop();
          action();
        },
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 12),
          child: Row(
            children: [
              Icon(icon, size: 22, color: Wms.primary),
              const SizedBox(width: 12),
              Text(title,
                  style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                      color: Wms.text)),
            ],
          ),
        ),
      );

  /// Мост «сообщение → задача» (#37441): выбор пресета тем же списком, что и «+»
  /// на главной (AI сюда не входит — у него свой экран со своим сценарием), затем
  /// обычный экран создания с текстом сообщения в описании и цитатой источника.
  /// Задача уезжает той же офлайн-очередью; ответ в чат поставит сервер, и открытая
  /// переписка заберёт его своим 10-секундным опросом.
  Future<void> _openTaskFromMessage(ChatMessage m) async {
    final home = context.read<HomeController>();
    final actions = home.quickCreate.actions;
    if (actions.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('Создание задач не настроено — сообщите администратору')));
      return;
    }
    QuickPreset? preset;
    if (actions.length == 1) {
      preset = actions.first;
    } else {
      preset = await showDsSheet<QuickPreset>(
        context,
        title: 'Создать задачу',
        children: [
          for (final a in actions)
            PresetTile(preset: a, onTap: () => Navigator.of(context).pop(a)),
        ],
      );
    }
    if (preset == null || !mounted) return;
    await Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => QuickCreateScreen(
        preset: preset!,
        messageId: m.id,
        messageText: m.text,
        messageHasPhoto: m.fileImage,
        messageHasFile: m.fileName != null,
      ),
    ));
  }

  bool get _canInput => !_readonly;

  bool get _readonly => _c.chat?.readonly ?? false;

  DateTime? _dayOf(ChatMessage m) {
    final w = m.when;
    return w == null ? null : DateTime(w.year, w.month, w.day);
  }

  static String _dayLabel(DateTime? t, DateTime today) {
    if (t == null) return '';
    const months = [
      'января', 'февраля', 'марта', 'апреля', 'мая', 'июня',
      'июля', 'августа', 'сентября', 'октября', 'ноября', 'декабря',
    ];
    final d = DateTime.utc(t.year, t.month, t.day);
    final now = DateTime.utc(today.year, today.month, today.day);
    final diff = now.difference(d).inDays;
    if (diff <= 0) return 'Сегодня';
    if (diff == 1) return 'Вчера';
    return '${t.day} ${months[t.month - 1]}'
        '${today.year != t.year ? ' ${t.year}' : ''}';
  }

  // --- поле ввода или «только чтение» ---

  Widget _composerArea(BuildContext context) {
    if (_controller == null) return const SizedBox.shrink();
    if (_readonly) {
      // что решает сервер, то и показано: ролевой чат и «только чтение» (#37369)
      return Container(
        width: double.infinity,
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
        decoration: BoxDecoration(
          color: Wms.card,
          border: Border(top: BorderSide(color: Wms.line)),
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(Icons.lock_outline, size: 16, color: Wms.muted),
            const SizedBox(width: 8),
            Text('Только чтение',
                style: TextStyle(fontSize: 14, color: Wms.muted)),
          ],
        ),
      );
    }
    return Container(
      decoration: BoxDecoration(
        color: Wms.card,
        border: Border(top: BorderSide(color: Wms.line)),
      ),
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (_replyTo != null)
                Padding(
                  padding: const EdgeInsets.only(bottom: 6),
                  child: Row(
                    children: [
                      Icon(Icons.reply, size: 16, color: Wms.primary),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          '${_replyAuthor ?? ''}: ${_replyText ?? ''}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style:
                              TextStyle(fontSize: 12, color: Wms.muted),
                        ),
                      ),
                      IconButton(
                        tooltip: 'Отменить ответ',
                        icon: const Icon(Icons.close, size: 18),
                        onPressed: _sending
                            ? null
                            : () => setState(() {
                                  _replyTo = null;
                                  _replyAuthor = null;
                                  _replyText = null;
                                }),
                      ),
                    ],
                  ),
                ),
              if (_photo != null)
                Padding(
                  padding: const EdgeInsets.only(bottom: 6),
                  child: Row(
                    children: [
                      ClipRRect(
                        borderRadius: BorderRadius.circular(8),
                        child: Image.file(File(_photo!),
                            width: 56,
                            height: 56,
                            fit: BoxFit.cover,
                            errorBuilder: (_, __, ___) => brokenPhoto(56)),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text('Фото уйдёт вместе с сообщением',
                            style:
                                TextStyle(fontSize: 12, color: Wms.muted)),
                      ),
                      IconButton(
                        tooltip: 'Убрать фото',
                        icon: const Icon(Icons.close),
                        onPressed: _sending
                            ? null
                            : () => setState(() => _photo = null),
                      ),
                    ],
                  ),
                ),
              Row(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  IconButton(
                    tooltip: 'Фото',
                    icon:
                        Icon(Icons.add_a_photo_outlined, color: Wms.primary),
                    onPressed: _sending ? null : _pickPhoto,
                  ),
                  Expanded(
                    child: TextField(
                      controller: _text,
                      minLines: 1,
                      maxLines: 4,
                      textInputAction: TextInputAction.newline,
                      decoration: InputDecoration(
                        hintText: 'Написать…',
                        isDense: true,
                        border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(20)),
                        contentPadding: const EdgeInsets.symmetric(
                            horizontal: 14, vertical: 10),
                      ),
                      onChanged: (_) => setState(() {}),
                    ),
                  ),
                  const SizedBox(width: 4),
                  IconButton.filled(
                    tooltip: 'Отправить',
                    icon: const Icon(Icons.send, size: 20),
                    onPressed: _canSend ? _send : null,
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  bool get _canSend =>
      !_sending && (_text.text.trim().isNotEmpty || _photo != null);

  /// Камера или галерея — тот же выбор, что у ленты задачи: снимок «с места»
  /// делают камерой, а «вот что было утром» берут из галереи.
  Future<void> _pickPhoto() async {
    final source = await askPhotoSource(context);
    if (source == null || !mounted) return;
    await pickOnePhoto(context, source, (path) async {
      if (mounted) setState(() => _photo = path);
    });
  }

  void _startReply(ChatMessage m) {
    HapticFeedback.mediumImpact();
    setState(() {
      _replyTo = m.id;
      _replyAuthor = m.mine ? 'Вы' : (m.author ?? '');
      _replyText = (m.text ?? '').trim().isEmpty ? 'Фотография' : m.text;
    });
  }

  Future<void> _send() async {
    final messenger = ScaffoldMessenger.of(context);
    setState(() => _sending = true);
    try {
      await _c.send(_text.text,
          photoPath: _photo, replyTo: _replyTo);
      _text.clear();
      _photo = null;
      _replyTo = null;
      _replyAuthor = null;
      _replyText = null;
      _jumpToBottom();
      if (!_c.online) {
        messenger.showSnackBar(const SnackBar(
          content: Text('Сохранено офлайн — отправится при связи'),
          duration: Duration(seconds: 2),
        ));
      }
    } catch (e) {
      messenger.showSnackBar(
          SnackBar(content: Text('Не удалось сохранить сообщение: $e')));
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  Future<void> _discard(String clientId) async {
    await _c.discard(clientId);
  }

  /// «О группе» (#38158). Вышел из группы — телефон забывает чат (кэш, вложения,
  /// неотправленное), список перечитывается, переписка закрывается.
  Future<void> _openGroupInfo() async {
    final chat = _c.chat;
    if (chat == null) return;
    final left = await Navigator.of(context).push<bool>(MaterialPageRoute(
        builder: (_) => ChatGroupInfoScreen(chat: chat)));
    if (left != true || !mounted) return;
    final list = context.read<ChatListController>();
    final nav = Navigator.of(context);
    final messenger = ScaffoldMessenger.of(context);
    await _c.forget();
    await list.loadLocal();
    unawaited(list.refresh());
    if (!mounted) return;
    nav.pop();
    messenger.showSnackBar(SnackBar(
        content: Text('Вы вышли из группы «${chat.name ?? 'Группа'}»')));
  }

  /// Переключить звук без очереди: вызов ждём и при отказе говорим почему — кэш списка
  /// всё равно вернёт серверное значение следующей синхронизацией.
  Future<void> _toggleMute() async {
    final messenger = ScaffoldMessenger.of(context);
    final muted = _c.chat?.muted ?? false;
    try {
      await _c.setMuted(!muted);
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text('$e')));
    }
  }
}

/// Разделитель дней — от серверного today, как заголовки ленты (#37125).
class _DaySeparator extends StatelessWidget {
  final String label;

  const _DaySeparator({required this.label});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Center(
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
          decoration: BoxDecoration(
            color: Wms.chipBg,
            borderRadius: BorderRadius.circular(999),
          ),
          child: Text(label,
              style: TextStyle(fontSize: 12, color: Wms.text2)),
        ),
      ),
    );
  }
}

/// Одно сообщение: свои справа на подложке выделения, чужие слева на карточке;
/// имя автора в группе, цитата ответа, фото миниатюрой (и во весь экран по тапу),
/// галки статуса у своих, у неотправленного — часики, у отвергнутого — причина.
class _Bubble extends StatelessWidget {
  final ChatMessage message;
  final ChatConversationController controller;
  final bool showAuthor;

  /// Цитата ответа: у серверного сообщения — как его прислал сервер, у своего
  /// неотправленного — из исходного сообщения на экране (null — исходного нет,
  /// цитата не рисуется).
  final String? replyQuoteAuthor;
  final String? replyQuoteText;

  /// Долгое нажатие — меню сообщения: «Ответить», «Создать задачу» (#37441).
  /// Имя оставлено от #37369, где жест значил ровно «ответить».
  final VoidCallback? onReply;
  final VoidCallback? onDiscard;

  const _Bubble({
    required this.message,
    required this.controller,
    required this.showAuthor,
    this.replyQuoteAuthor,
    this.replyQuoteText,
    this.onReply,
    this.onDiscard,
  });

  @override
  Widget build(BuildContext context) {
    final m = message;
    final mine = m.mine;
    final failed = m.sendError != null;
    return Align(
      alignment: mine ? Alignment.centerRight : Alignment.centerLeft,
      child: GestureDetector(
        // Долгое нажатие — меню сообщения (#37369 «Ответить», #37441 добавил
        // «Создать задачу» — действий стало два, меню стало нужно)
        onLongPress: onReply,
        child: Container(
          constraints: BoxConstraints(
              maxWidth: MediaQuery.of(context).size.width * 0.82),
          margin: const EdgeInsets.symmetric(vertical: 4),
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 6),
          decoration: BoxDecoration(
            color: mine ? Wms.active : Wms.card,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: failed ? Wms.warn : Wms.line),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              if (showAuthor || m.edited) ...[
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (showAuthor)
                      Flexible(
                        child: Text(
                          m.author ?? '',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w700,
                              color: mine ? Wms.primaryDark : Wms.primary),
                        ),
                      ),
                    if (m.edited) ...[
                      if (showAuthor) const SizedBox(width: 6),
                      Text('изменено',
                          style:
                              TextStyle(fontSize: 11, color: Wms.muted)),
                    ],
                  ],
                ),
                const SizedBox(height: 4),
              ],
              if (m.replyId != null &&
                  (replyQuoteAuthor != null || replyQuoteText != null)) ...[
                _Quote(
                    author: replyQuoteAuthor ?? '',
                    text: replyQuoteText ?? ''),
                const SizedBox(height: 4),
              ],
              if ((m.text ?? '').trim().isNotEmpty)
                Text(m.text!.trim(), style: const TextStyle(fontSize: 14)),
              if (m.photoPath != null) ...[
                const SizedBox(height: 6),
                TaskPhotoThumb(
                    key: ValueKey('local:${m.photoPath}'),
                    loader: localPhoto(File(m.photoPath!))),
              ],
              if (m.fileImage) ...[
                const SizedBox(height: 6),
                TaskPhotoThumb(
                  key: ValueKey('message:${m.id}'),
                  size: 180,
                  loader: ({required bool thumb}) =>
                      controller.photoFile(m.id, thumb: thumb),
                  onBroken: () => unawaited(controller.evictPhoto(m.id)),
                ),
              ],
              if (m.fileName != null && !m.fileImage) ...[
                const SizedBox(height: 6),
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.attach_file, size: 14, color: Wms.muted),
                    const SizedBox(width: 4),
                    Flexible(
                      child: Text(m.fileName ?? 'файл',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                              fontSize: 12, color: Wms.muted)),
                    ),
                  ],
                ),
              ],
              const SizedBox(height: 4),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(_when(m.when),
                      style: TextStyle(fontSize: 11, color: Wms.muted)),
                  // ещё не на сервере — часики на месте галки; отказ сервера —
                  // словами: без причины застрявшее сообщение не объяснить
                  if (m.pending && !failed) ...[
                    const SizedBox(width: 4),
                    Icon(Icons.schedule,
                        size: 14,
                        color: Wms.muted,
                        semanticLabel: 'Не отправлено'),
                  ],
                  if (failed) ...[
                    const SizedBox(width: 4),
                    Icon(Icons.error_outline, size: 13, color: Wms.warn),
                    const SizedBox(width: 4),
                    Flexible(
                      child: Text(
                        'не принято: ${m.sendError}',
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 11, color: Wms.warn),
                      ),
                    ),
                    if (onDiscard != null)
                      TextButton(
                        onPressed: onDiscard,
                        style: TextButton.styleFrom(
                            minimumSize: const Size(0, 28),
                            padding:
                                const EdgeInsets.symmetric(horizontal: 8),
                            visualDensity: VisualDensity.compact),
                        child: const Text('Убрать'),
                      ),
                  ],
                  if (!m.pending && mine && m.status != null) ...[
                    const SizedBox(width: 4),
                    _Ticks(status: m.status!),
                  ],
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// «10:42» — день уже назван разделителем, часы и минуты внутри дня.
  static String _when(DateTime? t) {
    if (t == null) return '';
    String two(int v) => v.toString().padLeft(2, '0');
    return '${two(t.hour)}:${two(t.minute)}';
  }
}

/// Цитата исходного сообщения внутри пузыря ответа.
class _Quote extends StatelessWidget {
  final String author;
  final String text;

  const _Quote({required this.author, required this.text});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.fromLTRB(8, 4, 8, 4),
      decoration: BoxDecoration(
        color: Wms.chipBg,
        borderRadius: BorderRadius.circular(6),
        border: Border(left: BorderSide(color: Wms.primary, width: 2)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(author,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w700,
                  color: Wms.primary)),
          if (text.trim().isNotEmpty)
            Text(
              text.trim(),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 12, color: Wms.text2),
            ),
        ],
      ),
    );
  }
}

/// ✓ — отправлено, ✓✓ — доставлено, ✓✓ цветом — прочитано (#37369).
class _Ticks extends StatelessWidget {
  final String status;

  const _Ticks({required this.status});

  @override
  Widget build(BuildContext context) {
    final seen = status == ChatMessageStatus.seen;
    final delivered =
        status == ChatMessageStatus.delivered || seen;
    final color = seen ? Wms.primary : Wms.muted;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(delivered ? Icons.done_all : Icons.done,
            size: 14, color: color),
      ],
    );
  }
}
