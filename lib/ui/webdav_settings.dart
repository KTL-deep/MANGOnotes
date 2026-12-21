import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../library.dart';

/// Draft credentials and a prepared migration never change the active account.
/// Only a successful explicit sync applies the draft.
class WebDavSettings extends StatefulWidget {
  const WebDavSettings({super.key, required this.library, this.onSynced});

  final Library library;
  final VoidCallback? onSynced;

  @override
  State<WebDavSettings> createState() => _WebDavSettingsState();
}

class _WebDavSettingsState extends State<WebDavSettings> {
  Library get _lib => widget.library;
  late final _url = TextEditingController(text: _lib.webDavUrl);
  late final _user = TextEditingController(text: _lib.webDavUser);
  late final _password = TextEditingController(text: _lib.webDavPassword);
  bool? _draftStartup, _draftOnEdit, _savingStartup, _savingOnEdit;
  bool get _startup => _matchesSaved
      ? _savingStartup ?? _lib.webDavSyncOnStartup
      : _draftStartup ?? _lib.webDavSyncOnStartup;
  bool get _onEdit => _matchesSaved
      ? _savingOnEdit ?? _lib.webDavSyncOnEdit
      : _draftOnEdit ?? _lib.webDavSyncOnEdit;

  bool _busy = false;
  WebDavCheckResult? _checked;
  String? _error;

  String get _resolved =>
      Library.normalizeWebDavEndpoint(_url.text, _user.text);
  bool get _v2 => Library.isIncrementalWebDavEndpoint(_resolved);
  bool get _sharded => Library.isShardedWebDavEndpoint(_resolved);
  bool get _needsEtag => _v2 || _sharded;
  bool get _newConnection => _lib.webDavUrl.isEmpty;
  bool get _changesEndpoint => !_newConnection &&
      _resolved != Library.normalizeWebDavEndpoint(_lib.webDavUrl, _lib.webDavUser);
  bool get _hasDraft =>
      _resolved.isNotEmpty &&
      _user.text.trim().isNotEmpty &&
      _password.text.isNotEmpty;
  bool get _matchesSaved =>
      _lib.matchesSavedDavProfile(_resolved, _user.text.trim(), _password.text);

  @override
  void dispose() {
    _url.dispose();
    _user.dispose();
    _password.dispose();
    super.dispose();
  }

  void _changed() => setState(() {
    _checked = null;
    _error = null;
    if (_matchesSaved) {
      _draftStartup = null;
      _draftOnEdit = null;
    }
  });

  Future<void> _setSyncPreference({bool? startup, bool? onEdit}) async {
    if (_busy || _lib.syncing) return;
    if (!_matchesSaved) {
      setState(() {
        if (startup != null) _draftStartup = startup;
        if (onEdit != null) _draftOnEdit = onEdit;
      });
      return;
    }
    final lib = _lib;
    setState(() {
      _busy = true;
      _error = null;
      _savingStartup = startup;
      _savingOnEdit = onEdit;
    });
    try {
      // Only a local settings write. No auth, connection check or note sync.
      await lib.saveWebDavConfig(syncOnStartup: startup, syncOnEdit: onEdit);
    } catch (_) {
      if (mounted) setState(() => _error = lib.t(
        'Could not save this sync preference on this device. Try again.',
        'Не удалось сохранить настройку синхронизации на устройстве. Попробуйте ещё раз.',
      ));
    } finally {
      if (mounted) setState(() {
        _busy = false;
        _savingStartup = null;
        _savingOnEdit = null;
      });
    }
  }

  String _mode(String endpoint) => Library.isShardedWebDavEndpoint(endpoint)
      ? _lib.t('Separate note files (preview)', 'Отдельные файлы заметок (предпросмотр)')
      : Library.isIncrementalWebDavEndpoint(endpoint)
      ? _lib.t('Incremental (V2)', 'Обмен изменениями (V2)')
      : _lib.t('Compatibility (legacy)', 'Совместимость (старый формат)');

  Future<bool> _confirmChange({
    required String title,
    required String message,
    required String action,
  }) async =>
      await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(title),
          content: SingleChildScrollView(child: Text(message)),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: Text(_lib.t('Cancel', 'Отмена')),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: Text(action),
            ),
          ],
        ),
      ) ??
      false;

  Future<void> _test() async {
    if (!_hasDraft || _busy) return;
    final endpoint = _resolved;
    final user = _user.text.trim();
    final password = _password.text;
    setState(() {
      _busy = true;
      _error = null;
      _checked = null;
    });
    try {
      final result = await _lib.testWebDavConnection(endpoint, user, password);
      if (mounted) setState(() => _checked = result);
    } catch (e) {
      if (mounted) setState(() => _error = e.toString());
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _prepareIncremental() async {
    final address = Library.incrementalWebDavEndpoint(_resolved);
    if (address == null) return;
    if (!_newConnection) {
      final ok = await _confirmChange(
        title: _lib.t(
          'Prepare a separate V2 address?',
          'Подготовить отдельный адрес V2?',
        ),
        message: _lib.t(
          '1. Update all devices, finish syncing on the old address, and export a backup.\n\n'
              '2. Test the separate V2 address and connect one device. The sibling sync.folio is read only if V2 does not exist. Custom legacy files are not imported automatically.\n\n'
              '3. Open and verify notes and attachments on a second device using the exact same V2 address. Set that address everywhere before editing again. Changes at the old address will not reach V2.',
          '1. Обновите все устройства, завершите обмен по старому адресу и экспортируйте резервную копию.\n\n'
              '2. Проверьте отдельный адрес V2 и подключите одно устройство. Прежний sync.folio будет только прочитан, если V2 ещё нет. Файлы с другим именем автоматически не импортируются.\n\n'
              '3. Проверьте заметки и вложения на втором устройстве с тем же точным адресом V2. Укажите его везде до возобновления работы. Правки на старом адресе в V2 не попадут.',
        ),
        action: _lib.t('Prepare draft', 'Подготовить черновик'),
      );
      if (!mounted || !ok) return;
    }
    _url.text = address;
    _changed();
    if (_hasDraft) await _test();
  }

  Future<void> _prepareSharded() async {
    final address = Library.shardedWebDavEndpoint(_resolved);
    if (address == null || _busy) return;
    if (_lib.hasWebDavConfig) {
      final accepted = await _confirmChange(
        title: _lib.t('Prepare a separate note-file folder?', 'Подготовить отдельную папку синхронизации?'),
        message: _lib.t(
          'Back up and finish syncing all devices at the old address first. This makes only a draft in a separate folder. On explicit connection, local unprotected notes will be sent there. No files are imported from or overwritten at your old address.',
          'Сначала сделайте резервную копию и завершите обмен на всех устройствах по старому адресу. Сейчас будет подготовлен только черновик в отдельной папке. При явном подключении туда отправятся локальные незащищённые заметки. Файлы по старому адресу не будут читаться или перезаписываться.',
        ),
        action: _lib.t('Prepare draft', 'Подготовить черновик'),
      );
      if (!mounted || !accepted) return;
    }
    _url.text = address;
    _changed();
    if (_hasDraft) await _test();
  }

  Future<void> _apply() async {
    if (_busy || _lib.syncing || !_hasDraft) return;
    if (!_matchesSaved && _checked?.canConnect(incremental: _needsEtag) != true) {
      return;
    }
    if (_changesEndpoint) {
      final accepted = await _confirmChange(
        title: _lib.t(
          'Connect to a different sync file?',
          'Подключить другой файл синхронизации?',
        ),
        message: _lib.t(
          'Before switching, make a backup and finish syncing every device at the old address. The two addresses do not exchange later edits. After switching, verify the library on a second device before editing.',
          'Перед переходом сделайте копию и завершите обмен на всех устройствах по старому адресу. Между адресами дальнейшие правки не передаются. После перехода проверьте библиотеку на втором устройстве до возобновления редактирования.',
        ),
        action: _lib.t('Connect and sync', 'Подключить и синхронизировать'),
      );
      if (!mounted || !accepted || _lib.syncing) return;
    }
    final address = _resolved;
    final user = _user.text.trim();
    final password = _password.text;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await _lib.connectWebDav(
        endpoint: address,
        user: user,
        password: password,
        syncOnStartup: _startup,
        syncOnEdit: _onEdit,
      );
      if (mounted) {
        setState(() {
          _url.text = address;
          _draftStartup = null;
          _draftOnEdit = null;
        });
        widget.onSynced?.call();
      }
    } catch (e) {
      if (mounted) setState(() => _error = e.toString());
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _disconnect() async {
    final accepted = await _confirmChange(
      title: _lib.t('Disconnect WebDAV?', 'Отключить WebDAV?'),
      message: _lib.t(
        'Notes and attachments on this device and on the server are not deleted.',
        'Заметки и вложения на этом устройстве и сервере не удаляются.',
      ),
      action: _lib.t('Disconnect', 'Отключить'),
    );
    if (!mounted || !accepted || _lib.syncing) return;
    setState(() => _busy = true);
    try {
      await _lib.clearWebDavConfig();
      if (mounted) {
        _url.clear();
        _user.clear();
        _password.clear();
        setState(() {
          _draftStartup = null;
          _draftOnEdit = null;
          _checked = null;
          _error = null;
        });
      }
    } catch (e) {
      if (mounted) setState(() => _error = e.toString());
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  String _localStatus() => _lib.saveFailed
      ? _lib.t(
          'Could not save on this device',
          'Не удалось сохранить на устройстве',
        )
      : _lib.saving
      ? _lib.t('Saving on this device…', 'Сохранение на устройстве…')
      : _lib.t('Saved on this device', 'Сохранено на устройстве');

  String _remoteStatus() {
    if (_lib.syncing) return _lib.t('Syncing…', 'Синхронизация…');
    if (_lib.lastSyncError.isNotEmpty) {
      return _lib.t(
        'Sync failed: ${_lib.lastSyncError}',
        'Ошибка обмена: ${_lib.lastSyncError}',
      );
    }
    if (_lib.hasUnsyncedWebDavChanges) {
      return _lib.t(
        'Local changes are waiting to sync',
        'Локальные правки ещё не переданы',
      );
    }
    final last = _lib.lastSyncedAt;
    if (last == null) {
      return _lib.t(
        'No successful sync in this session',
        'В этом сеансе успешного обмена не было',
      );
    }
    final value = DateTime.fromMillisecondsSinceEpoch(last);
    final when = MaterialLocalizations.of(
      context,
    ).formatTimeOfDay(TimeOfDay.fromDateTime(value));
    return _lib.t(
      'Last successful sync: $when',
      'Последний успешный обмен: $when',
    );
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: _lib,
    builder: (context, _) {
      final enabled = !_busy && !_lib.syncing;
      final checked = _checked;
      final canConnect =
          enabled &&
          _hasDraft &&
          (_matchesSaved || checked?.canConnect(incremental: _needsEtag) == true);
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            _lib.t('Nextcloud / WebDAV', 'Nextcloud / WebDAV'),
            style: const TextStyle(fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: 8),
          Text(_localStatus(), key: const ValueKey('webdav-local-status')),
          if (_lib.hasWebDavConfig) ...[
            Text(
              '${_lib.t('Connected mode', 'Подключённый режим')}: ${_mode(_lib.webDavUrl)}',
              key: const ValueKey('webdav-active-mode'),
            ),
            Text(_remoteStatus(), key: const ValueKey('webdav-remote-status')),
            if (_lib.webDavConflictCount > 0)
              Text(
                _lib.t(
                  'Conflicting versions are kept as separate notes: ${_lib.webDavConflictCount}. Open the copies from your notes list.',
                  'Версии при конфликте сохранены отдельно: ${_lib.webDavConflictCount}. Найдите их по словам «конфликт синхронизации».',
                ),
                key: const ValueKey('webdav-conflict-status'),
              ),
          ],
          const SizedBox(height: 12),
          Text(
            _lib.t(
              'Enter the HTTPS folder or file address and the app password. Testing or closing Settings does not change the active connection. Protected notes stay local.',
              'Укажите HTTPS-адрес папки или файла и пароль приложения. Проверка и закрытие настроек не меняют действующее подключение. Защищённые заметки остаются на устройстве.',
            ),
          ),
          TextField(
            key: const ValueKey('webdav-url-input'),
            controller: _url,
            enabled: enabled,
            onChanged: (_) => _changed(),
            decoration: InputDecoration(
              labelText: _lib.t('WebDAV HTTPS address', 'HTTPS-адрес WebDAV'),
              hintText: 'https://cloud.example/remote.php/dav/files/login/',
            ),
          ),
          TextField(
            key: const ValueKey('webdav-user-input'),
            controller: _user,
            enabled: enabled,
            onChanged: (_) => _changed(),
            decoration: InputDecoration(
              labelText: _lib.t('Username', 'Имя пользователя'),
            ),
          ),
          TextField(
            key: const ValueKey('webdav-password-input'),
            controller: _password,
            enabled: enabled,
            obscureText: true,
            onChanged: (_) => _changed(),
            decoration: InputDecoration(
              labelText: _lib.t('App password', 'Пароль приложения'),
            ),
          ),
          if (_resolved.isNotEmpty) ...[
            const SizedBox(height: 8),
            Text(
              '${_mode(_resolved)}: $_resolved',
              key: const ValueKey('webdav-resolved-url'),
            ),
            if (!_needsEtag)
              Text(
                _lib.t(
                  'Compatibility mode shares a whole library snapshot. Simultaneous edits to one note can replace each other.',
                  'Режим совместимости обменивается целым снимком библиотеки. Одновременные правки одной заметки могут заменить друг друга.',
                ),
              ),
            if (!_needsEtag && Library.incrementalWebDavEndpoint(_resolved) != null)
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: TextButton(
                  key: const ValueKey('webdav-v2-prepare'),
                  onPressed: enabled ? _prepareIncremental : null,
                  child: Text(
                    _newConnection
                        ? _lib.t(
                            'Check an incremental (V2) address',
                            'Проверить адрес обмена изменениями (V2)',
                          )
                        : _lib.t(
                            'Plan migration to V2…',
                            'Подготовить переход на V2…',
                          ),
                  ),
                ),
              ),
          ],
          if (Library.shardedWebDavEndpoint(_resolved) != null)
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: TextButton(
                key: const ValueKey('webdav-sharded-prepare'),
                onPressed: enabled ? _prepareSharded : null,
                child: Text(_lib.t('Prepare separate note files (preview)',
                    'Подготовить отдельные файлы заметок')),
              ),
            ),
          if (_sharded)
            Text(_lib.t(
              'Separate folder; incompatible with older sync addresses. While the app is open, it checks once per minute if startup sync is enabled. Edits are queued after five seconds if sync after editing is enabled.',
              'Отдельная папка, несовместимая со старыми адресами обмена. При включённой синхронизации при запуске открытое приложение проверяет обновления раз в минуту, а при включённой синхронизации после редактирования правки ставятся в очередь через пять секунд.',
            )),
          Text(_matchesSaved
              ? _lib.t('Automatic sync preferences are saved here, without syncing.',
                  'Настройки автосинхронизации сохраняются сразу, без запуска обмена.')
              : _lib.t('Automatic sync preferences apply only after connecting this draft.',
                  'Настройки автосинхронизации для черновика применятся только после подключения.')),
          SwitchListTile(
            key: const ValueKey('webdav-sync-startup'),
            contentPadding: EdgeInsets.zero,
            dense: true,
            title: Text(
              _lib.t('Sync on startup', 'Синхронизировать при запуске'),
            ),
            value: _startup,
            onChanged: enabled
                ? (value) => _setSyncPreference(startup: value)
                : null,
          ),
          SwitchListTile(
            key: const ValueKey('webdav-sync-edit'),
            contentPadding: EdgeInsets.zero,
            dense: true,
            title: Text(
              _lib.t(
                'Sync after editing',
                'Синхронизировать после редактирования',
              ),
            ),
            value: _onEdit,
            onChanged: enabled
                ? (value) => _setSyncPreference(onEdit: value)
                : null,
          ),
          Wrap(
            spacing: 10,
            runSpacing: 6,
            children: [
              OutlinedButton(
                key: const ValueKey('webdav-test-btn'),
                onPressed: enabled && _hasDraft ? _test : null,
                child: Text(_lib.t('Test connection', 'Проверить подключение')),
              ),
              FilledButton(
                key: const ValueKey('webdav-connect'),
                onPressed: canConnect ? _apply : null,
                child: Text(
                  _matchesSaved
                      ? _lib.t(
                          'Sync and save settings',
                          'Синхронизировать и сохранить настройки',
                        )
                      : _lib.t(
                          'Connect and sync',
                          'Подключить и синхронизировать',
                        ),
                ),
              ),
              if (_lib.hasWebDavConfig)
                TextButton(
                  onPressed: enabled ? _disconnect : null,
                  child: Text(_lib.t('Disconnect', 'Отключить')),
                ),
            ],
          ),
          const SizedBox(height: 8),
          if (_busy) const LinearProgressIndicator(),
          if (_error != null)
            Text(
              _error!,
              key: const ValueKey('webdav-setup-error'),
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            )
          else if (checked != null) ...[
            Text(checked.message, key: const ValueKey('webdav-test-result')),
            if (_needsEtag &&
                checked.ok &&
                checked.fileExists &&
                !checked.supportsEtag)
              Text(
                _lib.t(
                  'This address lacks a strong ETag; safe versioned sync is unavailable.',
                  'У этого адреса нет сильного ETag; версионный обмен здесь недоступен.',
                ),
              ),
            if (_v2 && _newConnection && checked.ok && !checked.fileExists)
              Text(
                _lib.t(
                  'The address responds. The first sync will verify the new index; a read-only test cannot verify a missing file.',
                  'Адрес отвечает. Новый индекс будет проверен при первом обмене: проверка без записи не может проверить отсутствующий файл.',
                ),
              ),
            if (_v2 &&
                _newConnection &&
                checked.ok &&
                checked.fileExists &&
                checked.supportsEtag)
              Text(
                _lib.t(
                  'V2 is recommended for a new connection after this successful address check.',
                  'V2 рекомендуется для нового подключения после успешной проверки адреса.',
                ),
                key: const ValueKey('webdav-v2-recommended'),
              ),
          ],
        ],
      );
    },
  );
}
