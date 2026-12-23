import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../app/providers.dart';
import '../../app/theme/void_colors.dart';
import '../../app/theme/void_components.dart';
import '../../app/theme/void_typography.dart';
import '../../core/calls/webrtc_call_service.dart';
import '../../core/network/api_client.dart';
import '../../core/permissions/permission_service.dart';
import '../chats/chat_models.dart';
import '../chats/chat_repository.dart';
import '../stories_feed/stories_feed_repository.dart';

@immutable
class UserProfileData {
  const UserProfileData({
    required this.id,
    required this.username,
    required this.displayName,
    required this.bio,
    required this.identityPubKey,
    required this.isFollowing,
    required this.isBlocked,
    required this.blockedByTarget,
    required this.followerCount,
    required this.followingCount,
    required this.postCount,
    required this.mutualGroupsCount,
    this.online = false,
    this.lastSeenAt,
    this.avatarUrl,
  });

  final String id;
  final String username;
  final String displayName;
  final String bio;
  final String? avatarUrl;
  final String identityPubKey;
  final bool isFollowing;
  final bool isBlocked;
  final bool blockedByTarget;
  final int followerCount;
  final int followingCount;
  final int postCount;
  final int mutualGroupsCount;
  final bool online;
  final int? lastSeenAt;

  UserProfileData copyWith({
    bool? isFollowing,
    bool? isBlocked,
    int? followerCount,
  }) {
    return UserProfileData(
      id: id,
      username: username,
      displayName: displayName,
      bio: bio,
      avatarUrl: avatarUrl,
      identityPubKey: identityPubKey,
      isFollowing: isFollowing ?? this.isFollowing,
      isBlocked: isBlocked ?? this.isBlocked,
      blockedByTarget: blockedByTarget,
      followerCount: followerCount ?? this.followerCount,
      followingCount: followingCount,
      postCount: postCount,
      mutualGroupsCount: mutualGroupsCount,
      online: online,
      lastSeenAt: lastSeenAt,
    );
  }

  factory UserProfileData.fromJson(Map<String, dynamic> json) {
    final user = json['user'] as Map<String, dynamic>;
    final online =
        (json['online'] as bool?) ?? (user['online'] as bool?) ?? false;
    final lastSeenRaw = json['lastSeenAt'] ?? user['lastSeenAt'];
    return UserProfileData(
      id: user['id'] as String,
      username: (user['username'] as String?) ?? '',
      displayName: (user['displayName'] as String?) ?? '',
      bio: (user['bio'] as String?) ?? '',
      avatarUrl: user['avatarUrl'] as String?,
      identityPubKey: (user['identityPubKey'] as String?) ?? '',
      isFollowing: json['isFollowing'] as bool? ?? false,
      isBlocked: json['isBlocked'] as bool? ?? false,
      blockedByTarget: json['blockedByTarget'] as bool? ?? false,
      followerCount: (json['followerCount'] as num?)?.toInt() ?? 0,
      followingCount: (json['followingCount'] as num?)?.toInt() ?? 0,
      postCount: (json['postCount'] as num?)?.toInt() ?? 0,
      mutualGroupsCount: (json['mutualGroupsCount'] as num?)?.toInt() ?? 0,
      online: online,
      lastSeenAt: (lastSeenRaw as num?)?.toInt(),
    );
  }
}

class UserProfileScreen extends ConsumerStatefulWidget {
  const UserProfileScreen({
    super.key,
    required this.userId,
    this.profileLoader,
  });

  final String userId;
  final Future<UserProfileData> Function()? profileLoader;

  @override
  ConsumerState<UserProfileScreen> createState() => _UserProfileScreenState();
}

class _UserProfileScreenState extends ConsumerState<UserProfileScreen> {
  UserProfileData? _profile;
  bool _loading = true;
  bool _actionBusy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    unawaited(_loadProfile());
  }

  Future<void> _loadProfile() async {
    setState(() {
      _loading = _profile == null;
      _error = null;
    });
    try {
      final data = widget.profileLoader != null
          ? await widget.profileLoader!()
          : await _fetchProfile();
      if (!mounted) return;
      setState(() {
        _profile = data;
        _loading = false;
      });
    } catch (err) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = ApiClient.extractErrorMessage(
          err,
          fallback: 'Could not load profile.',
        );
      });
    }
  }

  Future<UserProfileData> _fetchProfile() async {
    final res = await ref.read(apiClientProvider).get<Map<String, dynamic>>(
          '/api/users/id/${widget.userId}',
        );
    return UserProfileData.fromJson(res.data!);
  }

  Future<void> _openMessage(UserProfileData p) async {
    setState(() => _actionBusy = true);
    try {
      final convId = await ref.read(chatRepositoryProvider).openOrCreateDm(p.id);
      if (!mounted) return;
      context.push('/chat/$convId');
    } catch (err) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(ApiClient.extractErrorMessage(err))),
        );
      }
    } finally {
      if (mounted) setState(() => _actionBusy = false);
    }
  }

  Future<void> _startCall(UserProfileData p, CallMediaType mediaType) async {
    final bool ok;
    if (mediaType == CallMediaType.video) {
      ok = await VoidPermissionService.ensureCameraAndMic(context);
    } else {
      ok = await VoidPermissionService.ensureMicrophone(context);
    }
    if (!ok || !mounted) return;

    await ref.read(callControllerProvider.notifier).startCall(
          peer: CallPeer(
            id: p.id,
            username: p.username,
            displayName: p.displayName,
            avatarUrl: p.avatarUrl,
          ),
          mediaType: mediaType,
        );
  }

  Future<void> _toggleFollow(UserProfileData p) async {
    setState(() => _actionBusy = true);
    try {
      if (p.isFollowing) {
        await ref
            .read(apiClientProvider)
            .delete<Map<String, dynamic>>('/api/users/${p.id}/follow');
        if (mounted) {
          setState(
            () => _profile = p.copyWith(
              isFollowing: false,
              followerCount: (p.followerCount - 1).clamp(0, 1 << 30),
            ),
          );
        }
      } else {
        await ref
            .read(apiClientProvider)
            .post<Map<String, dynamic>>('/api/users/${p.id}/follow');
        if (mounted) {
          setState(
            () => _profile = p.copyWith(
              isFollowing: true,
              followerCount: p.followerCount + 1,
            ),
          );
        }
      }
    } catch (err) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(ApiClient.extractErrorMessage(err))),
        );
      }
    } finally {
      if (mounted) setState(() => _actionBusy = false);
    }
  }

  Future<void> _toggleBlock(UserProfileData p) async {
    setState(() => _actionBusy = true);
    try {
      if (p.isBlocked) {
        await ref
            .read(apiClientProvider)
            .delete<Map<String, dynamic>>('/api/users/${p.id}/block');
        if (mounted) setState(() => _profile = p.copyWith(isBlocked: false));
      } else {
        await ref
            .read(apiClientProvider)
            .post<Map<String, dynamic>>('/api/users/${p.id}/block');
        if (mounted) {
          setState(
            () => _profile = p.copyWith(isBlocked: true, isFollowing: false),
          );
        }
      }
    } catch (err) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(ApiClient.extractErrorMessage(err))),
        );
      }
    } finally {
      if (mounted) setState(() => _actionBusy = false);
    }
  }

  Future<void> _showSafetyNumber(UserProfileData p) async {
    final selfPub = await ref.read(e2eeServiceProvider).getIdentityPublicKey();
    if (!mounted || p.identityPubKey.isEmpty) return;
    final fp = await ref
        .read(e2eeServiceProvider)
        .computeSafetyFingerprint(selfPub, p.identityPubKey);
    if (!mounted) return;

    final c = VoidColors.of(context);
    showModalBottomSheet<void>(
      context: context,
      builder: (ctx) => SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            VoidSheetHeader(
              title: 'Safety fingerprint',
              subtitle: '@${p.username}',
            ),
            Padding(
              padding: const EdgeInsets.all(VoidSpacing.xl),
              child: Container(
                padding: const EdgeInsets.all(VoidSpacing.lg),
                decoration: BoxDecoration(
                  color: c.surface2,
                  borderRadius: VoidRadii.mdAll,
                  border: Border.all(color: c.borderStrong),
                ),
                child: Text(
                  fp,
                  textAlign: TextAlign.center,
                  style: VoidTypography.mono.copyWith(
                    color: c.inkPrimary,
                    fontSize: 15,
                    height: 1.7,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  void _openAvatarViewer(UserProfileData p, Map<String, String>? headers) {
    if (p.avatarUrl == null || p.avatarUrl!.isEmpty) return;
    showDialog<void>(
      context: context,
      barrierColor: Colors.black.withValues(alpha: 0.94),
      builder: (ctx) => GestureDetector(
        onTap: () => Navigator.of(ctx).pop(),
        child: Scaffold(
          backgroundColor: Colors.transparent,
          appBar: AppBar(
            backgroundColor: Colors.transparent,
            shape: const Border(),
            leading: IconButton(
              icon: const Icon(Icons.close_rounded, color: Colors.white),
              onPressed: () => Navigator.of(ctx).pop(),
            ),
          ),
          body: Center(
            child: InteractiveViewer(
              child: VoidNetworkImage(
                url: p.avatarUrl!,
                httpHeaders: headers,
                fit: BoxFit.contain,
              ),
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = VoidColors.of(context);
    final selfId = ref.watch(authStateProvider).session?.userId;
    final authHeaders = ref.watch(authHeadersProvider).asData?.value;
    final isSelf = selfId != null && selfId == widget.userId;

    return Scaffold(
      appBar: AppBar(
        leading: VoidIconButton(
          icon: Icons.arrow_back_rounded,
          onPressed: () => context.pop(),
        ),
        title: Text(_profile != null ? '@${_profile!.username}' : 'Profile'),
        actions: [
          if (_profile != null && !isSelf)
            PopupMenuButton<String>(
              icon: Icon(Icons.more_horiz_rounded, color: c.inkPrimary),
              color: c.surface1,
              shape: RoundedRectangleBorder(
                borderRadius: VoidRadii.mdAll,
                side: BorderSide(color: c.borderStrong),
              ),
              onSelected: (value) {
                switch (value) {
                  case 'copy':
                    unawaited(
                      Clipboard.setData(
                        ClipboardData(text: '@${_profile!.username}'),
                      ),
                    );
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(content: Text('Handle copied')),
                    );
                  case 'safety':
                    unawaited(_showSafetyNumber(_profile!));
                  case 'block':
                    unawaited(_toggleBlock(_profile!));
                }
              },
              itemBuilder: (_) => [
                const PopupMenuItem(
                  value: 'copy',
                  child: Text('Copy @username'),
                ),
                const PopupMenuItem(
                  value: 'safety',
                  child: Text('Safety fingerprint'),
                ),
                PopupMenuItem(
                  value: 'block',
                  child: Text(
                    _profile!.isBlocked ? 'Unblock user' : 'Block user',
                    style: TextStyle(color: c.destructive),
                  ),
                ),
              ],
            ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator(strokeWidth: 1.8))
          : _error != null || _profile == null
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(VoidSpacing.xxl),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          _error ?? 'User not found',
                          style: VoidTypography.meta.copyWith(
                            color: c.inkSecondary,
                          ),
                        ),
                        const SizedBox(height: VoidSpacing.md),
                        VoidButton(
                          label: 'Retry',
                          expanded: false,
                          compact: true,
                          onPressed: _loadProfile,
                        ),
                      ],
                    ),
                  ),
                )
              : _buildContent(c, _profile!, isSelf, authHeaders),
    );
  }

  Widget _buildContent(
    VoidColors c,
    UserProfileData p,
    bool isSelf,
    Map<String, String>? authHeaders,
  ) {
    final postsAsync = ref.watch(userPostsProvider(p.id));

    return ListView(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(
            VoidSpacing.xl,
            VoidSpacing.xxl,
            VoidSpacing.xl,
            VoidSpacing.xl,
          ),
          child: Column(
            children: [
              GestureDetector(
                onTap: () => _openAvatarViewer(p, authHeaders),
                child: VoidAvatar(
                  displayName: p.displayName,
                  imageUrl: p.avatarUrl,
                  httpHeaders: authHeaders,
                  size: 88,
                ),
              ),
              const SizedBox(height: VoidSpacing.lg),
              Text(
                p.displayName,
                style: VoidTypography.display.copyWith(
                  color: c.inkPrimary,
                  fontSize: 24,
                ),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 2),
              Text(
                '@${p.username}',
                style: VoidTypography.meta.copyWith(color: c.inkSecondary),
              ),
              if (!isSelf) ...[
                const SizedBox(height: 4),
                Text(
                  formatLastActive(p.lastSeenAt, isActive: p.online),
                  style: VoidTypography.micro.copyWith(
                    color: p.online ? c.online : c.inkMuted,
                    fontFeatures: const <FontFeature>[
                      FontFeature.tabularFigures(),
                    ],
                  ),
                ),
              ],
              if (p.bio.isNotEmpty) ...[
                const SizedBox(height: VoidSpacing.md),
                Text(
                  p.bio,
                  style: VoidTypography.body.copyWith(
                    color: c.inkSecondary,
                    fontSize: 14,
                  ),
                  textAlign: TextAlign.center,
                ),
              ],
              if (!isSelf && !p.blockedByTarget) ...[
                const SizedBox(height: VoidSpacing.xl),
                Row(
                  children: [
                    _ProfileActionTile(
                      icon: Icons.chat_bubble_outline_rounded,
                      label: 'Message',
                      onTap: _actionBusy ? null : () => unawaited(_openMessage(p)),
                    ),
                    const SizedBox(width: VoidSpacing.sm),
                    _ProfileActionTile(
                      icon: Icons.call_outlined,
                      label: 'Voice',
                      onTap: _actionBusy || p.isBlocked
                          ? null
                          : () => unawaited(_startCall(p, CallMediaType.audio)),
                    ),
                    const SizedBox(width: VoidSpacing.sm),
                    _ProfileActionTile(
                      icon: Icons.videocam_outlined,
                      label: 'Video',
                      onTap: _actionBusy || p.isBlocked
                          ? null
                          : () => unawaited(_startCall(p, CallMediaType.video)),
                    ),
                    const SizedBox(width: VoidSpacing.sm),
                    _ProfileActionTile(
                      icon: p.isFollowing
                          ? Icons.check_rounded
                          : Icons.person_add_outlined,
                      label: p.isFollowing ? 'Following' : 'Follow',
                      primary: !p.isFollowing,
                      onTap: _actionBusy || p.isBlocked
                          ? null
                          : () => unawaited(_toggleFollow(p)),
                    ),
                  ],
                ),
              ],
            ],
          ),
        ),
        const VoidDivider(),
        Padding(
          padding: const EdgeInsets.symmetric(
            horizontal: VoidSpacing.lg,
            vertical: VoidSpacing.lg,
          ),
          child: Row(
            children: [
              _StatCell(label: 'Posts', value: '${p.postCount}'),
              _StatCell(label: 'Followers', value: '${p.followerCount}'),
              _StatCell(label: 'Following', value: '${p.followingCount}'),
              if (!isSelf)
                _StatCell(label: 'Mutual', value: '${p.mutualGroupsCount}'),
            ],
          ),
        ),
        const VoidDivider(),
        Padding(
          padding: const EdgeInsets.fromLTRB(
            VoidSpacing.lg,
            VoidSpacing.lg,
            VoidSpacing.lg,
            VoidSpacing.sm,
          ),
          child: Text(
            'POSTS',
            style: VoidTypography.micro.copyWith(
              color: c.inkMuted,
              fontWeight: FontWeight.w600,
              letterSpacing: 0.8,
            ),
          ),
        ),
        postsAsync.when(
          loading: () => const Padding(
            padding: EdgeInsets.all(VoidSpacing.xl),
            child: Center(
              child: SizedBox(
                width: 18,
                height: 18,
                child: CircularProgressIndicator(strokeWidth: 1.6),
              ),
            ),
          ),
          error: (_, _) => Padding(
            padding: const EdgeInsets.all(VoidSpacing.lg),
            child: Text(
              'No posts available.',
              style: VoidTypography.meta.copyWith(color: c.inkMuted),
            ),
          ),
          data: (posts) {
            if (posts.isEmpty) {
              return Padding(
                padding: const EdgeInsets.all(VoidSpacing.lg),
                child: Text(
                  'No posts yet.',
                  style: VoidTypography.meta.copyWith(color: c.inkMuted),
                ),
              );
            }
            return Padding(
              padding: const EdgeInsets.fromLTRB(
                VoidSpacing.lg,
                VoidSpacing.xs,
                VoidSpacing.lg,
                VoidSpacing.xl,
              ),
              child: GridView.builder(
                shrinkWrap: true,
                physics: const NeverScrollableScrollPhysics(),
                itemCount: posts.length,
                gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: 3,
                  crossAxisSpacing: 3,
                  mainAxisSpacing: 3,
                ),
                itemBuilder: (_, index) {
                  final post = posts[index];
                  final url =
                      post.mediaUrls.isNotEmpty ? post.mediaUrls.first : null;
                  return Container(
                    color: c.surface2,
                    child: url != null
                        ? VoidNetworkImage(
                            url: url,
                            httpHeaders: authHeaders,
                            fit: BoxFit.cover,
                          )
                        : null,
                  );
                },
              ),
            );
          },
        ),
      ],
    );
  }
}

class _ProfileActionTile extends StatelessWidget {
  const _ProfileActionTile({
    required this.icon,
    required this.label,
    required this.onTap,
    this.primary = false,
  });

  final IconData icon;
  final String label;
  final VoidCallback? onTap;
  final bool primary;

  @override
  Widget build(BuildContext context) {
    final c = VoidColors.of(context);
    final enabled = onTap != null;
    final bg = primary && enabled ? c.accent : c.surface1;
    final fg = primary && enabled
        ? c.accentInk
        : (enabled ? c.inkPrimary : c.inkMuted);
    final border = primary && enabled ? c.accent : c.borderStrong;

    return Expanded(
      child: Material(
        color: bg,
        shape: RoundedRectangleBorder(
          borderRadius: VoidRadii.mdAll,
          side: BorderSide(color: border, width: 1),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap == null
              ? null
              : () {
                  HapticFeedback.selectionClick();
                  onTap!();
                },
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 10),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(icon, size: 19, color: fg),
                const SizedBox(height: 4),
                Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: VoidTypography.micro.copyWith(
                    color: fg,
                    fontSize: 10,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _StatCell extends StatelessWidget {
  const _StatCell({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final c = VoidColors.of(context);
    return Expanded(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            value,
            style: VoidTypography.title.copyWith(
              color: c.inkPrimary,
              fontFeatures: const <FontFeature>[FontFeature.tabularFigures()],
            ),
          ),
          const SizedBox(height: 2),
          Text(
            label,
            style: VoidTypography.micro.copyWith(color: c.inkMuted),
          ),
        ],
      ),
    );
  }
}
