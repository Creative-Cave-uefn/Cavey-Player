part of 'mobile_home.dart';

// Центр аккаунта — действия; настройки — отдельная иерархия страниц.
// Ни одна страница настроек не подписана на позицию плеера.

enum _AccountDestination { profile, settings, releases, company, downloads, wrapped }

class _AccountSheet extends StatelessWidget {
  const _AccountSheet({required this.services});
  final MobileServices services;

  @override
  Widget build(BuildContext context) {
    final s = services;
    final email = s.library.me ?? s.accounts.primary?.email ?? '';
    void choose(_AccountDestination value) => Navigator.of(context).pop(value);
    return SafeArea(
      top: false,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.78),
        child: SingleChildScrollView(
          padding: const EdgeInsets.only(bottom: 16),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 16, 16),
              child: Row(children: [
                ClipOval(
                  child: email.isEmpty
                      ? const SizedBox(width: 56, height: 56, child: Icon(Icons.person_rounded, size: 36))
                      : MobileAvatar(services: s, email: email, size: 56),
                ),
                const SizedBox(width: 14),
                Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(email.isEmpty ? 'Мой профиль' : s.library.nameOf(email),
                      maxLines: 1, overflow: TextOverflow.ellipsis, style: display(22, weight: FontWeight.w700)),
                  Text(email, maxLines: 1, overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 13, color: C.muted)),
                ])),
                const SizedBox(width: 8),
                KitRoundButton(icon: Icons.close_rounded, tooltip: 'Закрыть', onTap: () => Navigator.of(context).pop()),
              ]),
            ),
            KitGroup(glass: true, children: [
              KitRow(title: 'Моя страница', leading: const _SettingsIcon(Icons.person_rounded),
                  onTap: () => choose(_AccountDestination.profile)),
              AnimatedBuilder(
                animation: s.updater,
                builder: (_, __) => KitRow(
                  title: 'Настройки',
                  leading: const _SettingsIcon(Icons.settings_rounded, accent: true),
                  subtitle: s.updater.available == null ? null : 'Доступно обновление',
                  onTap: () => choose(_AccountDestination.settings),
                ),
              ),
            ]),
            const KitSection('Быстрый доступ'),
            KitGroup(glass: true, children: [
              KitRow(title: 'Новинки', leading: const _SettingsIcon(Icons.new_releases_outlined),
                  onTap: () => choose(_AccountDestination.releases)),
              AnimatedBuilder(
                animation: s.social,
                builder: (_, __) => KitRow(
                  title: 'Компания',
                  leading: const _SettingsIcon(Icons.groups_rounded),
                  value: s.social.notices.isEmpty ? null : '${s.social.notices.length}',
                  onTap: () => choose(_AccountDestination.company),
                ),
              ),
              KitRow(title: 'Скачано', leading: const _SettingsIcon(Icons.download_done_rounded),
                  onTap: () => choose(_AccountDestination.downloads)),
              KitRow(title: 'Итоги года', leading: const _SettingsIcon(Icons.bar_chart_rounded),
                  onTap: () => choose(_AccountDestination.wrapped)),
            ]),
          ]),
        ),
      ),
    );
  }
}

/// Icons follow the library rows: quiet glass, accent reserved for meaning.
class _SettingsIcon extends StatelessWidget {
  const _SettingsIcon(this.icon, {this.accent = false});
  final IconData icon;
  final bool accent;

  @override
  Widget build(BuildContext context) => SizedBox(
    width: 30,
    height: 30,
    child: Icon(icon, size: 23, color: accent ? C.accent : C.muted),
  );
}

class _SettingsScaffold extends StatefulWidget {
  const _SettingsScaffold({required this.services, required this.title, required this.children});
  final MobileServices services;
  final String title;
  final List<Widget> children;

  @override
  State<_SettingsScaffold> createState() => _SettingsScaffoldState();
}

class _SettingsScaffoldState extends State<_SettingsScaffold> {
  @override
  void initState() {
    super.initState();
    MobileAmbient.setOpaqueSettings(true);
  }

  @override
  void dispose() {
    MobileAmbient.setOpaqueSettings(false);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => KitPage(
    services: widget.services,
    title: widget.title,
    showMiniPlayer: false,
    // Use the existing native backdrop, already paused by the settings guard.
    // The fallback is the regular Cavey base color, never another ambient engine.
    backgroundColor: MobileAmbient.native ? C.bg.withValues(alpha: 0.72) : C.bg,
    slivers: [
      SliverList.list(children: widget.children),
    ],
  );
}

class _MobileSettingsPage extends StatefulWidget {
  const _MobileSettingsPage({required this.services, required this.hotbarCount, required this.onOpenHotbar});
  final MobileServices services;
  final int Function() hotbarCount;
  final Future<void> Function() onOpenHotbar;

  @override
  State<_MobileSettingsPage> createState() => _MobileSettingsPageState();
}

class _MobileSettingsPageState extends State<_MobileSettingsPage> {
  MobileServices get s => widget.services;

  Future<void> _open(Widget page) async {
    await Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => page));
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) => _SettingsScaffold(
    services: s,
    title: 'Настройки',
    children: [
      const KitSection('Персонализация'),
      KitGroup(glass: true, children: [
        KitRow(
          title: 'Плеер', leading: const _SettingsIcon(Icons.wallpaper_rounded),
          subtitle: playerCoverMode.value == 'full' ? 'Обложка во всю ширину' : 'Квадратная обложка',
          onTap: () => _open(PlayerLookPage(services: s)),
        ),
        KitRow(
          title: 'Панель вкладок', leading: const _SettingsIcon(Icons.view_week_rounded),
          value: '${widget.hotbarCount()} из 4',
          onTap: () async {
            await widget.onOpenHotbar();
            if (mounted) setState(() {});
          },
        ),
      ]),
      const KitSection('Воспроизведение'),
      KitGroup(glass: true, children: [
        AnimatedBuilder(
          animation: s.sleepTimer,
          builder: (_, __) => KitRow(
            title: 'Таймер сна',
            leading: const _SettingsIcon(Icons.bedtime_outlined),
            value: s.sleepTimer.active ? 'Активен' : 'Выкл.',
            onTap: () => _open(_SleepTimerPage(services: s)),
          ),
        ),
      ]),
      const KitSection('Данные и память'),
      KitGroup(glass: true, children: [
        AnimatedBuilder(
          animation: s.cache,
          builder: (_, __) => KitRow(
            title: 'Хранилище и кэш', leading: const _SettingsIcon(Icons.storage_rounded),
            value: formatBytes(s.cache.sizeBytes),
            onTap: () => _open(_StorageSettings(services: s)),
          ),
        ),
        KitRow(
          title: 'Автозагрузка любимого', leading: const _SettingsIcon(Icons.download_rounded),
          value: s.settings.viewOf('mobile.autoLiked', '0') == '1' ? 'Вкл.' : 'Выкл.',
          onTap: () => _open(_DownloadSettings(services: s)),
        ),
      ]),
      const KitSection('Приватность'),
      KitGroup(glass: true, children: [
        AnimatedBuilder(
          animation: s.social,
          builder: (_, __) => KitRow(
            title: 'Видимость прослушивания',
            leading: const _SettingsIcon(Icons.privacy_tip_outlined),
            value: s.social.hideNow ? 'Скрыто' : 'Видно',
            onTap: () => _open(_PrivacySettings(services: s)),
          ),
        ),
      ]),
      const KitSection('Приложение'),
      KitGroup(glass: true, children: [
        KitRow(
          title: 'Аккаунт', leading: const _SettingsIcon(Icons.account_circle_outlined),
          onTap: () => _open(_AccountSettings(services: s)),
        ),
        AnimatedBuilder(
          animation: s.updater,
          builder: (_, __) => KitRow(
            title: 'Обновления и версия', leading: const _SettingsIcon(Icons.system_update_rounded),
            subtitle: s.updater.available == null ? (kAppVersion.isEmpty ? 'dev' : kAppVersion) : 'Доступна ${s.updater.available!.version}',
            onTap: () => _open(_UpdateSettings(services: s)),
          ),
        ),
      ]),
    ],
  );
}

class _StorageSettings extends StatelessWidget {
  const _StorageSettings({required this.services});
  final MobileServices services;

  @override
  Widget build(BuildContext context) => _SettingsScaffold(
    services: services,
    title: 'Хранилище и кэш',
    children: [
      Padding(padding: const EdgeInsets.symmetric(horizontal: 16), child: StorageCard(services: services)),
    ],
  );
}

class _DownloadSettings extends StatefulWidget {
  const _DownloadSettings({required this.services});
  final MobileServices services;

  @override
  State<_DownloadSettings> createState() => _DownloadSettingsState();
}

class _DownloadSettingsState extends State<_DownloadSettings> {
  bool _saving = false;

  Future<void> _set(bool on) async {
    if (_saving) return;
    final s = widget.services;
    final previous = s.settings.viewOf('mobile.autoLiked', '0');
    setState(() {
      _saving = true;
      s.settings.view['mobile.autoLiked'] = on ? '1' : '0';
    });
    try {
      await s.library.saveSettings();
    } catch (e) {
      s.settings.view['mobile.autoLiked'] = previous;
      if (mounted) toast(context, 'Не удалось сохранить настройку: $e');
      if (mounted) setState(() => _saving = false);
      return;
    }
    try {
      if (on) {
        final missing = [for (final t in s.library.liked) if (!s.cache.isTrackOffline(t.id)) t.id];
        if (missing.isNotEmpty) await s.cache.setTracksOffline(missing, true);
      }
    } catch (e) {
      if (mounted) toast(context, 'Не удалось скачать любимое: $e');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) => _SettingsScaffold(
    services: widget.services,
    title: 'Автоматические загрузки',
    children: [
      KitGroup(glass: true, footer: 'При выключении уже скачанные композиции остаются на телефоне.', children: [
        KitToggleRow(
          title: 'Скачивать любимое',
          subtitle: 'Сохранять песни с сердечком для прослушивания без интернета',
          value: widget.services.settings.viewOf('mobile.autoLiked', '0') == '1',
          onChanged: (v) => _set(v),
          leading: const _SettingsIcon(Icons.favorite_rounded),
        ),
        if (_saving) const LinearProgressIndicator(),
      ]),
    ],
  );
}

// Перенесён исходный блок приватности из профиля без изменения настроек
// social.hideNow, сохранения и обновления сетевого статуса.
class _PrivacySettings extends StatelessWidget {
  const _PrivacySettings({required this.services});
  final MobileServices services;

  @override
  Widget build(BuildContext context) => _SettingsScaffold(
    services: services,
    title: 'Приватность',
    children: [
      AnimatedBuilder(
        animation: services.social,
        builder: (_, __) => KitGroup(
          footer: 'Статистика прослушиваний считается в любом случае: её видите вы и друзья в вашей библиотеке.',
          children: [
            KitToggleRow(
              leading: const KitIconTile(Icons.graphic_eq_rounded, color: Color(0xFF3A6FF7)),
              title: 'Показывать, что я слушаю',
              subtitle: 'Друзья видят трек, который играет сейчас',
              value: !services.social.hideNow,
              onChanged: (on) => services.social.setHideNow(!on),
            ),
          ],
        ),
      ),
    ],
  );
}

/// Подвязка Last.fm: прослушивания Spotify автоматически попадают в итоги года
class _LastfmCard extends StatefulWidget {
  const _LastfmCard({required this.services});
  final MobileServices services;
  @override
  State<_LastfmCard> createState() => _LastfmCardState();
}

class _LastfmCardState extends State<_LastfmCard> {
  @override
  Widget build(BuildContext context) {
    final user = widget.services.settings.viewOf('lastfm.user', '');
    return KitGroup(glass: true, children: [
      KitRow(
        title: 'Last.fm',
        subtitle: !kLastFmKeyPresent
            ? 'Недоступно в этой сборке'
            : (user.isEmpty ? 'Перенос прослушиваний Spotify в итоги года' : 'Подключён: $user'),
        leading: const _SettingsIcon(Icons.sync_rounded),
        onTap: kLastFmKeyPresent ? () => _edit(context, user) : null,
      ),
    ]);
  }

  Future<void> _edit(BuildContext context, String user) async {
    final c = TextEditingController(text: user);
    final name = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Last.fm'),
        content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Text('Включите Spotify Scrobbling в настройках Last.fm, и прослушивания Spotify сами попадут в итоги года.',
              style: TextStyle(color: C.muted, fontSize: 13)),
          const SizedBox(height: 12),
          TextField(controller: c, autofocus: true, decoration: const InputDecoration(hintText: 'Имя пользователя Last.fm')),
        ]),
        actions: [
          if (user.isNotEmpty)
            TextButton(onPressed: () => Navigator.pop(ctx, ''), child: const Text('Отключить', style: TextStyle(color: C.danger))),
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Отмена')),
          FilledButton(onPressed: () => Navigator.pop(ctx, c.text.trim()), child: const Text('Сохранить')),
        ],
      ),
    );
    c.dispose();
    if (name == null || !mounted) return;
    final s = widget.services;
    try {
      if (name.isEmpty) {
        s.settings.view.remove('lastfm.user');
        await s.library.saveSettings();
        await s.lastfm.forget();
      } else {
        s.settings.view['lastfm.user'] = name;
        await s.library.saveSettings();
        await s.lastfm.connect(name);
      }
    } catch (_) {}
    if (mounted) setState(() {});
  }
}

class _AccountSettings extends StatelessWidget {
  const _AccountSettings({required this.services});
  final MobileServices services;

  @override
  Widget build(BuildContext context) {
    final email = services.accounts.primary?.email ?? '';
    final accounts = services.accounts;
    final cavey = accounts is VpsAccountManager ? accounts : null;
    return _SettingsScaffold(
      services: services,
      title: 'Аккаунт',
      children: [
        AnimatedBuilder(
          animation: accounts,
          builder: (_, __) => KitGroup(glass: true, children: [
            KitRow(
              title: email.isEmpty ? 'Google' : email,
              subtitle: cavey != null ? 'Аккаунт Cavey · ${cavey.session?.user.username ?? ''}' : 'Подключённый аккаунт Google Drive',
              leading: const _SettingsIcon(Icons.cloud_outlined),
              chevron: false,
            ),
            if (cavey != null)
              KitRow(
                title: 'Подключить ещё устройство',
                subtitle: 'Войти в свой аккаунт по QR-коду',
                leading: const _SettingsIcon(Icons.qr_code_rounded),
                onTap: () => showMobilePairing(context, cavey),
              ),
            if (cavey != null && canManageMobileInvites(cavey))
              KitRow(
                title: 'Пригласить друзей',
                subtitle: 'Создание и управление приглашениями',
                leading: const _SettingsIcon(Icons.person_add_alt_rounded, accent: true),
                onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(
                  builder: (_) => KitPage(
                    services: services,
                    title: 'Приглашения',
                    showMiniPlayer: false,
                    backgroundColor: MobileAmbient.native ? C.bg.withValues(alpha: 0.72) : C.bg,
                    slivers: [
                      SliverToBoxAdapter(child: MobileInvitesPanel(accounts: cavey)),
                    ],
                  ),
                )),
              ),
          ]),
        ),
        const SizedBox(height: 20),
        if (cavey != null && cavey.canSetPassword) ...[
          KitGroup(glass: true, children: [
            KitRow(
              title: cavey.hasPassword ? 'Сменить пароль' : 'Задать пароль Cavey',
              leading: const _SettingsIcon(Icons.password_rounded),
              onTap: () => showCaveyPassword(context, cavey),
            ),
          ]),
          const SizedBox(height: 20),
        ],
        _LastfmCard(services: services),
        const SizedBox(height: 20),
        if (email.isNotEmpty)
          KitGroup(glass: true, children: [
            KitRow(
              title: cavey != null ? 'Выйти' : 'Выйти из Google', danger: true, chevron: false,
              leading: const Icon(Icons.logout_rounded, color: C.danger),
              onTap: () async {
                if (!await confirm(context, cavey != null ? 'Выйти из Cavey?' : 'Выйти из Google?',
                    cavey != null ? 'Чтобы войти снова, понадобится ключ библиотеки или QR с другого устройства.' : 'Для доступа к общей библиотеке потребуется снова войти.')) return;
                if (!context.mounted) return;
                final nav = Navigator.of(context);
                try {
                  await services.accounts.remove(email);
                  if (nav.mounted) nav.popUntil((r) => r.isFirst);
                } catch (e) {
                  if (context.mounted) toast(context, 'Не удалось выйти: $e');
                }
              },
            ),
          ]),
      ],
    );
  }
}

class _UpdateSettings extends StatefulWidget {
  const _UpdateSettings({required this.services});
  final MobileServices services;

  @override
  State<_UpdateSettings> createState() => _UpdateSettingsState();
}

class _UpdateSettingsState extends State<_UpdateSettings> {
  final _gate = MobileSecretTapGate();
  final _clock = Stopwatch()..start();
  bool _opening = false;

  Future<void> _versionTap() async {
    if (_opening || !_gate.tap(_clock.elapsed)) return;
    _opening = true;
    try {
      await Navigator.of(context).push(MaterialPageRoute<void>(
        builder: (_) => _SecretSettings(services: widget.services),
      ));
    } finally {
      _opening = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final u = widget.services.updater;
    return _SettingsScaffold(
      services: widget.services,
      title: 'Обновления и версия',
      children: [AnimatedBuilder(
        animation: u,
        builder: (_, __) {
          final b = u.available;
          return Padding(padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            KitGroup(glass: true, margin: EdgeInsets.zero, children: [
              KitRow(title: 'Cavey Player', subtitle: 'Установленная версия',
                  value: kAppVersion.isEmpty ? 'dev' : kAppVersion,
                  leading: const _SettingsIcon(Icons.music_note_rounded), chevron: false,
                  onTap: _versionTap),
              if (u.enabled) KitRow(title: 'Тестовые сборки',
                  subtitle: u.channel.isEmpty ? 'Обычный канал' : 'Канал: ${u.channel}',
                  leading: const _SettingsIcon(Icons.science_rounded),
                  onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(
                    builder: (_) => _AndroidTestBuildSettings(services: widget.services),
                  ))),
            ]),
            const SizedBox(height: 16),
            if (b != null) ...[
              Text('Доступна ${b.version}', style: display(22, weight: FontWeight.w700)),
              if (b.notes.isNotEmpty)
                Padding(padding: const EdgeInsets.symmetric(vertical: 12),
                    child: Text(b.notes, style: const TextStyle(color: C.muted, fontSize: 14))),
              const SizedBox(height: 10),
              if (u.progress != null)
                LinearProgressIndicator(value: u.progress, color: C.accent, backgroundColor: C.raised)
              else
                KitPillButton(
                  label: 'Скачать и установить', icon: Icons.download_rounded, filled: true,
                  onTap: () async {
                    final ok = await u.install();
                    if (!ok && context.mounted) {
                      toast(context, u.error ?? 'Разрешите установку из этого приложения и нажмите ещё раз');
                    }
                  },
                ),
            ] else ...[
              Text(u.checking ? 'Проверяем…' : (u.error ??
                  (u.upToDate ? 'Установлена последняя версия' :
                    (u.enabled ? 'Проверить наличие новой версии' : 'Автообновление работает в релизных сборках'))),
                  style: const TextStyle(color: C.muted)),
              if (u.enabled) ...[
                const SizedBox(height: 12),
                KitPillButton(label: 'Проверить обновления', icon: Icons.refresh_rounded,
                    onTap: u.checking ? null : () => u.check(manual: true)),
              ],
            ],
          ]));
        },
      )],
    );
  }
}


class _AndroidTestBuildSettings extends StatefulWidget {
  const _AndroidTestBuildSettings({required this.services});
  final MobileServices services;

  @override
  State<_AndroidTestBuildSettings> createState() => _AndroidTestBuildSettingsState();
}

class _AndroidTestBuildSettingsState extends State<_AndroidTestBuildSettings> {
  MobileUpdater get u => widget.services.updater;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(u.loadTestBuilds());
    });
  }

  Future<void> _select(MobileBuild build) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(build.isTest ? 'Установить тестовую сборку?' : 'Вернуться на обычный канал?'),
        content: SingleChildScrollView(child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('${build.isTest ? build.branch : 'Обычный канал'} · ${build.version}'),
            const SizedBox(height: 8),
            Text(build.isTest
                ? 'Тестовые версии могут содержать ошибки. После установки обновления будут приходить из этой ветки.'
                : 'После установки обновления будут приходить из обычного канала.'),
            if (build.notes.isNotEmpty) ...[
              const SizedBox(height: 12),
              Text(build.notes),
            ],
          ],
        )),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Отмена')),
          TextButton(onPressed: () => Navigator.pop(context, true), child: const Text('Установить')),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    final ok = await u.install(selected: build);
    if (!ok && mounted) {
      toast(context, u.error ?? 'Разрешите установку из Cavey и повторите попытку');
    }
  }

  Widget _row(MobileBuild build) {
    final current = build.branch == u.channel && build.version == kAppVersion;
    final canInstall = u.canInstall(build) && u.progress == null;
    return KitRow(
      title: build.isTest ? build.branch : 'Обычный канал',
      subtitle: current ? 'Установлена' : !u.canInstall(build)
          ? 'Не новее установленной версии' : 'Доступна для установки',
      value: build.version,
      leading: _SettingsIcon(build.isTest ? Icons.science_rounded : Icons.verified_rounded,
          accent: build.branch == u.channel),
      chevron: canInstall,
      onTap: canInstall ? () => _select(build) : null,
    );
  }

  @override
  Widget build(BuildContext context) => _SettingsScaffold(
    services: widget.services,
    title: 'Тестовые сборки',
    children: [
      AnimatedBuilder(
        animation: u,
        builder: (_, __) => Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            KitGroup(glass: true, margin: EdgeInsets.zero, children: [
              KitRow(title: 'Текущий канал',
                subtitle: u.channel.isEmpty ? 'Обычный канал' : u.channel,
                value: kAppVersion, chevron: false,
                leading: const _SettingsIcon(Icons.system_update_rounded)),
              if (u.stableBuild != null) _row(u.stableBuild!),
            ]),
            const SizedBox(height: 16),
            if (u.loadingTestBuilds) const LinearProgressIndicator(),
            if (u.testError != null) Text(u.testError!, style: const TextStyle(color: C.muted)),
            if (!u.loadingTestBuilds && u.testError == null && u.testBuilds.isEmpty)
              const Text('Нет опубликованных тестовых сборок', style: TextStyle(color: C.muted)),
            if (u.testBuilds.isNotEmpty) KitGroup(glass: true, margin: EdgeInsets.zero, children: [
              for (final build in u.testBuilds) _row(build),
            ]),
            if (u.progress != null) ...[
              const SizedBox(height: 12),
              LinearProgressIndicator(value: u.progress, color: C.accent, backgroundColor: C.raised),
            ],
            const SizedBox(height: 12),
            KitPillButton(label: 'Обновить список', icon: Icons.refresh_rounded,
              onTap: u.loadingTestBuilds || u.progress != null ? null : () => u.loadTestBuilds()),
            const SizedBox(height: 12),
            const Text('Android не позволяет установить более старую сборку поверх новой. '
                'Для возврата на обычный канал дождитесь версии новее установленной.',
                style: TextStyle(color: C.muted, fontSize: 13)),
          ]),
        ),
      ),
    ],
  );
}
