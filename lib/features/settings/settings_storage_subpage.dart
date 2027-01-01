part of 'settings_page.dart';

mixin _SettingsStorageSubpageMixin on _SettingsPageStateBase {
  bool _clearingCache = false;
  bool _exportingLogs = false;

  Future<void> _copyDirectoryPath(AppLocalizations l10n, String path) async {
    await Clipboard.setData(ClipboardData(text: path));
    if (!mounted) return;
    ref
        .read(noticeCenterProvider.notifier)
        .show(l10n.commonCopied, tone: NoticeTone.info);
  }

  Future<void> _exportLogs(AppLocalizations l10n, String logDirPath) async {
    if (_exportingLogs) return;
    _exportingLogs = true;
    try {
      final status = await ref.read(logExportProvider)(
        Directory(logDirPath),
        ref.read(fileExportProvider),
      );
      if (!mounted) return;
      switch (status) {
        case LogExportStatus.exported:
          ref
              .read(noticeCenterProvider.notifier)
              .show(l10n.settingsLogsExported, tone: NoticeTone.info);
        case LogExportStatus.empty:
          ref
              .read(noticeCenterProvider.notifier)
              .show(l10n.settingsExportLogsEmpty, tone: NoticeTone.info);
        case LogExportStatus.cancelled:
          break;
      }
    } on Object {
      if (!mounted) return;
      ref
          .read(noticeCenterProvider.notifier)
          .show(l10n.settingsExportLogsFailed);
    } finally {
      _exportingLogs = false;
    }
  }

  Future<void> _clearMediaCache() async {
    if (_clearingCache) return;
    _clearingCache = true;
    try {
      await ref.read(sessionViewProvider.notifier).clearMediaCache();
    } finally {
      _clearingCache = false;
    }
  }

  Future<void> _confirmClearChatHistory(
    BuildContext context,
    AppLocalizations l10n,
  ) async {
    final scheme = context.scheme;
    final confirmed = await showAppModal<bool>(
      context,
      title: l10n.settingsClearChatHistoryTitle,
      builder: (modalContext) => Text(
        l10n.settingsClearChatHistoryBody,
        style: modalContext.texts.bodyMedium?.copyWith(
          color: scheme.onSurfaceVariant,
          height: 1.5,
        ),
      ),
      footer: (modalContext) => ModalActionBar(
        actions: [
          ModalAction(
            key: const ValueKey('settings-clear-chat-cancel'),
            label: l10n.commonCancel,
            onPressed: () => Navigator.of(modalContext).pop(false),
          ),
          ModalAction(
            key: const ValueKey('settings-clear-chat-confirm'),
            label: l10n.settingsClearChatHistoryConfirm,
            tone: ModalActionTone.destructive,
            onPressed: () => Navigator.of(modalContext).pop(true),
          ),
        ],
      ),
    );
    if (confirmed == true && mounted) {
      await ref.read(sessionViewProvider.notifier).clearChatHistory();
    }
  }

  Widget _buildStorageSubpageContent(AppLocalizations l10n) {
    final storePath = ref.watch(storePathProvider);
    final dataDir = p.dirname(storePath);
    final cacheDir = ref.watch(cacheDirProvider);
    final logDir = logDirectoryFor(storePath).path;

    SettingsTile directoryTile({
      required IconData icon,
      required String title,
      required String path,
      required String keyName,
    }) => SettingsTile(
      key: ValueKey(keyName),
      icon: icon,
      title: title,
      trailing: IgnorePointer(
        child: Semantics(
          key: ValueKey('$keyName-copy'),
          container: true,
          label: l10n.settingsStorageCopyPath,
          child: Padding(
            padding: const EdgeInsets.all(4),
            child: Icon(
              Icons.copy_rounded,
              size: IconSizes.small,
              color: context.scheme.onSurfaceVariant,
            ),
          ),
        ),
      ),
      onTap: () => unawaited(_copyDirectoryPath(l10n, path)),
    );

    return SectionColumn(
      children: [
        generateSection(
          title: l10n.settingsStorageDirectories,
          items: [
            directoryTile(
              keyName: 'settings-storage-data-dir',
              icon: Icons.folder_outlined,
              title: l10n.settingsStorageDataDir,
              path: dataDir,
            ),
            directoryTile(
              keyName: 'settings-storage-cache-dir',
              icon: Icons.cached_rounded,
              title: l10n.settingsStorageCacheDir,
              path: cacheDir,
            ),
            directoryTile(
              keyName: 'settings-storage-log-dir',
              icon: Icons.description_outlined,
              title: l10n.settingsStorageLogDir,
              path: logDir,
            ),
          ],
        ),
        generateSection(
          title: l10n.settingsStorageLogs,
          items: [
            SettingsTile(
              key: const ValueKey('settings-storage-export-logs'),
              icon: Icons.download_outlined,
              title: l10n.settingsExportLogs,
              onTap: () => unawaited(_exportLogs(l10n, logDir)),
            ),
          ],
        ),
        generateSection(
          title: l10n.settingsStorageCleanup,
          items: [
            SettingsTile(
              key: const ValueKey('settings-storage-clear-cache'),
              icon: Icons.cleaning_services_outlined,
              title: l10n.settingsClearCache,
              onTap: () => unawaited(_clearMediaCache()),
            ),
            SettingsTile(
              key: const ValueKey('settings-storage-clear-chat-history'),
              icon: Icons.delete_sweep_outlined,
              title: l10n.settingsClearChatHistory,
              onTap: () => unawaited(_confirmClearChatHistory(context, l10n)),
            ),
          ],
        ),
      ],
    );
  }
}
