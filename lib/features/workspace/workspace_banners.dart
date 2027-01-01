part of 'workspace_page.dart';

/// 工作区顶栏标题：消息/媒体视图跟随当前聊天范围（服务器、频道、私聊），
/// 详情视图跟随目标成员或频道，文件视图固定归属当前频道。
class _WorkspaceHeaderTitle extends ConsumerStatefulWidget {
  const _WorkspaceHeaderTitle({
    required this.channel,
    required this.tab,
    this.detailsTarget,
    this.compact = false,
  });

  final ChannelView? channel;
  final WorkspaceMainTab tab;
  final DetailsTarget? detailsTarget;
  final bool compact;

  @override
  ConsumerState<_WorkspaceHeaderTitle> createState() =>
      _WorkspaceHeaderTitleState();
}

class _WorkspaceHeaderTitleState extends ConsumerState<_WorkspaceHeaderTitle> {
  final _buttonKey = GlobalKey();
  final _leadingKey = GlobalKey();
  String? _lastDirectUid;
  String? _lastDirectName;
  bool _lastDirectIsAi = false;

  Rect? _rectInNavigator(BuildContext context, RenderObject? renderObject) {
    if (renderObject is! RenderBox ||
        !renderObject.attached ||
        !renderObject.hasSize) {
      return null;
    }
    final navigatorBox =
        sheetNavigatorOf(context).context.findRenderObject() as RenderBox?;
    final origin = renderObject.localToGlobal(
      Offset.zero,
      ancestor: navigatorBox,
    );
    return origin & renderObject.size;
  }

  void _openScopePopover(BuildContext context) {
    final avoid = _rectInNavigator(
      context,
      _buttonKey.currentContext?.findRenderObject(),
    );
    final capturedThemes = InheritedTheme.capture(
      from: context,
      to: sheetNavigatorOf(context).context,
    );
    sheetNavigatorOf(context).push(
      AnchoredPopupRoute<void>(
        barrierLabel: UiLocalizations.of(context).close,
        placement: PopupPlacement.belowPoint,
        elevated: ElevatedSurfaceTheme.isIn(context),
        anchorOf: () => _rectInNavigator(
          context,
          _leadingKey.currentContext?.findRenderObject() ??
              _buttonKey.currentContext?.findRenderObject(),
        ),
        avoid: avoid,
        builder: (popupContext) => capturedThemes.wrap(
          _ChatScopePopoverCard(
            onClose: () => Navigator.of(popupContext).pop(),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final scheme = context.scheme;
    final followsChatScope =
        widget.compact ||
        widget.tab == WorkspaceMainTab.chat ||
        widget.tab == WorkspaceMainTab.media;
    final isScopeSwitcher =
        !widget.compact && widget.channel != null && followsChatScope;

    final (
      :chatScope,
      :directRecipientUid,
      :directRecipientName,
      :directRecipientIsAi,
      :fallbackDirectName,
      :hasUnread,
    ) = followsChatScope
        ? ref.watch(
            sessionViewProvider.select((view) {
              final hasUnread =
                  view.unreadScopes.isNotEmpty || view.unreadPeers.isNotEmpty;
              if (view.chatScope != ChatScope.direct) {
                return (
                  chatScope: view.chatScope,
                  directRecipientUid: null,
                  directRecipientName: null,
                  directRecipientIsAi: false,
                  fallbackDirectName: null,
                  hasUnread: hasUnread,
                );
              }
              final recipient = view.directRecipient;
              if (recipient != null) {
                return (
                  chatScope: view.chatScope,
                  directRecipientUid: view.directRecipientUid,
                  directRecipientName: recipient.nickname,
                  directRecipientIsAi: isTsClawClient(recipient),
                  fallbackDirectName: null,
                  hasUnread: hasUnread,
                );
              }
              final uid = view.directRecipientUid;
              String? fromHistory;
              if (uid != null && uid.isNotEmpty) {
                for (var i = view.messages.length - 1; i >= 0; i--) {
                  final msg = view.messages[i];
                  if (msg.scope == ChatScope.direct &&
                      !msg.fromSelf &&
                      msg.fromUid == uid &&
                      msg.from.trim().isNotEmpty) {
                    fromHistory = msg.from;
                    break;
                  }
                }
              }
              return (
                chatScope: view.chatScope,
                directRecipientUid: uid,
                directRecipientName: null,
                directRecipientIsAi: false,
                fallbackDirectName: fromHistory,
                hasUnread: hasUnread,
              );
            }),
          )
        : (
            chatScope: ChatScope.channel,
            directRecipientUid: null,
            directRecipientName: null,
            directRecipientIsAi: false,
            fallbackDirectName: null,
            hasUnread: false,
          );

    if (followsChatScope && chatScope == ChatScope.direct) {
      if (directRecipientUid != _lastDirectUid) {
        _lastDirectUid = directRecipientUid;
        _lastDirectName = directRecipientName ?? fallbackDirectName;
        _lastDirectIsAi = directRecipientIsAi;
      } else if (directRecipientName != null) {
        _lastDirectName = directRecipientName;
        _lastDirectIsAi = directRecipientIsAi;
      } else if (_lastDirectName == null && fallbackDirectName != null) {
        _lastDirectName = fallbackDirectName;
      }
    }

    final channel = widget.channel;
    final detailsTarget = widget.detailsTarget;
    final String title;
    Widget? leading;
    var showAiBadge = false;

    if (!widget.compact &&
        widget.tab == WorkspaceMainTab.details &&
        detailsTarget is MemberDetailsTarget) {
      title = detailsTarget.client.nickname;
      leading = isTsClawClient(detailsTarget.client)
          ? const AiClientBadge(size: IconSizes.medium)
          : GlyphIcon(
              AppGlyphs.person,
              size: IconSizes.medium,
              color: scheme.onSurfaceVariant,
            );
    } else if (channel == null) {
      title = l10n.appName;
    } else if (followsChatScope) {
      switch (chatScope) {
        case ChatScope.server:
          title = l10n.chatServerTitle;
          leading = GlyphIcon(
            AppGlyphs.globe,
            size: isScopeSwitcher ? 22 : IconSizes.medium,
            color: scheme.onSurfaceVariant,
          );
        case ChatScope.channel:
          title = channelDisplayName(channel);
          if (isScopeSwitcher) {
            leading = GlyphIcon(
              AppGlyphs.chat,
              size: 22,
              color: scheme.onSurfaceVariant,
            );
          }
        case ChatScope.direct:
          title = _lastDirectName ?? l10n.chatScopeDirect;
          showAiBadge = _lastDirectIsAi;
          leading = isScopeSwitcher
              ? SessionMemberAvatar(
                  uid: _lastDirectUid ?? '',
                  nickname: title,
                  size: ChatScopeList.avatarSize,
                  aiAura: _lastDirectIsAi,
                )
              : (_lastDirectIsAi
                    ? const AiClientBadge(size: IconSizes.medium)
                    : GlyphIcon(
                        AppGlyphs.person,
                        size: IconSizes.medium,
                        color: scheme.onSurfaceVariant,
                      ));
          if (!isScopeSwitcher) {
            showAiBadge = false;
          }
      }
    } else {
      title = channelDisplayName(channel);
    }

    final text = Text(
      title,
      key: const ValueKey('workspace-header-title'),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: widget.compact
          ? null
          : context.texts.titleMedium?.copyWith(
              fontSize: 16,
              fontWeight: FontWeight.w600,
            ),
    );

    if (!isScopeSwitcher) {
      if (leading == null) {
        return text;
      }
      return Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          ExcludeSemantics(child: leading),
          const SizedBox(width: 8),
          Flexible(child: text),
        ],
      );
    }

    final badgedLeading = KeyedSubtree(
      key: _leadingKey,
      child: UnreadDotBadge(
        visible: hasUnread,
        ringColor: context.pageColor,
        child: leading!,
      ),
    );

    return PressSurface(
      key: _buttonKey,
      fill: Colors.transparent,
      shape: AppShape.full,
      look: PressLook.tint,
      onPressed: () => _openScopePopover(context),
      child: Semantics(
        label: hasUnread
            ? '$title, ${l10n.chatScopeUnread}'
            : '$title, ${l10n.chatScopeTitle}',
        child: Padding(
          padding: const EdgeInsets.symmetric(
            horizontal: infoSectionContentGap,
            vertical: listHeaderGap,
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              ExcludeSemantics(child: badgedLeading),
              const SizedBox(width: 8),
              Flexible(child: ExcludeSemantics(child: text)),
              if (showAiBadge) ...[
                const SizedBox(width: 4),
                const ExcludeSemantics(
                  child: AiClientBadge(size: IconSizes.state),
                ),
              ],
              const SizedBox(width: 4),
              ExcludeSemantics(
                child: GlyphIcon(
                  Glyphs.chevronDown,
                  size: IconSizes.small,
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ChatScopePopoverCard extends ConsumerWidget {
  const _ChatScopePopoverCard({required this.onClose});

  static const double _minWidth = 240.0;
  static const double _maxWidth = 280.0;
  static const double _maxListHeight = 280.0;

  final VoidCallback onClose;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final (
      :scope,
      :clients,
      :selfClientId,
      :selectedRecipientUid,
      :selectedRecipientId,
      :unreadScopes,
      :unreadPeers,
    ) = ref.watch(
      sessionViewProvider.select(
        (view) => (
          scope: view.chatScope,
          clients: view.clients,
          selfClientId: view.selfClientId,
          selectedRecipientUid: view.directRecipientUid,
          selectedRecipientId: view.directRecipientId,
          unreadScopes: view.unreadScopes,
          unreadPeers: view.unreadPeers,
        ),
      ),
    );
    final recipients = clients
        .where((peer) => peer.id != selfClientId && peer.uid.isNotEmpty)
        .toList(growable: false);
    final controller = ref.read(sessionViewProvider.notifier);
    final prismScheme = context.prismScheme;
    final floatingLevel = floatingSurfaceLevelFor(prismScheme);
    final useGlass = LiquidGlassScope.of(context);

    final content = SurfaceScope(
      level: floatingLevel,
      child: Material(
        type: MaterialType.transparency,
        child: ConstrainedBox(
          constraints: const BoxConstraints(
            minWidth: _minWidth,
            maxWidth: _maxWidth,
            maxHeight: _maxListHeight,
          ),
          child: ChatScopeList(
            scope: scope,
            recipients: recipients,
            selectedRecipientUid: selectedRecipientUid,
            selectedRecipientId: selectedRecipientId,
            unreadScopes: unreadScopes,
            unreadPeers: unreadPeers,
            padding: const EdgeInsets.all(infoSectionContentGap),
            peerAvatarBuilder: (peer) => SessionMemberAvatar(
              uid: peer.uid,
              nickname: peer.nickname,
              size: ChatScopeList.avatarSize,
              aiAura: isTsClawClient(peer),
            ),
            onScopeSelected: (next) {
              onClose();
              controller.selectChatScope(next);
            },
            onRecipientSelected: (peer) {
              onClose();
              controller.selectDirectRecipient(peer.uid, clientId: peer.id);
            },
          ),
        ),
      ),
    );

    final clipped = ClipRSuperellipse(
      borderRadius: AppRadius.xl,
      child: content,
    );

    if (useGlass) {
      return LiquidGlass(
        style: glassMenuStyleOf(context),
        borderRadius: AppRadius.xl,
        shadows: menuShadowsOf(context),
        child: clipped,
      );
    }
    return DecoratedBox(
      decoration: ShapeDecoration(
        color: surfaceColorFor(floatingLevel, prismScheme),
        shape: AppShape.xl,
        shadows: menuShadowsOf(context),
      ),
      child: clipped,
    );
  }
}

class WorkspaceIdentityBanner extends StatelessWidget {
  const WorkspaceIdentityBanner({
    required this.target,
    required this.onCancel,
    this.margin = const EdgeInsets.fromLTRB(16, 0, 16, 8),
    super.key,
  });

  final int target;
  final VoidCallback onCancel;
  final EdgeInsetsGeometry margin;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final scheme = context.scheme;
    return Container(
      margin: margin,
      padding: const EdgeInsets.fromLTRB(14, 8, 8, 8),
      decoration: ShapeDecoration(
        color: scheme.secondaryContainer,
        // 与页面级横幅同一档圆角。
        shape: RoundedSuperellipseBorder(borderRadius: Radii.xxlAll),
      ),
      child: Row(
        children: [
          Icon(
            Icons.workspace_premium_rounded,
            size: IconSizes.medium,
            color: scheme.onSecondaryContainer,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              l10n.identityUpgrading(target),
              style: context.texts.bodySmall?.copyWith(
                color: scheme.onSecondaryContainer,
              ),
            ),
          ),
          TextButton(
            key: const ValueKey('identity-upgrade-cancel'),
            onPressed: onCancel,
            child: Text(l10n.identityCancel),
          ),
        ],
      ),
    );
  }
}

/// 语音设备状态 chip，任何页签下都可见。瞬时语音错误走右上角提示。
class WorkspaceVoiceAlerts extends ConsumerWidget {
  const WorkspaceVoiceAlerts({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final (:connected, :voiceInputReady, :voiceOutputReady) = ref.watch(
      sessionViewProvider.select(
        (view) => (
          connected: view.connected,
          voiceInputReady: view.voiceInputReady,
          voiceOutputReady: view.voiceOutputReady,
        ),
      ),
    );
    if (!connected || (voiceInputReady && voiceOutputReady)) {
      return const SizedBox.shrink();
    }
    final l10n = AppLocalizations.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
          child: Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              if (!voiceInputReady)
                _DeviceChip(
                  icon: Icons.mic_off_rounded,
                  label: l10n.voiceMicUnavailable,
                ),
              if (!voiceOutputReady)
                _DeviceChip(
                  icon: Icons.volume_off_rounded,
                  label: l10n.voiceSpeakerUnavailable,
                ),
            ],
          ),
        ),
      ],
    );
  }
}

/// 设备不可用的状态 chip。
class _DeviceChip extends StatelessWidget {
  const _DeviceChip({required this.icon, required this.label});

  final IconData icon;
  final String label;

  @override
  Widget build(BuildContext context) {
    final scheme = context.scheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: ShapeDecoration(
        // container 语义对：透明度叠底在暗色下发浊，正文对比不稳。
        color: scheme.errorContainer,
        shape: RoundedSuperellipseBorder(borderRadius: Radii.pillAll),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: IconSizes.state, color: scheme.onErrorContainer),
          const SizedBox(width: 6),
          Flexible(
            child: Text(
              label,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.bodySmall
                  ?.copyWith(color: scheme.onErrorContainer),
            ),
          ),
        ],
      ),
    );
  }
}

class _CompactScreenShareButton extends ConsumerWidget {
  const _CompactScreenShareButton();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final scheme = context.scheme;
    final sharingScreen = ref.watch(
      streamPublisherProvider.select((state) => state.isActive),
    );
    return IconButton(
      key: const ValueKey('compact-screen-share-toggle'),
      onPressed: () => unawaited(toggleScreenShare(context, ref)),
      isSelected: sharingScreen,
      style: sharingScreen
          ? ButtonStyle.from(foregroundColor: scheme.error)
          : null,
      icon: Icon(
        sharingScreen
            ? Icons.stop_screen_share_rounded
            : Icons.screen_share_rounded,
        size: IconSizes.toolbar,
        semanticLabel: sharingScreen
            ? l10n.streamStopShare
            : l10n.streamStartShare,
      ),
    );
  }
}

class _CompactMoreMenuButton extends StatelessWidget {
  const _CompactMoreMenuButton({required this.items});

  final List<PopupMenuItem> items;

  @override
  Widget build(BuildContext context) {
    return PopupAnchor(
      targetBuilder: (open) => IconButton(
        onPressed: open,
        icon: Semantics(
          label: UiLocalizations.of(context).more,
          child: const BarItemGlyph(child: GlyphIcon(Glyphs.more)),
        ),
      ),
      popupBuilder: (_) => PopupMenu(items: items),
    );
  }
}
