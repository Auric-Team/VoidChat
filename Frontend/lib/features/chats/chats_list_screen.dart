import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../app/providers.dart';
import '../../app/theme/void_colors.dart';
import '../../app/theme/void_components.dart';
import '../../app/theme/void_typography.dart';
import '../../core/db/app_database.dart';
import '../../core/network/ws_client.dart';
import '../../core/skydive/skydive_controller.dart';
import '../skydive/widgets/void_bot_orb.dart';
import 'chat_models.dart';
import 'chat_repository.dart';
import 'widgets/void_active_badge.dart';

class ChatsListScreen extends ConsumerStatefulWidget {
  const ChatsListScreen({super.key});

  @override
  ConsumerState<ChatsListScreen> createState() => _ChatsListScreenState();
}

class _ChatsListScreenState extends ConsumerState<ChatsListScreen> {
  final _searchController = TextEditingController();
  final _searchFocusNode = FocusNode();
  String _query = '';

  @override
  void dispose() {
    _searchController.dispose();
    _searchFocusNode.dispose();
    super.dispose();
  }

  void _dismissKeyboard({bool onlyIfSearchFocused = false}) {
    if (onlyIfSearchFocused) {
      if (!mounted || !_searchFocusNode.hasFocus) return;
      if (ModalRoute.of(context)?.isCurrent == false) return;
    }
    _searchFocusNode.unfocus();
    if (!onlyIfSearchFocused) {
      FocusManager.instance.primaryFocus?.unfocus();
    }
    SystemChannels.textInput.invokeMethod<void>('TextInput.hide').catchError(
      (_) {},
    );
  }

  Future<void> _refresh() async {
    try {
      await ref.read(chatRepositoryProvider).syncConversations();
    } catch (_) {
      // Offline-first: cached Drift conversations stay visible.
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = VoidColors.of(context);
    final conversationsAsync = ref.watch(conversationsStreamProvider);
    final wsStatus = ref.watch(wsStatusProvider).asData?.value;
    final typingMap = ref.watch(typingUsersProvider);
    final selfId = ref.watch(authStateProvider).session?.userId;
    final authHeaders = ref.watch(authHeadersProvider).asData?.value;
    final skydive = ref.watch(skydiveControllerProvider);

    return Scaffold(
      appBar: AppBar(
        title: Row(
          children: [
            const Text('Chats'),
            if (wsStatus == WsConnectionStatus.connecting) ...[
              const SizedBox(width: VoidSpacing.sm),
              SizedBox(
                width: 12,
                height: 12,
                child: CircularProgressIndicator(
                  strokeWidth: 1.5,
                  valueColor: AlwaysStoppedAnimation<Color>(c.inkMuted),
                ),
              ),
            ],
          ],
        ),
        actions: [
          Padding(
            padding: const EdgeInsets.only(right: VoidSpacing.xs + 2),
            child: VoidBotOrb(
              key: const ValueKey<String>('void_homescreen_bot_orb'),
              size: 34,
              isConnected: skydive.isConnected,
              isActive: skydive.isTaskActive,
              isListening: skydive.isRecordingVoice,
              needsAttention: skydive.pendingConfirm != null,
              tooltip: 'Void Agent (hold for voice)',
              onTap: () {
                _dismissKeyboard();
                context.push('/skydive');
              },
              onLongPress: () {
                _dismissKeyboard();
                context.push('/skydive?voice=1');
              },
            ),
          ),
          Padding(
            padding: const EdgeInsets.only(right: VoidSpacing.xs + 2),
            child: Material(
              color: c.surface2,
              shape: CircleBorder(
                side: BorderSide(color: c.borderStrong, width: 1),
              ),
              clipBehavior: Clip.antiAlias,
              child: InkWell(
                onTap: () {
                  _dismissKeyboard();
                  context.push('/calls/history');
                },
                child: SizedBox(
                  width: 34,
                  height: 34,
                  child: Tooltip(
                    message: 'Call history',
                    child: Icon(
                      Icons.call_outlined,
                      size: 17,
                      color: c.inkPrimary,
                    ),
                  ),
                ),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.only(right: VoidSpacing.md),
            child: Material(
              color: c.surface2,
              shape: StadiumBorder(
                side: BorderSide(color: c.borderStrong, width: 1),
              ),
              clipBehavior: Clip.antiAlias,
              child: InkWell(
                onTap: () {
                  _dismissKeyboard();
                  context.push('/new-chat');
                },
                child: SizedBox(
                  height: 34,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.add_comment_outlined,
                          size: 16,
                          color: c.inkPrimary,
                        ),
                        const SizedBox(width: 6),
                        Text(
                          'New',
                          style: VoidTypography.micro.copyWith(
                            color: c.inkPrimary,
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
      body: Column(
        children: [
          if (wsStatus == WsConnectionStatus.disconnected)
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(
                horizontal: VoidSpacing.lg,
                vertical: VoidSpacing.xs + 2,
              ),
              decoration: BoxDecoration(
                color: c.surface1,
                border: Border(bottom: BorderSide(color: c.border)),
              ),
              child: Text(
                'Offline · Showing cached messages',
                style: VoidTypography.micro.copyWith(color: c.inkSecondary),
              ),
            ),
          Padding(
            padding: const EdgeInsets.fromLTRB(
              VoidSpacing.lg,
              VoidSpacing.md,
              VoidSpacing.lg,
              VoidSpacing.sm,
            ),
            child: TapRegion(
              onTapOutside: (_) => _dismissKeyboard(onlyIfSearchFocused: true),
              child: VoidTextField(
                controller: _searchController,
                focusNode: _searchFocusNode,
                hint: 'Search conversations',
                prefixIcon: Icons.search_rounded,
                onChanged: (value) =>
                    setState(() => _query = value.trim().toLowerCase()),
                suffix: _query.isNotEmpty
                    ? IconButton(
                        icon: Icon(Icons.close_rounded,
                            size: 18, color: c.inkMuted),
                        onPressed: () {
                          _searchController.clear();
                          setState(() => _query = '');
                          _dismissKeyboard();
                        },
                      )
                    : null,
              ),
            ),
          ),
          Expanded(
            child: conversationsAsync.when(
              loading: () => Center(
                child: SizedBox(
                  width: 22,
                  height: 22,
                  child: CircularProgressIndicator(
                    strokeWidth: 1.8,
                    valueColor: AlwaysStoppedAnimation<Color>(c.inkSecondary),
                  ),
                ),
              ),
              error: (err, _) => _EmptyState(
                icon: Icons.error_outline_rounded,
                title: 'Unable to load chats',
                subtitle: 'Pull down to retry syncing.',
                actionLabel: 'Retry',
                onAction: _refresh,
              ),
              data: (conversations) {
                // Deduplicate strictly by conversation ID.
                final seenIds = <String>{};
                final deduped = <LocalConversation>[];
                for (final conv in conversations) {
                  if (seenIds.add(conv.id)) deduped.add(conv);
                }

                // Track duplicate 1:1 display names so @handle disambiguates them.
                final nameCounts = <String, int>{};
                for (final conv in deduped) {
                  if (conv.type != 'group') {
                    final key = _displayName(conv).trim().toLowerCase();
                    nameCounts[key] = (nameCounts[key] ?? 0) + 1;
                  }
                }

                final filtered = _query.isEmpty
                    ? deduped
                    : deduped.where((conv) {
                        final name = _displayName(conv).toLowerCase();
                        final handle = (conv.peerUsername ?? '').toLowerCase();
                        final preview = (conv.lastMessagePreview ?? '').toLowerCase();
                        return name.contains(_query) ||
                            handle.contains(_query) ||
                            preview.contains(_query);
                      }).toList(growable: false);

                if (filtered.isEmpty) {
                  return RefreshIndicator(
                    color: c.inkPrimary,
                    backgroundColor: c.surface1,
                    onRefresh: _refresh,
                    child: ListView(
                      physics: const AlwaysScrollableScrollPhysics(),
                      children: [
                        SizedBox(
                          height: MediaQuery.of(context).size.height * 0.56,
                          child: _EmptyState(
                            icon: Icons.chat_bubble_outline_rounded,
                            title: _query.isEmpty
                                ? 'No conversations yet'
                                : 'No matches',
                            subtitle: _query.isEmpty
                                ? 'Start an encrypted DM or create a group by @username.'
                                : 'Try a different name or handle.',
                            actionLabel: _query.isEmpty ? 'New chat' : null,
                            onAction: _query.isEmpty
                                ? () {
                                    _dismissKeyboard();
                                    context.push('/new-chat');
                                  }
                                : null,
                          ),
                        ),
                      ],
                    ),
                  );
                }

                return RefreshIndicator(
                  color: c.inkPrimary,
                  backgroundColor: c.surface1,
                  onRefresh: _refresh,
                  child: ListView.separated(
                    physics: const AlwaysScrollableScrollPhysics(),
                    padding: const EdgeInsets.only(bottom: 88),
                    itemCount: filtered.length,
                    separatorBuilder: (_, _) => const VoidDivider(indent: 72),
                    itemBuilder: (context, index) {
                      final conv = filtered[index];
                      final isTyping = (typingMap[conv.id]?.isNotEmpty ?? false);
                      final showHandle = conv.type != 'group' &&
                          (nameCounts[_displayName(conv).trim().toLowerCase()] ?? 0) > 1 &&
                          (conv.peerUsername?.isNotEmpty ?? false);
                      return _ConversationTile(
                        conversation: conv,
                        selfId: selfId,
                        isTyping: isTyping,
                        showHandle: showHandle,
                        httpHeaders: authHeaders,
                        onTap: () {
                          _dismissKeyboard();
                          context.push('/chat/${conv.id}');
                        },
                      );
                    },
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  String _displayName(LocalConversation conv) {
    if (conv.type == 'group') return conv.title ?? 'Group';
    return conv.peerDisplayName ?? conv.peerUsername ?? 'Direct message';
  }
}

class _ConversationTile extends StatelessWidget {
  const _ConversationTile({
    required this.conversation,
    required this.selfId,
    required this.isTyping,
    required this.onTap,
    this.showHandle = false,
    this.httpHeaders,
  });

  final LocalConversation conversation;
  final String? selfId;
  final bool isTyping;
  final bool showHandle;
  final Map<String, String>? httpHeaders;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = VoidColors.of(context);
    final isGroup = conversation.type == 'group';
    final name = isGroup
        ? (conversation.title ?? 'Group')
        : (conversation.peerDisplayName ??
            conversation.peerUsername ??
            'Direct message');
    final avatarUrl =
        isGroup ? conversation.avatarUrl : conversation.peerAvatarUrl;
    final hasUnread = conversation.unreadCount > 0;

    final String subtitle;
    if (isTyping) {
      subtitle = 'Typing...';
    } else if (conversation.lastMessagePreview != null &&
        conversation.lastMessagePreview!.isNotEmpty) {
      final prefix = (selfId != null &&
              conversation.lastMessageSenderId == selfId)
          ? 'You: '
          : '';
      subtitle = '$prefix${conversation.lastMessagePreview!}';
    } else {
      subtitle = isGroup ? 'Group created' : 'No messages yet';
    }

    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: VoidSpacing.lg,
          vertical: VoidSpacing.md,
        ),
        child: Row(
          children: [
            VoidAvatarWithPresence(
              displayName: name,
              imageUrl: avatarUrl,
              httpHeaders: httpHeaders,
              size: 48,
              isActive: !isGroup && conversation.isOnline,
              showPresence: !isGroup,
              isGroup: isGroup,
            ),
            const SizedBox(width: VoidSpacing.md),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Row(
                          children: [
                            Flexible(
                              child: Text(
                                name,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: VoidTypography.body.copyWith(
                                  color: c.inkPrimary,
                                  fontWeight: hasUnread
                                      ? FontWeight.w600
                                      : FontWeight.w500,
                                ),
                              ),
                            ),
                            if (showHandle) ...[
                              const SizedBox(width: 6),
                              Text(
                                '@${conversation.peerUsername!}',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: VoidTypography.micro.copyWith(
                                  color: c.inkMuted,
                                  fontSize: 11,
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                      const SizedBox(width: VoidSpacing.sm),
                      Text(
                        ChatTimeFormat.listTimestamp(conversation.lastMessageAt),
                        style: VoidTypography.micro.copyWith(
                          color: hasUnread ? c.inkPrimary : c.inkMuted,
                          fontWeight:
                              hasUnread ? FontWeight.w600 : FontWeight.w400,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 3),
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          subtitle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: VoidTypography.meta.copyWith(
                            color: isTyping
                                ? c.online
                                : (hasUnread ? c.inkPrimary : c.inkSecondary),
                            fontWeight:
                                hasUnread ? FontWeight.w500 : FontWeight.w400,
                          ),
                        ),
                      ),
                      if (hasUnread) ...[
                        const SizedBox(width: VoidSpacing.sm),
                        Container(
                          constraints: const BoxConstraints(minWidth: 20),
                          height: 20,
                          padding: const EdgeInsets.symmetric(horizontal: 6),
                          decoration: BoxDecoration(
                            color: c.unreadBadge,
                            borderRadius: VoidRadii.pillAll,
                          ),
                          alignment: Alignment.center,
                          child: Text(
                            conversation.unreadCount > 99
                                ? '99+'
                                : '${conversation.unreadCount}',
                            style: VoidTypography.micro.copyWith(
                              color: c.unreadBadgeInk,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _EmptyState extends StatelessWidget {
  const _EmptyState({
    required this.icon,
    required this.title,
    required this.subtitle,
    this.actionLabel,
    this.onAction,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final String? actionLabel;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) {
    final c = VoidColors.of(context);
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(VoidSpacing.xxl),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 52,
              height: 52,
              decoration: BoxDecoration(
                color: c.surface1,
                shape: BoxShape.circle,
                border: Border.all(color: c.border, width: 1),
              ),
              alignment: Alignment.center,
              child: Icon(icon, size: 24, color: c.inkSecondary),
            ),
            const SizedBox(height: VoidSpacing.lg),
            Text(
              title,
              style: VoidTypography.title.copyWith(color: c.inkPrimary),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: VoidSpacing.xs + 2),
            Text(
              subtitle,
              style: VoidTypography.meta.copyWith(color: c.inkSecondary),
              textAlign: TextAlign.center,
            ),
            if (actionLabel != null && onAction != null) ...[
              const SizedBox(height: VoidSpacing.xl),
              VoidButton(
                label: actionLabel!,
                expanded: false,
                compact: true,
                onPressed: onAction,
              ),
            ],
          ],
        ),
      ),
    );
  }
}
