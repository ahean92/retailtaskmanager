import 'dart:async';

import 'package:flutter/material.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:provider/provider.dart';

import '../data/account_controller.dart';
import '../data/home_controller.dart';
import '../data/location_controller.dart';
import '../data/session.dart';
import '../data/task_repository.dart';
import 'theme.dart';
import 'unsent_screen.dart';
import 'widgets/ds.dart';
import 'widgets/exit_confirm_dialog.dart';
import 'widgets/theme_picker.dart';

/// Профиль — вкладка нижней панели (#37411, п. 12): учётная запись, «Не
/// отправлено», текущий объект, оформление, подключение и выход. Прежнее меню
/// аккаунта в шапке главной уходит: выход со смены теперь отсюда, а не из
/// иконки, у которой перед этим стояло ещё три таких же.
///
/// Под именем — логин и роли на объектах (apiCurrentUser.roles): кем человек здесь
/// работает. Адрес сервера — целиком, версия приложения — с номером сборки: по ним
/// поддержка понимает, что за телефон и к какому серверу он подключён.
class ProfileScreen extends StatelessWidget {
  const ProfileScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final account = context.watch<AccountController>();
    final repo = context.watch<TaskRepository>();
    // роли в сессии обновляет синхронизация (HomeController.refreshCatalog) — по её
    // сигналу карточка и перерисовывается
    context.watch<HomeController>();
    final session = account.session;

    return Scaffold(
      body: SafeArea(
        bottom: false,
        child: ListView(
          padding: const EdgeInsets.only(top: 8),
          children: [
            const DsScreenTitle('Профиль'),
            _UserCard(session: session),
            DsCard(children: [
              _Row(
                icon: Icons.cloud_upload_outlined,
                title: 'Не отправлено',
                trailing: repo.pendingCount > 0
                    ? DsChip('${repo.pendingCount}', tone: DsTone.danger, compact: true)
                    : DsChip('0', compact: true),
                onTap: () => Navigator.of(context).push(
                    MaterialPageRoute(builder: (_) => const UnsentScreen())),
              ),
              if (session.geoRequired)
                _Row(
                  icon: Icons.storefront_outlined,
                  title: 'Текущий объект',
                  trailing: Flexible(
                    child: Text(
                      context.watch<LocationController>().place.object?.name ??
                          'не определён',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 13, color: Wms.text2),
                    ),
                  ),
                ),
            ]),
            _ThemeSection(),
            DsCard(children: [
              _Row(
                icon: repo.online
                    ? Icons.cloud_done_outlined
                    : Icons.cloud_off,
                title: 'Подключение',
                // адрес целиком, переносом, а не многоточием: обрезался он как раз на
                // порте и пути — тем, чем стенды и отличаются
                subtitle: account.settings.baseUrl,
                iconColor: repo.online ? Wms.done : Wms.danger,
                trailing: Text(
                  repo.online
                      ? 'Сервер отвечает'
                      : repo.serverDown
                          ? 'Сервер недоступен'
                          : 'Нет связи с сервером',
                  style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: repo.online ? Wms.done : Wms.danger),
                ),
              ),
              const Divider(height: 1, thickness: 1),
              const _Row(
                icon: Icons.info_outline,
                title: 'Версия приложения',
                trailing: _AppVersion(),
              ),
            ]),
            _ExitSection(account: account),
            const SizedBox(height: 24),
          ],
        ),
      ),
    );
  }
}

/// Карточка «кто работает»: аватар-инициалы, имя, под ним логин — по нему
/// отличают двух полных тёзок, и поддержка просит именно его, — и роли на объектах,
/// строка на роль («Директор · Магазин 12»). Нет ролей — нет и строк.
class _UserCard extends StatelessWidget {
  final Session session;
  const _UserCard({required this.session});

  @override
  Widget build(BuildContext context) {
    final name =
        session.name.isNotEmpty ? session.name : session.login;
    return DsCard(children: [
      Row(
        children: [
          DsAvatar(name, size: 56),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(name,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                        fontSize: 17,
                        fontWeight: FontWeight.w600,
                        color: Wms.text)),
                if (session.login.isNotEmpty && session.login != name)
                  Text(session.login,
                      style: TextStyle(fontSize: 13, color: Wms.muted)),
                if (session.roles.isNotEmpty) ...[
                  const SizedBox(height: 4),
                  Text(session.roles,
                      style: TextStyle(fontSize: 13, color: Wms.text2)),
                ],
              ],
            ),
          ),
        ],
      ),
    ]);
  }
}

/// Оформление: сегмент «Система / Светлая / Тёмная» с пояснением. Применяется
/// сразу, без «Сохранить»: тему выбирают глазами, глядя на результат.
class _ThemeSection extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    return DsCard(children: [
      Text('Оформление',
          style: TextStyle(
              fontSize: 13, fontWeight: FontWeight.w500, color: Wms.text2)),
      const SizedBox(height: 10),
      const ThemePicker(),
    ]);
  }
}

/// Два выхода из учётной записи — как в прежнем меню аккаунта: обычный ничего
/// не трогает, второй стирает работу, и потому это отдельная строка со своим
/// вопросом, а не галочка в первом.
class _ExitSection extends StatelessWidget {
  final AccountController account;
  const _ExitSection({required this.account});

  @override
  Widget build(BuildContext context) {
    return DsCard(children: [
      _Row(
        icon: Icons.logout,
        title: 'Выйти',
        onTap: () => _leave(context, wipe: false),
      ),
      const Divider(height: 1, thickness: 1),
      _Row(
        icon: Icons.delete_forever_outlined,
        title: 'Выйти и удалить данные',
        iconColor: Wms.danger,
        titleColor: Wms.danger,
        onTap: () => _leave(context, wipe: true),
      ),
    ]);
  }

  /// Спросить, затем выйти. Сколько изменений не отправлено — узнать до вопроса:
  /// ради них человек и решает, синхронизироваться ли сначала.
  Future<void> _leave(BuildContext context, {required bool wipe}) async {
    final unsent = await account.unsentChanges();
    if (!context.mounted) return;
    // Экраны уходящего закрываются, пока его база ещё открыта: карточка или
    // недозаполненный бланк над закрытой базой — контроллер без данных. До
    // диалога, а не после подтверждения: подтверждённый диалог стоит до конца
    // выхода (ExitConfirmDialog), и popUntil позже сносил бы и его.
    Navigator.of(context).popUntil((r) => r.isFirst);
    await showDialog<void>(
      context: context,
      builder: (context) => ExitConfirmDialog(
        title: wipe ? 'Выйти и удалить данные?' : 'Выйти из учётной записи?',
        content: wipe ? _wipeWarning(unsent) : plainExitWarning(unsent),
        confirmLabel: wipe ? 'Удалить и выйти' : 'Выйти',
        confirmColor: wipe ? Wms.warn : null,
        onConfirm: wipe ? account.signOutAndWipe : account.signOut,
      ),
    );
  }

  Widget _wipeWarning(int unsent) => Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('С устройства будут удалены задачи, заполненные формы, '
              'фотографии и сохранённый пароль — всё, что хранится '
              'для «${account.session.name}». Данные других пользователей '
              'этого телефона останутся на месте.'),
          if (unsent > 0) ...[
            const SizedBox(height: 12),
            Text(
              'Не отправлено изменений: $unsent. Они будут потеряны — '
              'сервер их не получит.',
              style: TextStyle(color: Wms.warn, fontWeight: FontWeight.w600),
            ),
          ],
        ],
      );
}

/// Строка профиля: иконка, название, под ним пояснение, справа значение или
/// счётчик. Касание — не меньше 44.
class _Row extends StatelessWidget {
  final IconData icon;
  final String title;

  /// Под названием, мелко и целиком — переносом, без многоточия.
  final String? subtitle;
  final Color? iconColor;
  final Color? titleColor;
  final Widget? trailing;
  final VoidCallback? onTap;

  const _Row({
    required this.icon,
    required this.title,
    this.subtitle,
    this.iconColor,
    this.titleColor,
    this.trailing,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final row = Padding(
      padding: const EdgeInsets.symmetric(vertical: 12),
      child: Row(
        children: [
          Icon(icon, size: 20, color: iconColor ?? Wms.text2),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title,
                    style: TextStyle(
                        fontSize: 15,
                        fontWeight:
                            onTap != null ? FontWeight.w600 : FontWeight.w400,
                        color: titleColor ?? Wms.text)),
                if (subtitle != null)
                  Text(subtitle!,
                      style: TextStyle(fontSize: 12, color: Wms.muted)),
              ],
            ),
          ),
          if (trailing != null) const SizedBox(width: 8),
          if (trailing != null) trailing!,
          if (onTap != null)
            Icon(Icons.chevron_right, size: 18, color: Wms.muted),
        ],
      ),
    );
    if (onTap == null) return row;
    return InkWell(onTap: onTap, borderRadius: BorderRadius.circular(8), child: row);
  }
}

/// Версия приложения с номером сборки — «1.0.4 (6)»: сборки одной версии в поле
/// бывают разными, и поддержке нужна именно сборка. Читается один раз; не
/// прочиталась — строка пустая, профиль от этого не ломается.
class _AppVersion extends StatefulWidget {
  const _AppVersion();

  @override
  State<_AppVersion> createState() => _AppVersionState();
}

class _AppVersionState extends State<_AppVersion> {
  String _text = '';

  @override
  void initState() {
    super.initState();
    PackageInfo.fromPlatform().then((i) {
      if (!mounted) return;
      setState(() => _text =
          i.buildNumber.isEmpty ? i.version : '${i.version} (${i.buildNumber})');
    }, onError: (Object _) {});
  }

  @override
  Widget build(BuildContext context) =>
      Text(_text, style: TextStyle(fontSize: 13, color: Wms.text2));
}
