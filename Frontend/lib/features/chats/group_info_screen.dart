import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:image_picker/image_picker.dart';

import '../../app/providers.dart';
import '../../app/theme/void_colors.dart';
import '../../app/theme/void_components.dart';
import '../../app/theme/void_typography.dart';
import '../../core/calls/webrtc_call_service.dart';
import '../../core/network/api_client.dart';
import '../../core/permissions/permission_service.dart';
import '../stories_feed/stories_feed_repository.dart';
import 'chat_models.dart';
import 'chat_repository.dart';
import 'widgets/void_active_badge.dart';

@immutable
class GroupMemberInfo {
  const GroupMemberInfo({
    required this.userId,
    required this.username,
    required this.displayName,
    required this.role,
    required this.online,
    this.avatarUrl,
    this.joinedAt = 0,
  });

  final String userId;
  final String username;
  final String displayName;
  final String? avatarUrl;
  final String role; // 'owner' | 'admin' | 'member'
  final int joinedAt;
  final bool online;

  factory GroupMemberInfo.fromJson(Map<String, dynamic> json) {
    return GroupMemberInfo(
      userId: json['userId'] as String,
      username: (json['username'] as String?) ?? '',
      displayName: (json['displayName'] as String?) ?? '',
      avatarUrl: json['avatarUrl'] as String?,
      role: (json['role'] as String?) ?? 'member',
      joinedAt: (json['joinedAt'] as num?)?.toInt() ?? 0,
      online: json['online'] as bool? ?? false,
    );
  }
}

@immutable
class GroupActiveCallInfo {
  const GroupActiveCallInfo({
    required this.callId,
    required this.mediaType,
    required this.participantCount,
  });

  final String callId;
  final CallMediaType mediaType;
  final int participantCount;

  factory GroupActiveCallInfo.fromJson(Map<String, dynamic> json) {
    final rawMedia = (json['mediaType'] as String?) ?? 'audio';
    return GroupActiveCallInfo(
      callId: json['callId'] as String,
      mediaType: rawMedia == 'video' ? CallMediaType.video : CallMediaType.audio,
      participantCount: (json['participantCount'] as num?)?.toInt() ?? 1,
    );
  }
}

@immutable
class GroupDetailsData {
  const GroupDetailsData({
    required this.id,
    required this.title,
    required this.myRole,
    required this.members,
    this.avatarUrl,
    this.activeCall,
  });

  final String id;
  final String title;
  final String? avatarUrl;
  final String myRole; // 'owner' | 'admin' | 'member'
  final List<GroupMemberInfo> members;
  final GroupActiveCallInfo? activeCall;

  bool get canManage => myRole == 'owner' || myRole == 'admin';

  factory GroupDetailsData.fromJson(Map<String, dynamic> json) {
    final conv = json['conversation'] as Map<String, dynamic>;
    final rawMembers = json['members'] as List<dynamic>? ?? const <dynamic>[];
    final rawActiveCall = json['activeCall'];
    return GroupDetailsData(
      id: conv['id'] as String,
      title: (conv['title'] as String?) ?? 'Group',
      avatarUrl: conv['avatarUrl'] as String?,
      myRole: (json['myRole'] as String?) ?? 'member',
      members: rawMembers
          .whereType<Map<String, dynamic>>()
          .map(GroupMemberInfo.fromJson)
          .toList(growable: false),
      activeCall: rawActiveCall is Map<String, dynamic>
          ? GroupActiveCallInfo.fromJson(rawActiveCall)
          : null,
    );
  }
}

/// Role hierarchy predicates reused by both UI and widget tests.
bool canPromoteMember({required String myRole, required String targetRole}) {
  return (myRole == 'owner' || myRole == 'admin') && targetRole == 'member';
}

bool canDemoteMember({required String myRole, required String targetRole}) {
  return myRole == 'owner' && targetRole == 'admin';
}

bool canKickMember({
  required String myRole,
  required String targetRole,
  required bool isSelf,
}) {
  if (isSelf) return false;
  if (targetRole == 'owner') return false;
  if (myRole == 'owner') return true;
  if (myRole == 'admin') return targetRole == 'member';
  return false;
}

class GroupInfoScreen extends ConsumerStatefulWidget {
  const GroupInfoScreen({
    super.key,
    required this.conversationId,
    this.detailsLoader,
  });

  final String conversationId;
  final Future<GroupDetailsData> Function()? detailsLoader;

  @override
  ConsumerState<GroupInfoScreen> createState() => _GroupInfoScreenState();
}

class _GroupInfoScreenState extends ConsumerState<GroupInfoScreen> {
  final _picker = ImagePicker();
  GroupDetailsData? _details;
  bool _loading = true;
  bool _busy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    unawaited(_loadDetails());
  }

  Future<void> _loadDetails() async {
    setState(() {
      _loading = _details == null;
      _error = null;
    });
    try {
      final data = widget.detailsLoader != null
          ? await widget.detailsLoader!()
          : await _fetchFromApi();
      if (!mounted) return;
      setState(() {
        _details = data;
        _loading = false;
      });
    } catch (err) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = ApiClient.extractErrorMessage(
          err,
          fallback: 'Could not load group info.',
        );
      });
    }
  }

  Future<GroupDetailsData> _fetchFromApi() async {
    final res = await ref.read(apiClientProvider).get<Map<String, dynamic>>(
          '/api/chat/conversations/${widget.conversationId}/details',
        );
    return GroupDetailsData.fromJson(res.data!);
  }

  Future<void> _editTitle(GroupDetailsData details) async {
    final controller = TextEditingController(text: details.title);
    final nextTitle = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Rename group'),
        content: VoidTextField(
          controller: controller,
          hint: 'Group name',
          maxLength: 80,
          autofocus: true,
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: Text(
              'Cancel',
              style: TextStyle(color: VoidColors.of(ctx).inkSecondary),
            ),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(controller.text.trim()),
            child: Text(
              'Save',
              style: TextStyle(color: VoidColors.of(ctx).inkPrimary),
            ),
          ),
        ],
      ),
    );
    controller.dispose();
    if (nextTitle == null || nextTitle.isEmpty || nextTitle == details.title) {
      return;
    }

    setState(() => _busy = true);
    try {
      await ref.read(apiClientProvider).patch<Map<String, dynamic>>(
        '/api/chat/conversations/${widget.conversationId}',
        data: <String, dynamic>{'title': nextTitle},
      );
      unawaited(ref.read(chatRepositoryProvider).syncConversations());
      await _loadDetails();
    } catch (err) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(ApiClient.extractErrorMessage(err))),
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _updateGroupIcon() async {
    final source = await showModalBottomSheet<ImageSource>(
      context: context,
      builder: (ctx) => SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const VoidSheetHeader(title: 'Group photo'),
            ListTile(
              leading: const Icon(Icons.camera_alt_outlined, size: 20),
              title: const Text('Take photo'),
              onTap: () => Navigator.of(ctx).pop(ImageSource.camera),
            ),
            ListTile(
              leading: const Icon(Icons.photo_library_outlined, size: 20),
              title: const Text('Choose from gallery'),
              onTap: () => Navigator.of(ctx).pop(ImageSource.gallery),
            ),
            const SizedBox(height: VoidSpacing.xs),
          ],
        ),
      ),
    );
    if (source == null || !mounted) return;

    final bool allowed;
    if (source == ImageSource.camera) {
      allowed = await VoidPermissionService.ensureCamera(context);
    } else {
      allowed = await VoidPermissionService.ensureGallery(context);
    }
    if (!allowed || !mounted) return;

    final picked = await _picker.pickImage(source: source);
    if (picked == null || !mounted) return;

    setState(() => _busy = true);
    try {
      final uploaded = await ref
          .read(storiesFeedRepositoryProvider)
          .uploadPublicImage(picked.path, isAvatar: true);
      await ref.read(apiClientProvider).patch<Map<String, dynamic>>(
        '/api/chat/conversations/${widget.conversationId}',
        data: <String, dynamic>{'avatarUrl': uploaded.url},
      );
      unawaited(ref.read(chatRepositoryProvider).syncConversations());
      await _loadDetails();
    } catch (err) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(ApiClient.extractErrorMessage(err))),
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _openAddMembersSheet(GroupDetailsData details) async {
    final existingIds = details.members.map((m) => m.userId).toSet();
    final searchController = TextEditingController();
    Timer? debounce;
    var results = const <UserSearchResult>[];
    final selected = <String, UserSearchResult>{};
    var searching = false;
    var adding = false;

    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheetState) {
          final c = VoidColors.of(ctx);
          final authHeaders = ref.read(authHeadersProvider).asData?.value;

          void onChanged(String value) {
            debounce?.cancel();
            final trimmed = value.trim();
            if (trimmed.isEmpty) {
              setSheetState(() {
                results = const <UserSearchResult>[];
                searching = false;
              });
              return;
            }
            debounce = Timer(const Duration(milliseconds: 260), () async {
              setSheetState(() => searching = true);
              try {
                final found =
                    await ref.read(chatRepositoryProvider).searchUsers(trimmed);
                if (!ctx.mounted) return;
                setSheetState(() {
                  results = found
                      .where((u) => !existingIds.contains(u.id))
                      .toList(growable: false);
                  searching = false;
                });
              } catch (_) {
                if (ctx.mounted) setSheetState(() => searching = false);
              }
            });
          }

          return Padding(
            padding: EdgeInsets.only(
              bottom: MediaQuery.of(ctx).viewInsets.bottom,
            ),
            child: SafeArea(
              top: false,
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  maxHeight: MediaQuery.of(ctx).size.height * 0.72,
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const VoidSheetHeader(title: 'Add members'),
                    Padding(
                      padding: const EdgeInsets.all(VoidSpacing.lg),
                      child: VoidTextField(
                        controller: searchController,
                        hint: 'Search by @username',
                        prefixIcon: Icons.search_rounded,
                        autofocus: true,
                        onChanged: onChanged,
                      ),
                    ),
                    const VoidDivider(),
                    Flexible(
                      child: searching
                          ? const Padding(
                              padding: EdgeInsets.all(VoidSpacing.xl),
                              child: CircularProgressIndicator(strokeWidth: 1.8),
                            )
                          : results.isEmpty
                              ? Padding(
                                  padding: const EdgeInsets.all(VoidSpacing.xl),
                                  child: Text(
                                    searchController.text.trim().isEmpty
                                        ? 'Type a @username to add members'
                                        : 'No matching users',
                                    style: VoidTypography.meta.copyWith(
                                      color: c.inkMuted,
                                    ),
                                  ),
                                )
                              : ListView.separated(
                                  shrinkWrap: true,
                                  itemCount: results.length,
                                  separatorBuilder: (_, _) =>
                                      const VoidDivider(indent: 68),
                                  itemBuilder: (_, index) {
                                    final u = results[index];
                                    final picked = selected.containsKey(u.id);
                                    return ListTile(
                                      leading: VoidAvatar(
                                        displayName: u.displayName,
                                        imageUrl: u.avatarUrl,
                                        httpHeaders: authHeaders,
                                        size: 38,
                                      ),
                                      title: Text(u.displayName),
                                      subtitle: Text('@${u.username}'),
                                      trailing: Icon(
                                        picked
                                            ? Icons.check_circle_rounded
                                            : Icons.circle_outlined,
                                        color: picked ? c.inkPrimary : c.inkMuted,
                                        size: 20,
                                      ),
                                      onTap: () {
                                        setSheetState(() {
                                          if (picked) {
                                            selected.remove(u.id);
                                          } else {
                                            selected[u.id] = u;
                                          }
                                        });
                                      },
                                    );
                                  },
                                ),
                    ),
                    Padding(
                      padding: const EdgeInsets.all(VoidSpacing.lg),
                      child: VoidButton(
                        label: 'Add (${selected.length})',
                        isLoading: adding,
                        onPressed: selected.isEmpty
                            ? null
                            : () async {
                                setSheetState(() => adding = true);
                                try {
                                  await ref
                                      .read(apiClientProvider)
                                      .post<Map<String, dynamic>>(
                                        '/api/chat/conversations/${widget.conversationId}/members',
                                        data: <String, dynamic>{
                                          'userIds': selected.keys
                                              .toList(growable: false),
                                        },
                                      );
                                  if (ctx.mounted) Navigator.of(ctx).pop();
                                  await _loadDetails();
                                } catch (err) {
                                  setSheetState(() => adding = false);
                                  if (ctx.mounted) {
                                    ScaffoldMessenger.of(ctx).showSnackBar(
                                      SnackBar(
                                        content: Text(
                                          ApiClient.extractErrorMessage(err),
                                        ),
                                      ),
                                    );
                                  }
                                }
                              },
                      ),
                    ),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );

    debounce?.cancel();
    searchController.dispose();
  }

  void _showMemberActions(
    GroupDetailsData details,
    GroupMemberInfo member,
    String? selfId,
  ) {
    final isSelf = selfId != null && member.userId == selfId;
    final allowPromote = canPromoteMember(
      myRole: details.myRole,
      targetRole: member.role,
    );
    final allowDemote = canDemoteMember(
      myRole: details.myRole,
      targetRole: member.role,
    );
    final allowKick = canKickMember(
      myRole: details.myRole,
      targetRole: member.role,
      isSelf: isSelf,
    );

    showModalBottomSheet<void>(
      context: context,
      builder: (ctx) => SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            VoidSheetHeader(
              title: member.displayName,
              subtitle: '@${member.username}',
            ),
            ListTile(
              leading: const Icon(Icons.person_outline_rounded, size: 20),
              title: const Text('View Profile'),
              onTap: () {
                Navigator.of(ctx).pop();
                context.push('/user/${member.userId}');
              },
            ),
            if (allowPromote)
              ListTile(
                leading: const Icon(Icons.shield_outlined, size: 20),
                title: const Text('Make Admin'),
                onTap: () {
                  Navigator.of(ctx).pop();
                  unawaited(_updateRole(member.userId, 'admin'));
                },
              ),
            if (allowDemote)
              ListTile(
                leading: const Icon(Icons.remove_moderator_outlined, size: 20),
                title: const Text('Remove Admin'),
                onTap: () {
                  Navigator.of(ctx).pop();
                  unawaited(_updateRole(member.userId, 'member'));
                },
              ),
            if (allowKick)
              ListTile(
                leading: Icon(
                  Icons.person_remove_outlined,
                  size: 20,
                  color: VoidColors.of(ctx).destructive,
                ),
                title: Text(
                  'Remove from Group',
                  style: TextStyle(color: VoidColors.of(ctx).destructive),
                ),
                onTap: () {
                  Navigator.of(ctx).pop();
                  unawaited(_removeMember(member.userId));
                },
              ),
            const SizedBox(height: VoidSpacing.xs),
          ],
        ),
      ),
    );
  }

  Future<void> _updateRole(String targetUserId, String role) async {
    setState(() => _busy = true);
    try {
      await ref.read(apiClientProvider).patch<Map<String, dynamic>>(
        '/api/chat/conversations/${widget.conversationId}/members/$targetUserId/role',
        data: <String, dynamic>{'role': role},
      );
      await _loadDetails();
    } catch (err) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(ApiClient.extractErrorMessage(err))),
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _removeMember(String targetUserId) async {
    setState(() => _busy = true);
    try {
      await ref.read(apiClientProvider).delete<Map<String, dynamic>>(
            '/api/chat/conversations/${widget.conversationId}/members/$targetUserId',
          );
      await _loadDetails();
    } catch (err) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(ApiClient.extractErrorMessage(err))),
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _confirmLeaveGroup(String? selfId) async {
    if (selfId == null) return;
    final c = VoidColors.of(context);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Leave group?'),
        content: const Text(
          'You will stop receiving new messages from this group.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: Text('Cancel', style: TextStyle(color: c.inkSecondary)),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: Text('Leave', style: TextStyle(color: c.destructive)),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    setState(() => _busy = true);
    try {
      await ref.read(apiClientProvider).delete<Map<String, dynamic>>(
            '/api/chat/conversations/${widget.conversationId}/members/$selfId',
          );
      await ref.read(chatRepositoryProvider).syncConversations();
      if (mounted) context.go('/chats');
    } catch (err) {
      if (mounted) {
        setState(() => _busy = false);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(ApiClient.extractErrorMessage(err))),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = VoidColors.of(context);
    final selfId = ref.watch(authStateProvider).session?.userId;
    final authHeaders = ref.watch(authHeadersProvider).asData?.value;

    return Scaffold(
      appBar: AppBar(
        leading: VoidIconButton(
          icon: Icons.arrow_back_rounded,
          onPressed: () => context.pop(),
        ),
        title: const Text('Group info'),
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator(strokeWidth: 1.8))
          : _error != null || _details == null
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(VoidSpacing.xxl),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          _error ?? 'Group unavailable',
                          style: VoidTypography.meta.copyWith(
                            color: c.inkSecondary,
                          ),
                        ),
                        const SizedBox(height: VoidSpacing.md),
                        VoidButton(
                          label: 'Retry',
                          expanded: false,
                          compact: true,
                          onPressed: _loadDetails,
                        ),
                      ],
                    ),
                  ),
                )
              : RefreshIndicator(
                  color: c.inkPrimary,
                  backgroundColor: c.surface1,
                  onRefresh: _loadDetails,
                  child: ListView(
                    children: [
                      if (_busy)
                        const LinearProgressIndicator(minHeight: 1.5),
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
                              onTap: _details!.canManage && !_busy
                                  ? () => unawaited(_updateGroupIcon())
                                  : null,
                              child: Stack(
                                clipBehavior: Clip.none,
                                children: [
                                  VoidAvatar(
                                    displayName: _details!.title,
                                    imageUrl: _details!.avatarUrl,
                                    httpHeaders: authHeaders,
                                    size: 84,
                                    isGroup: true,
                                  ),
                                  if (_details!.canManage)
                                    Positioned(
                                      right: -2,
                                      bottom: -2,
                                      child: Container(
                                        width: 26,
                                        height: 26,
                                        decoration: BoxDecoration(
                                          color: c.accent,
                                          shape: BoxShape.circle,
                                          border: Border.all(
                                            color: c.canvas,
                                            width: 2,
                                          ),
                                        ),
                                        child: Icon(
                                          Icons.camera_alt_outlined,
                                          size: 13,
                                          color: c.accentInk,
                                        ),
                                      ),
                                    ),
                                ],
                              ),
                            ),
                            const SizedBox(height: VoidSpacing.lg),
                            Row(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                Flexible(
                                  child: Text(
                                    _details!.title,
                                    style: VoidTypography.display.copyWith(
                                      color: c.inkPrimary,
                                      fontSize: 22,
                                    ),
                                    textAlign: TextAlign.center,
                                  ),
                                ),
                                if (_details!.canManage) ...[
                                  const SizedBox(width: VoidSpacing.xs),
                                  VoidIconButton(
                                    icon: Icons.edit_outlined,
                                    size: 32,
                                    iconSize: 16,
                                    tooltip: 'Rename group',
                                    onPressed: _busy
                                        ? null
                                        : () => unawaited(_editTitle(_details!)),
                                  ),
                                ],
                              ],
                            ),
                            const SizedBox(height: 4),
                            Text(
                              '${_details!.members.length} members · End-to-end encrypted',
                              style: VoidTypography.meta.copyWith(
                                color: c.inkSecondary,
                              ),
                            ),
                            const SizedBox(height: VoidSpacing.lg),
                            Builder(
                              builder: (context) {
                                final groupCallState =
                                    ref.watch(groupCallControllerProvider);
                                final liveBanner = groupCallState
                                        .activeCallsByConversation[
                                    widget.conversationId];
                                final detailsCall = _details!.activeCall;
                                final activeCallId =
                                    liveBanner?.callId ?? detailsCall?.callId;
                                final activeMedia = liveBanner?.mediaType ??
                                    detailsCall?.mediaType ??
                                    CallMediaType.audio;
                                final activeCount =
                                    liveBanner?.participantCount ??
                                        detailsCall?.participantCount ??
                                        0;

                                return Column(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    if (activeCallId != null &&
                                        !groupCallState.isActive) ...[
                                      Container(
                                        margin: const EdgeInsets.only(
                                          bottom: VoidSpacing.md,
                                        ),
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: VoidSpacing.md,
                                          vertical: VoidSpacing.sm,
                                        ),
                                        decoration: BoxDecoration(
                                          color: c.surface1,
                                          borderRadius: VoidRadii.mdAll,
                                          border: Border.all(
                                            color: c.borderStrong,
                                          ),
                                        ),
                                        child: Row(
                                          children: [
                                            const VoidActiveBadge(size: 11),
                                            const SizedBox(
                                              width: VoidSpacing.sm,
                                            ),
                                            Expanded(
                                              child: Text(
                                                '${activeMedia == CallMediaType.video ? 'Video' : 'Voice'} call active · $activeCount joined',
                                                maxLines: 1,
                                                overflow: TextOverflow.ellipsis,
                                                style: VoidTypography.micro
                                                    .copyWith(
                                                  color: c.inkPrimary,
                                                  fontWeight: FontWeight.w600,
                                                ),
                                              ),
                                            ),
                                            const SizedBox(
                                              width: VoidSpacing.sm,
                                            ),
                                            VoidButton(
                                              label: 'Join',
                                              compact: true,
                                              expanded: false,
                                              onPressed: () async {
                                                final bool ok;
                                                if (activeMedia ==
                                                    CallMediaType.video) {
                                                  ok = await VoidPermissionService
                                                      .ensureCameraAndMic(
                                                    context,
                                                  );
                                                } else {
                                                  ok = await VoidPermissionService
                                                      .ensureMicrophone(
                                                    context,
                                                  );
                                                }
                                                if (!ok || !mounted) return;
                                                await ref
                                                    .read(
                                                      groupCallControllerProvider
                                                          .notifier,
                                                    )
                                                    .joinGroupCall(
                                                      callId: activeCallId,
                                                      conversationId: widget
                                                          .conversationId,
                                                      groupTitle:
                                                          _details!.title,
                                                      mediaType: activeMedia,
                                                    );
                                              },
                                            ),
                                          ],
                                        ),
                                      ),
                                    ],
                                    Wrap(
                                      spacing: VoidSpacing.sm,
                                      runSpacing: VoidSpacing.sm,
                                      alignment: WrapAlignment.center,
                                      children: [
                                        VoidButton(
                                          label: 'Voice',
                                          variant: VoidButtonVariant.secondary,
                                          icon: Icons.call_outlined,
                                          compact: true,
                                          expanded: false,
                                          onPressed: _busy
                                              ? null
                                              : () async {
                                                  final ok =
                                                      await VoidPermissionService
                                                          .ensureMicrophone(
                                                    context,
                                                  );
                                                  if (!ok || !mounted) return;
                                                  await ref
                                                      .read(
                                                        groupCallControllerProvider
                                                            .notifier,
                                                      )
                                                      .startGroupCall(
                                                        conversationId: widget
                                                            .conversationId,
                                                        groupTitle:
                                                            _details!.title,
                                                        mediaType:
                                                            CallMediaType.audio,
                                                      );
                                                },
                                        ),
                                        VoidButton(
                                          label: 'Video',
                                          variant: VoidButtonVariant.secondary,
                                          icon: Icons.videocam_outlined,
                                          compact: true,
                                          expanded: false,
                                          onPressed: _busy
                                              ? null
                                              : () async {
                                                  final ok =
                                                      await VoidPermissionService
                                                          .ensureCameraAndMic(
                                                    context,
                                                  );
                                                  if (!ok || !mounted) return;
                                                  await ref
                                                      .read(
                                                        groupCallControllerProvider
                                                            .notifier,
                                                      )
                                                      .startGroupCall(
                                                        conversationId: widget
                                                            .conversationId,
                                                        groupTitle:
                                                            _details!.title,
                                                        mediaType:
                                                            CallMediaType.video,
                                                      );
                                                },
                                        ),
                                        if (_details!.canManage)
                                          VoidButton(
                                            label: 'Add members',
                                            variant:
                                                VoidButtonVariant.secondary,
                                            icon: Icons.person_add_alt_1_outlined,
                                            compact: true,
                                            expanded: false,
                                            onPressed: _busy
                                                ? null
                                                : () => unawaited(
                                                      _openAddMembersSheet(
                                                        _details!,
                                                      ),
                                                    ),
                                          ),
                                      ],
                                    ),
                                  ],
                                );
                              },
                            ),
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
                          'MEMBERS',
                          style: VoidTypography.micro.copyWith(
                            color: c.inkMuted,
                            fontWeight: FontWeight.w600,
                            letterSpacing: 0.8,
                          ),
                        ),
                      ),
                      for (var i = 0; i < _details!.members.length; i++) ...[
                        if (i > 0) const VoidDivider(indent: 72),
                        _MemberRow(
                          member: _details!.members[i],
                          isSelf: selfId == _details!.members[i].userId,
                          httpHeaders: authHeaders,
                          onTap: () =>
                              context.push('/user/${_details!.members[i].userId}'),
                          onMore: () {
                            HapticFeedback.selectionClick();
                            _showMemberActions(
                              _details!,
                              _details!.members[i],
                              selfId,
                            );
                          },
                        ),
                      ],
                      const VoidDivider(),
                      Padding(
                        padding: const EdgeInsets.all(VoidSpacing.lg),
                        child: VoidButton(
                          label: 'Leave group',
                          variant: VoidButtonVariant.destructive,
                          icon: Icons.logout_rounded,
                          onPressed: _busy
                              ? null
                              : () => unawaited(_confirmLeaveGroup(selfId)),
                        ),
                      ),
                    ],
                  ),
                ),
    );
  }
}

class _MemberRow extends StatelessWidget {
  const _MemberRow({
    required this.member,
    required this.isSelf,
    required this.httpHeaders,
    required this.onTap,
    required this.onMore,
  });

  final GroupMemberInfo member;
  final bool isSelf;
  final Map<String, String>? httpHeaders;
  final VoidCallback onTap;
  final VoidCallback onMore;

  @override
  Widget build(BuildContext context) {
    final c = VoidColors.of(context);
    final roleLabel = switch (member.role) {
      'owner' => 'OWNER',
      'admin' => 'ADMIN',
      _ => null,
    };

    return InkWell(
      onTap: onTap,
      onLongPress: onMore,
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: VoidSpacing.lg,
          vertical: VoidSpacing.md,
        ),
        child: Row(
          children: [
            VoidAvatarWithPresence(
              displayName: member.displayName,
              imageUrl: member.avatarUrl,
              httpHeaders: httpHeaders,
              size: 42,
              isActive: member.online,
              showPresence: true,
            ),
            const SizedBox(width: VoidSpacing.md),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Flexible(
                        child: Text(
                          isSelf
                              ? '${member.displayName} (You)'
                              : member.displayName,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: VoidTypography.body.copyWith(
                            color: c.inkPrimary,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ),
                      if (roleLabel != null) ...[
                        const SizedBox(width: VoidSpacing.sm),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 6,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color: c.surface2,
                            borderRadius: VoidRadii.xs == 6
                                ? const BorderRadius.all(Radius.circular(5))
                                : VoidRadii.smAll,
                            border: Border.all(
                              color: member.role == 'owner'
                                  ? c.borderStrong
                                  : c.border,
                            ),
                          ),
                          child: Text(
                            roleLabel,
                            style: VoidTypography.micro.copyWith(
                              color: member.role == 'owner'
                                  ? c.inkPrimary
                                  : c.inkSecondary,
                              fontSize: 9,
                              fontWeight: FontWeight.w700,
                              letterSpacing: 0.6,
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                  Text(
                    '@${member.username}',
                    style: VoidTypography.meta.copyWith(color: c.inkSecondary),
                  ),
                ],
              ),
            ),
            VoidIconButton(
              icon: Icons.more_horiz_rounded,
              size: 34,
              iconSize: 18,
              color: c.inkMuted,
              onPressed: onMore,
            ),
          ],
        ),
      ),
    );
  }
}
