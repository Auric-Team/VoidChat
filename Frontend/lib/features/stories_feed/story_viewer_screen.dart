import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../app/providers.dart';
import '../../app/theme/void_colors.dart';
import '../../app/theme/void_components.dart';
import '../../app/theme/void_typography.dart';
import '../chats/chat_models.dart';
import 'stories_feed_repository.dart';

class StoryViewerScreen extends ConsumerStatefulWidget {
  const StoryViewerScreen({
    super.key,
    required this.groups,
    this.initialGroupIndex = 0,
  });

  final List<StoryGroup> groups;
  final int initialGroupIndex;

  @override
  ConsumerState<StoryViewerScreen> createState() => _StoryViewerScreenState();
}

class _StoryViewerScreenState extends ConsumerState<StoryViewerScreen>
    with SingleTickerProviderStateMixin {
  static const Duration _storyDuration = Duration(seconds: 5);

  late int _groupIndex = widget.initialGroupIndex.clamp(0, widget.groups.length - 1);
  int _storyIndex = 0;
  bool _paused = false;

  late final AnimationController _progressController = AnimationController(
    vsync: this,
    duration: _storyDuration,
  )..addStatusListener((status) {
      if (status == AnimationStatus.completed) {
        _nextStory();
      }
    });

  StoryGroup get _currentGroup => widget.groups[_groupIndex];
  StoryItem get _currentStory => _currentGroup.stories[_storyIndex];

  @override
  void initState() {
    super.initState();
    _startCurrent();
  }

  @override
  void dispose() {
    _progressController.dispose();
    super.dispose();
  }

  void _startCurrent() {
    _progressController.forward(from: 0.0);
    unawaited(
      ref.read(storiesFeedRepositoryProvider).markStoryViewed(_currentStory.id),
    );
  }

  void _nextStory() {
    if (_storyIndex + 1 < _currentGroup.stories.length) {
      setState(() => _storyIndex++);
      _startCurrent();
      return;
    }
    if (_groupIndex + 1 < widget.groups.length) {
      setState(() {
        _groupIndex++;
        _storyIndex = 0;
      });
      _startCurrent();
      return;
    }
    if (mounted) Navigator.of(context).pop(true);
  }

  void _prevStory() {
    if (_storyIndex > 0) {
      setState(() => _storyIndex--);
      _startCurrent();
      return;
    }
    if (_groupIndex > 0) {
      setState(() {
        _groupIndex--;
        _storyIndex = widget.groups[_groupIndex].stories.length - 1;
      });
      _startCurrent();
      return;
    }
    _startCurrent();
  }

  void _setPaused(bool value) {
    if (_paused == value) return;
    _paused = value;
    if (value) {
      _progressController.stop();
    } else {
      _progressController.forward();
    }
  }

  Future<void> _openViewersSheet(StoryItem story) async {
    _setPaused(true);
    final authHeaders = ref.read(authHeadersProvider).asData?.value;
    await showModalBottomSheet<void>(
      context: context,
      builder: (ctx) => SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            VoidSheetHeader(
              title: 'Viewers',
              subtitle: '${story.viewCount ?? 0} views',
            ),
            FutureBuilder<List<StoryViewer>>(
              future: ref
                  .read(storiesFeedRepositoryProvider)
                  .fetchStoryViewers(story.id),
              builder: (context, snapshot) {
                if (snapshot.connectionState == ConnectionState.waiting) {
                  return const Padding(
                    padding: EdgeInsets.all(VoidSpacing.xl),
                    child: CircularProgressIndicator(strokeWidth: 1.8),
                  );
                }
                final viewers = snapshot.data ?? const <StoryViewer>[];
                if (viewers.isEmpty) {
                  return Padding(
                    padding: const EdgeInsets.all(VoidSpacing.xl),
                    child: Text(
                      'No views yet.',
                      style: VoidTypography.meta.copyWith(
                        color: VoidColors.of(context).inkSecondary,
                      ),
                    ),
                  );
                }
                return ConstrainedBox(
                  constraints: const BoxConstraints(maxHeight: 320),
                  child: ListView.separated(
                    shrinkWrap: true,
                    itemCount: viewers.length,
                    separatorBuilder: (_, _) => const VoidDivider(indent: 68),
                    itemBuilder: (_, index) {
                      final v = viewers[index];
                      return ListTile(
                        onTap: () {
                          Navigator.of(ctx).pop();
                          Navigator.of(context).pop(true);
                          context.push('/user/${v.userId}');
                        },
                        leading: VoidAvatar(
                          displayName: v.displayName,
                          imageUrl: v.avatarUrl,
                          httpHeaders: authHeaders,
                          size: 36,
                        ),
                        title: Text(v.displayName),
                        subtitle: Text('@${v.username}'),
                        trailing: Text(
                          ChatTimeFormat.listTimestamp(v.viewedAt),
                          style: VoidTypography.micro.copyWith(
                            color: VoidColors.of(context).inkMuted,
                          ),
                        ),
                      );
                    },
                  ),
                );
              },
            ),
          ],
        ),
      ),
    );
    if (mounted) _setPaused(false);
  }

  Future<void> _deleteCurrent(StoryItem story) async {
    _setPaused(true);
    await ref.read(storiesFeedRepositoryProvider).deleteStory(story.id);
    if (mounted) Navigator.of(context).pop(true);
  }

  @override
  Widget build(BuildContext context) {
    final selfId = ref.watch(authStateProvider).session?.userId;
    final authHeaders = ref.watch(authHeadersProvider).asData?.value;
    final group = _currentGroup;
    final story = _currentStory;
    final isOwn = selfId == group.author.id;

    return Scaffold(
      backgroundColor: Colors.black,
      body: GestureDetector(
        onLongPressStart: (_) => _setPaused(true),
        onLongPressEnd: (_) => _setPaused(false),
        onTapUp: (details) {
          final width = MediaQuery.of(context).size.width;
          if (details.localPosition.dx < width * 0.32) {
            HapticFeedback.selectionClick();
            _prevStory();
          } else {
            HapticFeedback.selectionClick();
            _nextStory();
          }
        },
        child: Stack(
          fit: StackFit.expand,
          children: [
            VoidNetworkImage(
              url: story.mediaUrl,
              httpHeaders: authHeaders,
              fit: BoxFit.contain,
              placeholder: const Center(
                child: CircularProgressIndicator(
                  strokeWidth: 1.8,
                  valueColor: AlwaysStoppedAnimation<Color>(Colors.white70),
                ),
              ),
            ),
            SafeArea(
              child: Column(
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(
                      VoidSpacing.md,
                      VoidSpacing.sm,
                      VoidSpacing.md,
                      0,
                    ),
                    child: AnimatedBuilder(
                      animation: _progressController,
                      builder: (_, _) => Row(
                        children: List<Widget>.generate(
                          group.stories.length,
                          (i) {
                            final value = i < _storyIndex
                                ? 1.0
                                : (i == _storyIndex
                                    ? _progressController.value
                                    : 0.0);
                            return Expanded(
                              child: Padding(
                                padding: EdgeInsets.only(
                                  right: i == group.stories.length - 1 ? 0 : 4,
                                ),
                                child: ClipRRect(
                                  borderRadius: VoidRadii.pillAll,
                                  child: LinearProgressIndicator(
                                    value: value,
                                    minHeight: 2.5,
                                    backgroundColor: Colors.white24,
                                    valueColor: const AlwaysStoppedAnimation<Color>(
                                      Colors.white,
                                    ),
                                  ),
                                ),
                              ),
                            );
                          },
                        ),
                      ),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(
                      VoidSpacing.md,
                      VoidSpacing.md,
                      VoidSpacing.sm,
                      0,
                    ),
                    child: Row(
                      children: [
                        VoidAvatar(
                          displayName: group.author.displayName,
                          imageUrl: group.author.avatarUrl,
                          httpHeaders: authHeaders,
                          size: 34,
                        ),
                        const SizedBox(width: VoidSpacing.sm + 2),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                group.author.displayName,
                                style: VoidTypography.meta.copyWith(
                                  color: Colors.white,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              Text(
                                ChatTimeFormat.listTimestamp(story.createdAt),
                                style: VoidTypography.micro.copyWith(
                                  color: Colors.white70,
                                ),
                              ),
                            ],
                          ),
                        ),
                        if (isOwn)
                          IconButton(
                            icon: const Icon(
                              Icons.delete_outline_rounded,
                              color: Colors.white,
                              size: 20,
                            ),
                            onPressed: () => unawaited(_deleteCurrent(story)),
                          ),
                        IconButton(
                          icon: const Icon(
                            Icons.close_rounded,
                            color: Colors.white,
                            size: 22,
                          ),
                          onPressed: () => Navigator.of(context).pop(true),
                        ),
                      ],
                    ),
                  ),
                  const Spacer(),
                  if (story.caption != null && story.caption!.isNotEmpty)
                    Container(
                      margin: const EdgeInsets.fromLTRB(
                        VoidSpacing.lg,
                        0,
                        VoidSpacing.lg,
                        VoidSpacing.md,
                      ),
                      padding: const EdgeInsets.symmetric(
                        horizontal: VoidSpacing.lg,
                        vertical: VoidSpacing.sm + 2,
                      ),
                      decoration: BoxDecoration(
                        color: const Color(0xCC0A0A0A),
                        borderRadius: VoidRadii.mdAll,
                        border: Border.all(color: const Color(0x33FFFFFF)),
                      ),
                      child: Text(
                        story.caption!,
                        textAlign: TextAlign.center,
                        style: VoidTypography.body.copyWith(
                          color: Colors.white,
                        ),
                      ),
                    ),
                  if (isOwn)
                    Padding(
                      padding: const EdgeInsets.only(bottom: VoidSpacing.md),
                      child: TextButton.icon(
                        style: TextButton.styleFrom(
                          foregroundColor: Colors.white,
                          backgroundColor: const Color(0x99141414),
                          padding: const EdgeInsets.symmetric(
                            horizontal: VoidSpacing.lg,
                            vertical: VoidSpacing.sm,
                          ),
                          shape: RoundedRectangleBorder(
                            borderRadius: VoidRadii.pillAll,
                            side: const BorderSide(color: Color(0x33FFFFFF)),
                          ),
                        ),
                        onPressed: () => unawaited(_openViewersSheet(story)),
                        icon: const Icon(Icons.visibility_outlined, size: 16),
                        label: Text(
                          '${story.viewCount ?? 0} viewers',
                          style: VoidTypography.meta.copyWith(
                            color: Colors.white,
                          ),
                        ),
                      ),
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
