import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../data/chat_controller.dart';
import '../data/client_id.dart';
import '../data/task_repository.dart';
import '../data/unsent.dart';
import '../models/chat.dart';
import 'chat_screen.dart';
import 'theme.dart';
import 'widgets/ds.dart';
import 'widgets/photo_picker.dart';
import 'widgets/task_photo.dart';

/// Групповые чаты с телефона (#38158): «Новая группа» из списка чатов — два шага,
/// участники, затем имя и первое сообщение; «О группе» из меню переписки — состав,
/// а в своей группе ещё «Добавить участника» и «Выйти из группы». Здесь всё без
/// очереди, как «Без звука»: вызов ждём, без связи и при отказе причина остаётся на
/// экране вместе с введённым. Что можно в каком чате, решает сервер — вид чата и
/// ключ clientId в строке списка; клиент только рисует.

/// Строка-плитка в карточке [DsCard]: у карточки своя заливка, и ListTile без
/// своей прозрачной Material рисовал бы отклик нажатия под ней (Flutter об этом
/// предупреждает).
Widget _tileOnCard(Widget tile) =>
    Material(type: MaterialType.transparency, child: tile);

/// «4 участника», «5 участников» — подпись состава.
String chatMembersLine(int n) {
  final m = n % 100;
  if (m >= 11 && m <= 14) return '$n участников';
  return switch (n % 10) {
    1 => '$n участник',
    2 || 3 || 4 => '$n участника',
    _ => '$n участников',
  };
}

/// Выбор коллег, можно нескольких: коллеги из кэша и поиск на сервере — тот же
/// [ChatContactsController], что у нового диалога. Выбранные стоят чипами сверху и
/// переживают смену запроса: найти второго человека не значит забыть первого.
class ChatColleaguePicker extends StatefulWidget {
  /// Выбранные по userId — ими владеет экран: от них зависит его главная кнопка.
  final Map<int, ChatContact> selected;

  /// Кого не предлагать — тех, кто уже в группе.
  final Set<int> exclude;
  final VoidCallback onChanged;

  const ChatColleaguePicker(
      {super.key,
      required this.selected,
      required this.onChanged,
      this.exclude = const {}});

  @override
  State<ChatColleaguePicker> createState() => _ChatColleaguePickerState();
}

class _ChatColleaguePickerState extends State<ChatColleaguePicker> {
  ChatContactsController? _controller;
  final TextEditingController _query = TextEditingController();
  Timer? _debounce;

  @override
  void initState() {
    super.initState();
    final repo = context.read<TaskRepository>();
    final db = repo.localDb;
    if (db == null) return;
    _controller = ChatContactsController(db: db, api: repo.api);
    _controller!.load();
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _controller?.dispose();
    _query.dispose();
    super.dispose();
  }

  void _onQuery(String q) {
    _debounce?.cancel();
    _debounce = Timer(
        const Duration(milliseconds: 400), () => _controller?.search(q));
  }

  void _toggle(ChatContact c) {
    if (widget.selected.remove(c.userId) == null) {
      widget.selected[c.userId] = c;
    }
    widget.onChanged();
  }

  @override
  Widget build(BuildContext context) {
    final c = _controller;
    if (c == null) return const SizedBox.shrink();
    return AnimatedBuilder(
      animation: c,
      builder: (context, _) {
        final items = [
          for (final p in c.items)
            if (!widget.exclude.contains(p.userId)) p
        ];
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (widget.selected.isNotEmpty)
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Row(
                  children: [
                    for (final p in widget.selected.values)
                      Padding(
                        padding: const EdgeInsets.only(right: 6),
                        child: InputChip(
                          label: Text(p.name ?? 'Без имени'),
                          onDeleted: () => _toggle(p),
                        ),
                      ),
                  ],
                ),
              ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
              child: TextField(
                controller: _query,
                onChanged: _onQuery,
                decoration: InputDecoration(
                  hintText: 'Имя или логин',
                  prefixIcon: const Icon(Icons.search),
                  isDense: true,
                  border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12)),
                ),
              ),
            ),
            if (c.error != null)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Text(c.error!,
                    style: TextStyle(fontSize: 13, color: Wms.muted)),
              ),
            Expanded(
              child: c.loading && items.isEmpty
                  ? const Center(child: CircularProgressIndicator())
                  : items.isEmpty
                      ? Center(
                          child: Text(
                            c.error == null ? 'Никого не нашли' : '',
                            style: TextStyle(fontSize: 13, color: Wms.muted),
                          ),
                        )
                      : SingleChildScrollView(
                          child: DsCard(
                            margin: const EdgeInsets.fromLTRB(16, 4, 16, 16),
                            padding: const EdgeInsets.symmetric(
                                horizontal: 8, vertical: 4),
                            children: [
                              for (final p in items) ...[
                                _row(p),
                                if (p != items.last)
                                  const Divider(height: 1, thickness: 1),
                              ],
                            ],
                          ),
                        ),
            ),
          ],
        );
      },
    );
  }

  Widget _row(ChatContact p) => _tileOnCard(CheckboxListTile(
        contentPadding: const EdgeInsets.symmetric(horizontal: 8),
        value: widget.selected.containsKey(p.userId),
        onChanged: (_) => _toggle(p),
        secondary: CircleAvatar(
          backgroundColor: Wms.chipBg,
          child: Icon(Icons.person_outline, size: 20, color: Wms.primary),
        ),
        title: Text(p.name ?? 'Без имени',
            maxLines: 1, overflow: TextOverflow.ellipsis),
        subtitle: p.hint == null
            ? null
            : Text(p.hint!, maxLines: 1, overflow: TextOverflow.ellipsis),
      ));
}

/// «Новая группа»: шаг 1 — участники (от двух, себя выбирать не нужно), шаг 2 — имя
/// (необязательно) и первое сообщение, текст или фото. «Создать» ждёт ответа: экран
/// не закрывается, ввод не теряется, отказ и обрыв связи — причиной над кнопкой.
/// Ключ повтора выдан экрану один раз: «Создать» после потерянного ответа уходит с
/// тем же ключом, и второй группы сервер не заведёт. Успех — переписка новой группы
/// на месте этого экрана.
class ChatNewGroupScreen extends StatefulWidget {
  const ChatNewGroupScreen({super.key});

  @override
  State<ChatNewGroupScreen> createState() => _ChatNewGroupScreenState();
}

class _ChatNewGroupScreenState extends State<ChatNewGroupScreen> {
  final Map<int, ChatContact> _selected = {};
  final TextEditingController _name = TextEditingController();
  final TextEditingController _text = TextEditingController();
  final String _clientId = newClientId();
  String? _photo;

  /// Второй шаг — имя и первое сообщение.
  bool _compose = false;
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _name.dispose();
    _text.dispose();
    super.dispose();
  }

  bool get _canCreate =>
      !_busy && (_text.text.trim().isNotEmpty || _photo != null);

  void _back() {
    if (_busy) return;
    if (_compose) {
      setState(() {
        _compose = false;
        _error = null;
      });
    } else {
      Navigator.of(context).pop();
    }
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      // со второго шага «назад» — к выбору участников, а не из экрана
      canPop: !_compose && !_busy,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _back();
      },
      child: Scaffold(
        appBar: AppBar(leading: BackButton(onPressed: _back)),
        body: _compose ? _composeStep(context) : _membersStep(),
        bottomNavigationBar: _compose
            ? DsBottomActionBar(
                primaryLabel: _busy ? 'Создаём…' : 'Создать',
                onPrimary: _canCreate ? _create : null,
              )
            : DsBottomActionBar(
                primaryLabel: _selected.isEmpty
                    ? 'Далее'
                    : 'Далее · ${_selected.length}',
                onPrimary: _selected.length >= 2
                    ? () => setState(() => _compose = true)
                    : null,
              ),
      ),
    );
  }

  Widget _membersStep() => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const DsScreenTitle('Новая группа',
              subtitle: 'Выберите хотя бы двух коллег'),
          Expanded(
            child: ChatColleaguePicker(
              selected: _selected,
              onChanged: () => setState(() {}),
            ),
          ),
        ],
      );

  Widget _composeStep(BuildContext context) {
    final names = [for (final p in _selected.values) p.name ?? 'Без имени'];
    return ListView(
      padding: const EdgeInsets.only(bottom: 16),
      children: [
        DsScreenTitle('Новая группа',
            subtitle: 'Вы и ещё ${chatMembersLine(names.length)}'),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
          child: Text(names.join(', '),
              style: TextStyle(fontSize: 13, color: Wms.muted)),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
          child: TextField(
            controller: _name,
            enabled: !_busy,
            maxLength: 100,
            decoration: const InputDecoration(
              labelText: 'Название группы',
              hintText: 'Необязательно — иначе по именам участников',
              border: OutlineInputBorder(),
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
          child: TextField(
            controller: _text,
            enabled: !_busy,
            minLines: 3,
            maxLines: 6,
            maxLength: 4000,
            decoration: const InputDecoration(
              labelText: 'Первое сообщение',
              hintText: 'Текст, фото или и то и другое',
              border: OutlineInputBorder(),
              counterText: '',
            ),
            onChanged: (_) => setState(() {}),
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: _photo == null
              ? Align(
                  alignment: Alignment.centerLeft,
                  child: OutlinedButton.icon(
                    onPressed: _busy ? null : _pickPhoto,
                    icon: const Icon(Icons.add_a_photo_outlined),
                    label: const Text('Фото'),
                  ),
                )
              : Row(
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
                      child: Text('Фото уйдёт первым сообщением',
                          style: TextStyle(fontSize: 12, color: Wms.muted)),
                    ),
                    IconButton(
                      tooltip: 'Убрать фото',
                      icon: const Icon(Icons.close),
                      onPressed:
                          _busy ? null : () => setState(() => _photo = null),
                    ),
                  ],
                ),
        ),
        if (_error != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
            child: Text(_error!,
                style: TextStyle(fontSize: 13, color: Wms.danger)),
          ),
      ],
    );
  }

  Future<void> _pickPhoto() async {
    final source = await askPhotoSource(context);
    if (source == null || !mounted) return;
    await pickOnePhoto(context, source, (path) async {
      if (mounted) setState(() => _photo = path);
    });
  }

  Future<void> _create() async {
    final chats = context.read<ChatListController>();
    final nav = Navigator.of(context);
    final messenger = ScaffoldMessenger.of(context);
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final id = await chats.createGroup(
          clientId: _clientId,
          userIds: [for (final p in _selected.values) p.userId],
          name: _name.text.trim(),
          text: _text.text.trim(),
          photoPath: _photo);
      if (!mounted) return;
      if (id == null) {
        nav.pop();
        messenger.showSnackBar(const SnackBar(
            content: Text('Группа создана — появится в списке при '
                'синхронизации')));
        return;
      }
      nav.pushReplacement(
          MaterialPageRoute(builder: (_) => ChatScreen(chatId: id)));
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = isNetworkFailure(e)
            ? 'Нет связи — группа создаётся только при связи. Введённое '
                'останется здесь, нажмите «Создать», когда связь появится'
            : 'Не удалось создать группу: ${failureReason(e)}';
      });
    }
  }
}

/// «Добавить участника» в свою группу: тот же выбор коллег, кроме тех, кто уже в
/// группе, можно нескольких. Возвращает выбранных — добавляет их «О группе».
class ChatAddMembersScreen extends StatefulWidget {
  final Set<int> members;

  const ChatAddMembersScreen({super.key, required this.members});

  @override
  State<ChatAddMembersScreen> createState() => _ChatAddMembersScreenState();
}

class _ChatAddMembersScreenState extends State<ChatAddMembersScreen> {
  final Map<int, ChatContact> _selected = {};

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(leading: const BackButton()),
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const DsScreenTitle('Добавить участника',
              subtitle: 'Коллеги, которых ещё нет в группе'),
          Expanded(
            child: ChatColleaguePicker(
              selected: _selected,
              exclude: widget.members,
              onChanged: () => setState(() {}),
            ),
          ),
        ],
      ),
      bottomNavigationBar: DsBottomActionBar(
        primaryLabel:
            _selected.isEmpty ? 'Добавить' : 'Добавить · ${_selected.length}',
        onPrimary: _selected.isEmpty
            ? null
            : () => Navigator.of(context).pop(_selected.values.toList()),
      ),
    );
  }
}

/// «О группе»: имя, число и список участников (имя и подсказка «кто это»), с
/// сервера при каждом открытии. В своей группе — созданной с телефона — ещё
/// «Добавить участника» и «Выйти из группы»; в группе из веба и в чате-событии
/// только список: составом там управляет офис. Последнему участнику выходить
/// некуда — кнопки нет. Выход закрывает экран с true: переписка забывает чат.
class ChatGroupInfoScreen extends StatefulWidget {
  final ChatSummary chat;

  const ChatGroupInfoScreen({super.key, required this.chat});

  @override
  State<ChatGroupInfoScreen> createState() => _ChatGroupInfoScreenState();
}

class _ChatGroupInfoScreenState extends State<ChatGroupInfoScreen> {
  late final ChatMembersController _c = ChatMembersController(
      api: context.read<TaskRepository>().api, chatId: widget.chat.id);
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _c.load();
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _c,
      builder: (context, _) {
        final own = widget.chat.ownGroup && _c.loaded;
        return Scaffold(
          appBar: AppBar(
            leading: const BackButton(),
            actions: [
              if (_busy || _c.loading)
                const Padding(
                  padding: EdgeInsets.symmetric(horizontal: 16),
                  child: Center(
                    child: SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2)),
                  ),
                ),
            ],
          ),
          body: RefreshIndicator(
            onRefresh: _c.load,
            child: ListView(
              physics: const AlwaysScrollableScrollPhysics(),
              children: [
                DsScreenTitle(widget.chat.name ?? 'Группа',
                    subtitle: _c.loaded
                        ? chatMembersLine(_c.members.length)
                        : 'О группе'),
                if (_c.error != null && !_c.loaded) _offline(),
                if (_c.loaded)
                  DsCard(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                    children: [
                      for (final m in _c.members) ...[
                        _tileOnCard(ListTile(
                          leading: CircleAvatar(
                            backgroundColor: Wms.chipBg,
                            child: Icon(Icons.person_outline,
                                size: 20, color: Wms.primary),
                          ),
                          title: Text(m.name ?? 'Без имени',
                              maxLines: 1, overflow: TextOverflow.ellipsis),
                          subtitle: m.hint == null
                              ? null
                              : Text(m.hint!,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis),
                        )),
                        if (m != _c.members.last)
                          const Divider(height: 1, thickness: 1),
                      ],
                    ],
                  ),
                if (own)
                  DsCard(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                    children: [
                      _tileOnCard(ListTile(
                        leading:
                            Icon(Icons.person_add_outlined, color: Wms.primary),
                        title: const Text('Добавить участника'),
                        enabled: !_busy,
                        onTap: _add,
                      )),
                      if (_c.members.length > 1) ...[
                        const Divider(height: 1, thickness: 1),
                        _tileOnCard(ListTile(
                          leading: Icon(Icons.logout, color: Wms.danger),
                          title: Text('Выйти из группы',
                              style: TextStyle(color: Wms.danger)),
                          enabled: !_busy,
                          onTap: _leave,
                        )),
                      ],
                    ],
                  ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _offline() => Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(_c.error!, style: TextStyle(fontSize: 14, color: Wms.muted)),
            const SizedBox(height: 8),
            OutlinedButton.icon(
              onPressed: _c.loading ? null : _c.load,
              icon: const Icon(Icons.refresh),
              label: const Text('Повторить'),
            ),
          ],
        ),
      );

  Future<void> _add() async {
    final picked = await Navigator.of(context).push<List<ChatContact>>(
        MaterialPageRoute(
            builder: (_) => ChatAddMembersScreen(
                members: {for (final m in _c.members) m.userId})));
    if (picked == null || picked.isEmpty || !mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    final chats = context.read<ChatListController>();
    setState(() => _busy = true);
    final refusals = await _c.add(picked);
    if (!mounted) return;
    setState(() => _busy = false);
    // число участников в строке списка — с сервера
    unawaited(chats.refresh());
    if (refusals.isNotEmpty) {
      messenger.showSnackBar(
          SnackBar(content: Text('Не добавлены: ${refusals.join('; ')}')));
    }
  }

  Future<void> _leave() async {
    final yes = await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: const Text('Выйти из группы?'),
            content: const Text('История останется у остальных; вернуться '
                'сможет тот, кто вас снова добавит.'),
            actions: [
              TextButton(
                  onPressed: () => Navigator.of(ctx).pop(false),
                  child: const Text('Остаться')),
              TextButton(
                  onPressed: () => Navigator.of(ctx).pop(true),
                  child: const Text('Выйти')),
            ],
          ),
        ) ??
        false;
    if (!yes || !mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    final nav = Navigator.of(context);
    setState(() => _busy = true);
    try {
      await _c.leave();
      if (mounted) nav.pop(true);
    } catch (e) {
      if (!mounted) return;
      setState(() => _busy = false);
      messenger.showSnackBar(SnackBar(
          content: Text(isNetworkFailure(e)
              ? 'Нет связи — выйти можно только при связи'
              : 'Не удалось выйти: ${failureReason(e)}')));
    }
  }
}
