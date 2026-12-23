import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart';
import '../../app/theme/void_colors.dart';
import '../../app/theme/void_components.dart';
import '../../app/theme/void_typography.dart';
import '../chats/chat_models.dart';
import '../chats/chat_repository.dart';

/// Monochrome mid-call bottom sheet for inviting another user into a 1:1 call
/// (promoting it into a conference) or into an active group/conference call.
Future<void> showAddToCallSheet(
  BuildContext context, {
  required Set<String> excludeUserIds,
  required void Function(String userId, String displayName) onInvite,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    builder: (_) => _AddToCallSheet(
      excludeUserIds: excludeUserIds,
      onInvite: onInvite,
    ),
  );
}

class _AddToCallSheet extends ConsumerStatefulWidget {
  const _AddToCallSheet({
    required this.excludeUserIds,
    required this.onInvite,
  });

  final Set<String> excludeUserIds;
  final void Function(String userId, String displayName) onInvite;

  @override
  ConsumerState<_AddToCallSheet> createState() => _AddToCallSheetState();
}

class _AddToCallSheetState extends ConsumerState<_AddToCallSheet> {
  final _searchController = TextEditingController();
  Timer? _debounce;
  List<UserSearchResult> _results = const <UserSearchResult>[];
  bool _searching = false;
  final Set<String> _invitedIds = <String>{};

  @override
  void dispose() {
    _debounce?.cancel();
    _searchController.dispose();
    super.dispose();
  }

  void _onQueryChanged(String raw) {
    _debounce?.cancel();
    final query = raw.trim();
    if (query.isEmpty) {
      setState(() {
        _results = const <UserSearchResult>[];
        _searching = false;
      });
      return;
    }
    _debounce = Timer(const Duration(milliseconds: 240), () async {
      if (!mounted) return;
      setState(() => _searching = true);
      try {
        final found = await ref.read(chatRepositoryProvider).searchUsers(query);
        if (!mounted) return;
        setState(() {
          _results = found
              .where((u) => !widget.excludeUserIds.contains(u.id))
              .toList(growable: false);
          _searching = false;
        });
      } catch (_) {
        if (mounted) setState(() => _searching = false);
      }
    });
  }

  void _invite(String userId, String displayName) {
    if (_invitedIds.contains(userId)) return;
    HapticFeedback.mediumImpact();
    setState(() => _invitedIds.add(userId));
    widget.onInvite(userId, displayName);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('Ringing $displayName...')),
    );
    Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final c = VoidColors.of(context);
    final authHeaders = ref.watch(authHeadersProvider).asData?.value;
    final convsAsync = ref.watch(conversationsStreamProvider);
    final query = _searchController.text.trim();

    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.of(context).viewInsets.bottom),
      child: SafeArea(
        top: false,
        child: SizedBox(
          height: MediaQuery.of(context).size.height * 0.62,
          child: Column(
            children: [
              const VoidSheetHeader(
                title: 'Add to call',
                subtitle: 'Ring a contact to join this encrypted call',
              ),
              Padding(
                padding: const EdgeInsets.all(VoidSpacing.md),
                child: VoidTextField(
                  controller: _searchController,
                  hint: 'Search by @username',
                  prefixIcon: Icons.search_rounded,
                  onChanged: _onQueryChanged,
                ),
              ),
              const VoidDivider(),
              Expanded(
                child: query.isNotEmpty
                    ? _searching
                        ? const Center(
                            child: CircularProgressIndicator(strokeWidth: 1.8),
                          )
                        : _results.isEmpty
                            ? Center(
                                child: Text(
                                  'No matching users.',
                                  style: VoidTypography.meta.copyWith(
                                    color: c.inkMuted,
                                  ),
                                ),
                              )
                            : ListView.separated(
                                itemCount: _results.length,
                                separatorBuilder: (_, _) =>
                                    const VoidDivider(indent: 68),
                                itemBuilder: (_, index) {
                                  final u = _results[index];
                                  return _ContactInviteTile(
                                    displayName: u.displayName,
                                    username: u.username,
                                    avatarUrl: u.avatarUrl,
                                    httpHeaders: authHeaders,
                                    invited: _invitedIds.contains(u.id),
                                    onTap: () => _invite(u.id, u.displayName),
                                  );
                                },
                              )
                    : convsAsync.when(
                        loading: () => const Center(
                          child: CircularProgressIndicator(strokeWidth: 1.8),
                        ),
                        error: (_, _) => Center(
                          child: Text(
                            'Search @username to invite.',
                            style: VoidTypography.meta.copyWith(
                              color: c.inkMuted,
                            ),
                          ),
                        ),
                        data: (convs) {
                          final seenUsers = <String>{};
                          final recents = convs.where((conv) {
                            final peerId = conv.peerUserId;
                            if (conv.type != 'dm' || peerId == null) {
                              return false;
                            }
                            if (widget.excludeUserIds.contains(peerId)) {
                              return false;
                            }
                            return seenUsers.add(peerId);
                          }).toList(growable: false);

                          if (recents.isEmpty) {
                            return Center(
                              child: Text(
                                'Search @username to add someone.',
                                style: VoidTypography.meta.copyWith(
                                  color: c.inkMuted,
                                ),
                              ),
                            );
                          }

                          return ListView.separated(
                            itemCount: recents.length,
                            separatorBuilder: (_, _) =>
                                const VoidDivider(indent: 68),
                            itemBuilder: (_, index) {
                              final conv = recents[index];
                              final id = conv.peerUserId!;
                              final name = conv.peerDisplayName ??
                                  conv.peerUsername ??
                                  'Contact';
                              return _ContactInviteTile(
                                displayName: name,
                                username: conv.peerUsername ?? '',
                                avatarUrl: conv.peerAvatarUrl,
                                httpHeaders: authHeaders,
                                invited: _invitedIds.contains(id),
                                onTap: () => _invite(id, name),
                              );
                            },
                          );
                        },
                      ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ContactInviteTile extends StatelessWidget {
  const _ContactInviteTile({
    required this.displayName,
    required this.username,
    required this.avatarUrl,
    required this.httpHeaders,
    required this.invited,
    required this.onTap,
  });

  final String displayName;
  final String username;
  final String? avatarUrl;
  final Map<String, String>? httpHeaders;
  final bool invited;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = VoidColors.of(context);
    return ListTile(
      leading: VoidAvatar(
        displayName: displayName,
        imageUrl: avatarUrl,
        httpHeaders: httpHeaders,
        size: 40,
        showOnlineIndicator: false,
      ),
      title: Text(
        displayName,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: VoidTypography.body.copyWith(
          color: c.inkPrimary,
          fontWeight: FontWeight.w500,
        ),
      ),
      subtitle: username.isNotEmpty
          ? Text(
              '@$username',
              style: VoidTypography.micro.copyWith(color: c.inkMuted),
            )
          : null,
      trailing: VoidButton(
        label: invited ? 'Ringing' : 'Add',
        compact: true,
        expanded: false,
        variant:
            invited ? VoidButtonVariant.secondary : VoidButtonVariant.primary,
        onPressed: invited ? null : onTap,
      ),
      onTap: invited ? null : onTap,
    );
  }
}
