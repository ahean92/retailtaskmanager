import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../data/comment_controller.dart';
import '../../data/task_repository.dart';
import '../../data/unsent.dart';
import '../../models/comment.dart';
import '../theme.dart';
import 'photo_picker.dart';
import 'task_photo.dart';

/// Лента комментариев задачи и поле ввода (#36844) — секция карточки задачи.
///
/// Лента по задаче, а не мессенджер: без редактирования, без удаления чужого, без
/// реакций. Сообщение пишут там же, где заполняют бланк, — часто без связи: оно встаёт
/// в ленту сразу с часиками у времени и уезжает при связи (TaskCommentsController).
/// Показанное — прочитано: отметка ставится на последнее серверное сообщение, и бейджи
/// на карточках гаснут в том же кадре (TaskRepository.reloadLocal).
class TaskCommentsSection extends StatefulWidget {
  final String taskId;

  /// Позвать один раз, когда лента загрузилась (#37125). Карточка, открытая из
  /// уведомления о комментарии, подкручивается к переписке — а до загрузки крутить
  /// некуда: под секцией пусто, и список ещё не длиннее экрана.
  final VoidCallback? onLoaded;

  const TaskCommentsSection(
      {super.key, required this.taskId, this.onLoaded});

  @override
  State<TaskCommentsSection> createState() => _TaskCommentsSectionState();
}

class _TaskCommentsSectionState extends State<TaskCommentsSection>
    with AutomaticKeepAliveClientMixin {
  /// Карточка — ленивый список: ушедшая за край секция разбирается вместе со своим
  /// состоянием, и набранное сообщение пропадало от одной прокрутки. Секция с
  /// черновиком (текст или снимок) держится живой; пустая — разбирается как прежде.
  @override
  bool get wantKeepAlive => _text.text.isNotEmpty || _photo != null;

  /// null — базы нет (сессия умерла под открытой карточкой): секция рисует пустое
  /// место, а не роняет экран, которому и так осталось жить один кадр.
  TaskCommentsController? _controller;
  TaskCommentsController get _c => _controller!;
  final TextEditingController _text = TextEditingController();

  /// Снимок, выбранный к следующему сообщению, — показан над полем ввода, пока не
  /// отправлен или не убран.
  String? _photo;
  bool _sending = false;

  /// Сколько серверных сообщений было на экране при последней отметке прочтения —
  /// отметка ставится, только когда их стало больше, а не на каждую перерисовку.
  int _markedCount = -1;

  /// О загрузке говорим один раз: дальше лента живёт своей жизнью, и подкручивать
  /// экран под руками у человека нельзя.
  bool _announced = false;

  /// Репозиторий, на который подписана секция: в dispose context.read уже нельзя.
  TaskRepository? _repo;

  @override
  void initState() {
    super.initState();
    final repo = context.read<TaskRepository>();
    final db = repo.localDb;
    if (db == null) return;
    final c = TaskCommentsController(
        db: db, api: repo.api, taskId: widget.taskId);
    _controller = c;
    c.addListener(_onChanged);
    c.load();
    _repo = repo..addListener(_onRepoChanged);
  }

  @override
  void dispose() {
    _repo?.removeListener(_onRepoChanged);
    _controller?.removeListener(_onChanged);
    _controller?.dispose();
    _text.dispose();
    super.dispose();
  }

  void _onChanged() {
    if (!mounted) return;
    setState(() {});
    if (!_c.loading && !_announced) {
      _announced = true;
      widget.onLoaded?.call();
    }
    final shown = _c.items.where((c) => !c.pending).length;
    if (_c.loading || shown == _markedCount) return;
    _markedCount = shown;
    final repo = context.read<TaskRepository>();
    // база могла закрыться под отметкой (выход из аккаунта): бейджи перечитает вход
    _c.markRead().then((_) => repo.reloadLocal()).catchError((_) {});
  }

  /// Очередь ленты дожимает и фоновый дренаж (связь вернулась, автоповтор), а он —
  /// другой контроллер: без догонки пузырь держал бы часики, а баннер — «Офлайн»
  /// до повторного открытия карточки. Репозиторий перечитывается после каждого
  /// дренажа — пока лента отстала, его перемена и есть повод догнать.
  void _onRepoChanged() {
    final c = _controller;
    if (c != null && c.behind) unawaited(c.catchUp());
  }

  /// Черновик появился или ушёл — держать секцию живой или отпустить.
  void _draftChanged() {
    setState(() {});
    updateKeepAlive();
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    if (_controller == null) return const SizedBox.shrink();
    final items = _c.items;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Text('Комментарии',
                style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(width: 8),
            if (items.isNotEmpty)
              Text('${items.length}',
                  style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w700,
                      color: Wms.primary)),
            const Spacer(),
            if (_c.syncing)
              const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2)),
          ],
        ),
        const SizedBox(height: 8),
        if (_c.loading && items.isEmpty)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 12),
            child: Center(child: CircularProgressIndicator()),
          )
        else if (items.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 6),
            child: Text(_c.error ?? 'Сообщений пока нет — напишите первым',
                style: TextStyle(fontSize: 13, color: Wms.muted)),
          )
        else
          for (final c in items)
            _Bubble(
              comment: c,
              controller: _c,
              onDiscard: c.pending && c.sendError != null && c.clientId != null
                  ? () => _discard(c.clientId!)
                  : null,
            ),
        if (!_c.online)
          Padding(
            padding: const EdgeInsets.only(top: 6),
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
        const SizedBox(height: 10),
        _composer(context),
      ],
    );
  }

  bool get _canSend =>
      !_sending && (_text.text.trim().isNotEmpty || _photo != null);

  Widget _composer(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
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
                      style: TextStyle(fontSize: 12, color: Wms.muted)),
                ),
                IconButton(
                  tooltip: 'Убрать фото',
                  icon: const Icon(Icons.close),
                  onPressed: _sending
                      ? null
                      : () {
                          _photo = null;
                          _draftChanged();
                        },
                ),
              ],
            ),
          ),
        Row(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            IconButton(
              tooltip: 'Фото',
              icon: Icon(Icons.add_a_photo_outlined, color: Wms.primary),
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
                onChanged: (_) => _draftChanged(),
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
    );
  }

  /// Камера или галерея — тот же выбор, что у фото к пункту бланка (FillScreen):
  /// снимок «с места» делают камерой, а «вот что было утром» берут из галереи.
  Future<void> _pickPhoto() async {
    final source = await askPhotoSource(context);
    if (source == null || !mounted) return;
    await pickOnePhoto(context, source, (path) async {
      if (!mounted) return;
      _photo = path;
      _draftChanged();
    });
  }

  Future<void> _send() async {
    final repo = context.read<TaskRepository>();
    final messenger = ScaffoldMessenger.of(context);
    setState(() => _sending = true);
    try {
      await _c.send(_text.text, photoPath: _photo);
      // сообщение уже в очереди; ушла ли секция за это время — дело только поля
      // ввода, а не «не удалось сохранить»
      if (mounted) {
        _text.clear();
        _photo = null;
        _draftChanged();
      }
      // счётчик на карточке — в том же кадре, что и пузырь в ленте
      await repo.reloadLocal();
      if (!repo.online) {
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
    final repo = context.read<TaskRepository>();
    await _c.discard(clientId);
    await repo.reloadLocal();
  }
}

/// Одно сообщение: свои справа на подложке выделения, чужие слева на карточке;
/// автор и время, текст, вложения, у неотправленного — часики, у отвергнутого —
/// причина.
class _Bubble extends StatelessWidget {
  final TaskComment comment;
  final TaskCommentsController controller;
  final VoidCallback? onDiscard;
  const _Bubble(
      {required this.comment, required this.controller, this.onDiscard});

  @override
  Widget build(BuildContext context) {
    final c = comment;
    final mine = c.mine;
    final failed = c.sendError != null;
    // Строку без автора кладёт сама система — шаг приёмки («Сдано на приёмку»,
    // «Возвращено на доработку: …», #37158), зеркало отчёта о выполнении: подписывать
    // её «Без имени» значит выдать системное сообщение за чьё-то безымянное
    final who = mine ? 'Вы' : c.author;
    return Align(
      alignment: mine ? Alignment.centerRight : Alignment.centerLeft,
      child: Container(
        constraints: BoxConstraints(
            maxWidth: MediaQuery.of(context).size.width * 0.82),
        margin: const EdgeInsets.symmetric(vertical: 4),
        padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
        decoration: BoxDecoration(
          color: mine ? Wms.active : Wms.card,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: failed ? Wms.warn : Wms.line),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (who == null)
                  Icon(Icons.info_outline, size: 13, color: Wms.muted)
                else
                  Flexible(
                    child: Text(
                      who,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                          color: mine ? Wms.primaryDark : Wms.primary),
                    ),
                  ),
                const SizedBox(width: 8),
                Text(_when(c.when),
                    style: TextStyle(fontSize: 11, color: Wms.muted)),
                // ещё не на сервере — часики у времени, как в чате; отказ
                // сервера — словами внизу: без причины застрявшее не объяснить
                if (c.pending && !failed) ...[
                  const SizedBox(width: 4),
                  Icon(Icons.schedule,
                      size: 14,
                      color: Wms.muted,
                      semanticLabel: 'Не отправлено'),
                ],
              ],
            ),
            if ((c.text ?? '').trim().isNotEmpty) ...[
              const SizedBox(height: 4),
              Text(c.text!.trim(), style: const TextStyle(fontSize: 14)),
            ],
            if (c.photoPath != null) ...[
              const SizedBox(height: 6),
              TaskPhotoThumb(
                  key: ValueKey('local:${c.photoPath}'),
                  loader: localPhoto(File(c.photoPath!))),
            ],
            for (final f in c.files) ...[
              const SizedBox(height: 6),
              if (f.image)
                TaskPhotoThumb(
                    key: ValueKey('file:${f.id}'),
                    loader: ({required thumb}) =>
                        controller.photoFile(f.id, thumb: thumb),
                    onBroken: () => unawaited(controller.evictPhoto(f.id)))
              else
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.attach_file, size: 14, color: Wms.muted),
                    const SizedBox(width: 4),
                    Flexible(
                      child: Text(f.name ?? 'файл',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: 12, color: Wms.muted)),
                    ),
                  ],
                ),
            ],
            if (failed) ...[
              const SizedBox(height: 4),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.error_outline, size: 13, color: Wms.warn),
                  const SizedBox(width: 4),
                  Flexible(
                    child: Text(
                      'не принято: ${c.sendError}',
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
                          padding: const EdgeInsets.symmetric(horizontal: 8),
                          visualDensity: VisualDensity.compact),
                      child: const Text('Убрать'),
                    ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }

  /// «сегодня 10:42», «вчера 18:05», «12.07 09:30» — как в ленте уведомлений.
  static String _when(DateTime? t) {
    if (t == null) return '';
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final day = DateTime(t.year, t.month, t.day);
    String two(int v) => v.toString().padLeft(2, '0');
    final hm = '${two(t.hour)}:${two(t.minute)}';
    if (day == today) return 'сегодня $hm';
    if (day == today.subtract(const Duration(days: 1))) return 'вчера $hm';
    return '${two(t.day)}.${two(t.month)} $hm';
  }
}
