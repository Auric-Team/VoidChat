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

@immutable
class CallHistoryItem {
  const CallHistoryItem({
    required this.id,
    required this.callId,
    required this.peerId,
    required this.peerUsername,
    required this.peerDisplayName,
    required this.mediaType,
    required this.direction,
    required this.outcome,
    required this.durationSeconds,
    required this.startedAt,
    this.peerAvatarUrl,
    this.conversationId,
  });

  final String id;
  final String callId;
  final String peerId;
  final String peerUsername;
  final String peerDisplayName;
  final String? peerAvatarUrl;
  final String? conversationId;
  final String mediaType; // 'audio' | 'video'
  final String direction; // 'outgoing' | 'incoming'
  final String outcome; // 'completed' | 'missed' | 'declined' | 'cancelled' | 'busy'
  final int durationSeconds;
  final int startedAt;

  bool get isVideo => mediaType == 'video';
  bool get isOutgoing => direction == 'outgoing';
  bool get isMissed =>
      !isOutgoing && (outcome == 'missed' || outcome == 'cancelled');

  String get formattedDuration {
    final mins = (durationSeconds ~/ 60).toString().padLeft(2, '0');
    final secs = (durationSeconds % 60).toString().padLeft(2, '0');
    return '$mins:$secs';
  }

  String get subtitle {
    if (isMissed) return isVideo ? 'Missed video' : 'Missed voice';
    final dir = isOutgoing ? 'Outgoing' : 'Incoming';
    if (outcome == 'completed' && durationSeconds > 0) {
      return '$dir · $formattedDuration';
    }
    return switch (outcome) {
      'declined' => '$dir · Declined',
      'cancelled' => isOutgoing ? 'Cancelled' : 'Missed',
      'busy' => 'Busy',
      'missed' => 'Unanswered',
      _ => dir,
    };
  }

  factory CallHistoryItem.fromJson(Map<String, dynamic> json) {
    final peer = json['peer'] as Map<String, dynamic>? ?? const <String, dynamic>{};
    return CallHistoryItem(
      id: (json['id'] as String?) ?? '',
      callId: (json['callId'] as String?) ?? '',
      peerId: (peer['id'] as String?) ?? '',
      peerUsername: (peer['username'] as String?) ?? '',
      peerDisplayName: (peer['displayName'] as String?) ??
          (peer['username'] as String?) ??
          'User',
      peerAvatarUrl: peer['avatarUrl'] as String?,
      conversationId: json['conversationId'] as String?,
      mediaType: (json['mediaType'] as String?) ?? 'audio',
      direction: (json['direction'] as String?) ?? 'incoming',
      outcome: (json['outcome'] as String?) ?? 'missed',
      durationSeconds: (json['durationSeconds'] as num?)?.toInt() ?? 0,
      startedAt: (json['startedAt'] as num?)?.toInt() ?? 0,
    );
  }
}

class CallHistoryScreen extends ConsumerStatefulWidget {
  const CallHistoryScreen({
    super.key,
    this.loaderOverride,
    this.deleteOverride,
  });

  final Future<List<CallHistoryItem>> Function(String filter)? loaderOverride;
  final Future<void> Function(String id)? deleteOverride;

  @override
  ConsumerState<CallHistoryScreen> createState() => _CallHistoryScreenState();
}

class _CallHistoryScreenState extends ConsumerState<CallHistoryScreen> {
  String _filter = 'all'; // 'all' | 'missed'
  List<CallHistoryItem> _items = const <CallHistoryItem>[];
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final List<CallHistoryItem> data;
      if (widget.loaderOverride != null) {
        data = await widget.loaderOverride!(_filter);
      } else {
        final res = await ref.read(apiClientProvider).get<Map<String, dynamic>>(
          '/api/calls/history',
          queryParameters: <String, dynamic>{'filter': _filter, 'limit': 50},
        );
        final raw = res.data?['calls'] as List<dynamic>? ??
            res.data?['history'] as List<dynamic>? ??
            const <dynamic>[];
        data = raw
            .whereType<Map<String, dynamic>>()
            .map(CallHistoryItem.fromJson)
            .toList(growable: false);
      }
      if (!mounted) return;
      setState(() {
        _items = data;
        _loading = false;
      });
    } catch (err) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = ApiClient.extractErrorMessage(
          err,
          fallback: 'Could not load call history.',
        );
      });
    }
  }

  void _setFilter(String filter) {
    if (_filter == filter) return;
    HapticFeedback.selectionClick();
    setState(() => _filter = filter);
    unawaited(_load());
  }

  Future<void> _deleteItem(CallHistoryItem item) async {
    final prev = _items;
    setState(() {
      _items = _items.where((x) => x.id != item.id).toList(growable: false);
    });
    try {
      if (widget.deleteOverride != null) {
        await widget.deleteOverride!(item.id);
      } else {
        await ref
            .read(apiClientProvider)
            .delete<Map<String, dynamic>>('/api/calls/history/${item.id}');
      }
    } catch (err) {
      if (mounted) {
        setState(() => _items = prev);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(ApiClient.extractErrorMessage(err))),
        );
      }
    }
  }

  Future<void> _startCall(CallHistoryItem item, CallMediaType mediaType) async {
    if (item.peerId.isEmpty) return;
    final bool ok;
    if (mediaType == CallMediaType.video) {
      ok = await VoidPermissionService.ensureCameraAndMic(context);
    } else {
      ok = await VoidPermissionService.ensureMicrophone(context);
    }
    if (!ok || !mounted) return;
    await ref.read(callControllerProvider.notifier).startCall(
          peer: CallPeer(
            id: item.peerId,
            username: item.peerUsername,
            displayName: item.peerDisplayName,
            avatarUrl: item.peerAvatarUrl,
          ),
          mediaType: mediaType,
          conversationId: item.conversationId,
        );
  }

  Widget _buildSegmentedFilter(VoidColors c) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        VoidSpacing.lg,
        VoidSpacing.sm,
        VoidSpacing.lg,
        VoidSpacing.md,
      ),
      child: Container(
        padding: const EdgeInsets.all(3),
        decoration: BoxDecoration(
          color: c.surface2,
          borderRadius: VoidRadii.pillAll,
          border: Border.all(color: c.border),
        ),
        child: Row(
          children: [
            _FilterPill(
              label: 'All',
              active: _filter == 'all',
              onTap: () => _setFilter('all'),
            ),
            _FilterPill(
              label: 'Missed',
              active: _filter == 'missed',
              onTap: () => _setFilter('missed'),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = VoidColors.of(context);
    final authHeaders = ref.watch(authHeadersProvider).asData?.value;

    return Scaffold(
      appBar: AppBar(
        leading: VoidIconButton(
          icon: Icons.arrow_back_rounded,
          onPressed: () => context.pop(),
        ),
        title: const Text('Calls'),
      ),
      body: Column(
        children: [
          _buildSegmentedFilter(c),
          const VoidDivider(),
          Expanded(
            child: _loading
                ? const Center(
                    child: CircularProgressIndicator(strokeWidth: 1.8),
                  )
                : _error != null
                    ? Center(
                        child: Padding(
                          padding: const EdgeInsets.all(VoidSpacing.xxl),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                _error!,
                                style: VoidTypography.meta.copyWith(
                                  color: c.inkSecondary,
                                ),
                              ),
                              const SizedBox(height: VoidSpacing.md),
                              VoidButton(
                                label: 'Retry',
                                compact: true,
                                expanded: false,
                                onPressed: _load,
                              ),
                            ],
                          ),
                        ),
                      )
                    : _items.isEmpty
                        ? RefreshIndicator(
                            color: c.inkPrimary,
                            backgroundColor: c.surface1,
                            onRefresh: _load,
                            child: ListView(
                              physics: const AlwaysScrollableScrollPhysics(),
                              children: [
                                SizedBox(
                                  height:
                                      MediaQuery.of(context).size.height * 0.56,
                                  child: Center(
                                    child: Column(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Icon(
                                          _filter == 'missed'
                                              ? Icons.call_missed_rounded
                                              : Icons.call_outlined,
                                          size: 28,
                                          color: c.inkMuted,
                                        ),
                                        const SizedBox(height: VoidSpacing.md),
                                        Text(
                                          _filter == 'missed'
                                              ? 'No missed calls'
                                              : 'No recent calls',
                                          style: VoidTypography.title.copyWith(
                                            color: c.inkPrimary,
                                          ),
                                        ),
                                        const SizedBox(height: 4),
                                        Text(
                                          'Encrypted voice & video calls appear here.',
                                          style: VoidTypography.meta.copyWith(
                                            color: c.inkMuted,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          )
                        : RefreshIndicator(
                            color: c.inkPrimary,
                            backgroundColor: c.surface1,
                            onRefresh: _load,
                            child: ListView.separated(
                              physics: const AlwaysScrollableScrollPhysics(),
                              itemCount: _items.length,
                              separatorBuilder: (_, _) =>
                                  const VoidDivider(indent: 72),
                              itemBuilder: (_, index) {
                                final item = _items[index];
                                final iconColor =
                                    item.isMissed ? c.destructive : c.inkMuted;
                                final dirIcon = item.isMissed
                                    ? Icons.call_missed_rounded
                                    : (item.isOutgoing
                                        ? Icons.call_made_rounded
                                        : Icons.call_received_rounded);

                                return Dismissible(
                                  key: ValueKey<String>(item.id),
                                  direction: DismissDirection.endToStart,
                                  background: Container(
                                    color: c.destructive,
                                    alignment: Alignment.centerRight,
                                    padding: const EdgeInsets.only(right: 20),
                                    child: const Icon(
                                      Icons.delete_outline_rounded,
                                      color: Colors.white,
                                    ),
                                  ),
                                  onDismissed: (_) =>
                                      unawaited(_deleteItem(item)),
                                  child: InkWell(
                                    onTap: () => unawaited(
                                      _startCall(
                                        item,
                                        item.isVideo
                                            ? CallMediaType.video
                                            : CallMediaType.audio,
                                      ),
                                    ),
                                    onLongPress: () =>
                                        unawaited(_deleteItem(item)),
                                    child: Padding(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: VoidSpacing.lg,
                                        vertical: VoidSpacing.md,
                                      ),
                                      child: Row(
                                        children: [
                                          GestureDetector(
                                            onTap: item.peerId.isEmpty
                                                ? null
                                                : () => context.push(
                                                      '/user/${item.peerId}',
                                                    ),
                                            child: VoidAvatar(
                                              displayName: item.peerDisplayName,
                                              imageUrl: item.peerAvatarUrl,
                                              httpHeaders: authHeaders,
                                              size: 44,
                                              showOnlineIndicator: false,
                                            ),
                                          ),
                                          const SizedBox(width: VoidSpacing.md),
                                          Expanded(
                                            child: Column(
                                              crossAxisAlignment:
                                                  CrossAxisAlignment.start,
                                              children: [
                                                Text(
                                                  item.peerDisplayName,
                                                  maxLines: 1,
                                                  overflow:
                                                      TextOverflow.ellipsis,
                                                  style: VoidTypography.body
                                                      .copyWith(
                                                    color: item.isMissed
                                                        ? c.destructive
                                                        : c.inkPrimary,
                                                    fontWeight: FontWeight.w600,
                                                  ),
                                                ),
                                                const SizedBox(height: 2),
                                                Row(
                                                  children: [
                                                    Icon(
                                                      dirIcon,
                                                      size: 13,
                                                      color: iconColor,
                                                    ),
                                                    const SizedBox(width: 4),
                                                    Flexible(
                                                      child: Text(
                                                        item.subtitle,
                                                        maxLines: 1,
                                                        overflow: TextOverflow
                                                            .ellipsis,
                                                        style: VoidTypography
                                                            .micro
                                                            .copyWith(
                                                          color: iconColor,
                                                          fontFeatures: const <FontFeature>[
                                                            FontFeature
                                                                .tabularFigures(),
                                                          ],
                                                        ),
                                                      ),
                                                    ),
                                                    const SizedBox(width: 6),
                                                    Text(
                                                      '· ${ChatTimeFormat.listTimestamp(item.startedAt)}',
                                                      style: VoidTypography
                                                          .micro
                                                          .copyWith(
                                                        color: c.inkMuted,
                                                      ),
                                                    ),
                                                  ],
                                                ),
                                              ],
                                            ),
                                          ),
                                          VoidIconButton(
                                            icon: Icons.call_outlined,
                                            size: 34,
                                            iconSize: 18,
                                            tooltip: 'Voice call',
                                            onPressed: () => unawaited(
                                              _startCall(
                                                item,
                                                CallMediaType.audio,
                                              ),
                                            ),
                                          ),
                                          VoidIconButton(
                                            icon: Icons.videocam_outlined,
                                            size: 34,
                                            iconSize: 19,
                                            tooltip: 'Video call',
                                            onPressed: () => unawaited(
                                              _startCall(
                                                item,
                                                CallMediaType.video,
                                              ),
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                                );
                              },
                            ),
                          ),
          ),
        ],
      ),
    );
  }
}

class _FilterPill extends StatelessWidget {
  const _FilterPill({
    required this.label,
    required this.active,
    required this.onTap,
  });

  final String label;
  final bool active;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = VoidColors.of(context);
    return Expanded(
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 160),
          padding: const EdgeInsets.symmetric(vertical: 8),
          decoration: BoxDecoration(
            color: active ? c.accent : Colors.transparent,
            borderRadius: VoidRadii.pillAll,
          ),
          alignment: Alignment.center,
          child: Text(
            label,
            style: VoidTypography.micro.copyWith(
              color: active ? c.accentInk : c.inkSecondary,
              fontWeight: active ? FontWeight.w700 : FontWeight.w500,
              fontSize: 12,
            ),
          ),
        ),
      ),
    );
  }
}
