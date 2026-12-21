import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:image_picker/image_picker.dart';

import '../../app/providers.dart';
import '../../app/theme/void_colors.dart';
import '../../app/theme/void_components.dart';
import '../../app/theme/void_typography.dart';
import '../../core/network/api_client.dart';
import '../../core/permissions/permission_service.dart';
import '../chats/chat_models.dart';
import 'stories_feed_repository.dart';
import 'story_viewer_screen.dart';

class StoriesFeedScreen extends ConsumerStatefulWidget {
  const StoriesFeedScreen({super.key});

  @override
  ConsumerState<StoriesFeedScreen> createState() => _StoriesFeedScreenState();
}

class _StoriesFeedScreenState extends ConsumerState<StoriesFeedScreen> {
  final _picker = ImagePicker();
  bool _publishing = false;

  Future<void> _refreshAll() async {
    ref.invalidate(storyGroupsProvider);
    await ref.read(feedPostsProvider.notifier).refresh();
  }

  Future<String?> _pickImageWithSource() async {
    final source = await showModalBottomSheet<ImageSource>(
      context: context,
      builder: (ctx) => SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const VoidSheetHeader(title: 'Select photo'),
            ListTile(
              leading: const Icon(Icons.camera_alt_outlined, size: 20),
              title: const Text('Camera'),
              onTap: () => Navigator.of(ctx).pop(ImageSource.camera),
            ),
            ListTile(
              leading: const Icon(Icons.photo_library_outlined, size: 20),
              title: const Text('Gallery'),
              onTap: () => Navigator.of(ctx).pop(ImageSource.gallery),
            ),
            const SizedBox(height: VoidSpacing.xs),
          ],
        ),
      ),
    );
    if (source == null || !mounted) return null;

    final bool ok;
    if (source == ImageSource.camera) {
      ok = await VoidPermissionService.ensureCamera(context);
    } else {
      ok = await VoidPermissionService.ensureGallery(context);
    }
    if (!ok) return null;

    final picked = await _picker.pickImage(source: source);
    return picked?.path;
  }

  Future<String?> _promptCaption({
    required String title,
    required String imagePath,
    required String submitLabel,
  }) async {
    final controller = TextEditingController();
    final result = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => Padding(
        padding: EdgeInsets.only(bottom: MediaQuery.of(ctx).viewInsets.bottom),
        child: SafeArea(
          top: false,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              VoidSheetHeader(title: title),
              Padding(
                padding: const EdgeInsets.all(VoidSpacing.lg),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    ClipRRect(
                      borderRadius: VoidRadii.mdAll,
                      child: SizedBox(
                        height: 180,
                        child: Image.file(
                          File(imagePath),
                          fit: BoxFit.cover,
                        ),
                      ),
                    ),
                    const SizedBox(height: VoidSpacing.md),
                    VoidTextField(
                      controller: controller,
                      hint: 'Add a caption (optional)',
                      maxLines: 3,
                      minLines: 1,
                      maxLength: 500,
                    ),
                    const SizedBox(height: VoidSpacing.lg),
                    VoidButton(
                      label: submitLabel,
                      onPressed: () => Navigator.of(ctx).pop(controller.text),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
    controller.dispose();
    return result;
  }

  Future<void> _addStory() async {
    if (_publishing) return;
    final path = await _pickImageWithSource();
    if (path == null || !mounted) return;
    final caption = await _promptCaption(
      title: 'New story',
      imagePath: path,
      submitLabel: 'Post story (24h)',
    );
    if (caption == null || !mounted) return;

    setState(() => _publishing = true);
    try {
      await ref.read(storiesFeedRepositoryProvider).createStory(
            imagePath: path,
            caption: caption,
          );
      ref.invalidate(storyGroupsProvider);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Story posted')),
        );
      }
    } catch (err) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              ApiClient.extractErrorMessage(err, fallback: 'Story upload failed.'),
            ),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _publishing = false);
    }
  }

  Future<void> _newPost() async {
    if (_publishing) return;
    final ok = await VoidPermissionService.ensureGallery(context);
    if (!ok || !mounted) return;
    final picked = await _picker.pickImage(source: ImageSource.gallery);
    if (picked == null || !mounted) return;

    final caption = await _promptCaption(
      title: 'New post',
      imagePath: picked.path,
      submitLabel: 'Publish post',
    );
    if (caption == null || !mounted) return;

    setState(() => _publishing = true);
    try {
      final post = await ref.read(storiesFeedRepositoryProvider).createPost(
            imagePath: picked.path,
            caption: caption,
          );
      ref.read(feedPostsProvider.notifier).prependPost(post);
      ref.invalidate(userPostsProvider(post.userId));
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Post published')),
        );
      }
    } catch (err) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              ApiClient.extractErrorMessage(err, fallback: 'Post upload failed.'),
            ),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _publishing = false);
    }
  }

  Future<void> _openCommentsSheet(FeedPost post) async {
    final commentController = TextEditingController();
    final authHeaders = ref.read(authHeadersProvider).asData?.value;
    var submitting = false;
    var reloadNonce = 0;

    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheetState) {
          final c = VoidColors.of(ctx);
          return Padding(
            padding: EdgeInsets.only(bottom: MediaQuery.of(ctx).viewInsets.bottom),
            child: SafeArea(
              top: false,
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  maxHeight: MediaQuery.of(ctx).size.height * 0.72,
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    VoidSheetHeader(
                      title: 'Comments',
                      subtitle: '${post.commentCount + reloadNonce} replies',
                    ),
                    Flexible(
                      child: FutureBuilder<List<FeedComment>>(
                        key: ValueKey<int>(reloadNonce),
                        future: ref
                            .read(storiesFeedRepositoryProvider)
                            .fetchComments(post.id),
                        builder: (context, snapshot) {
                          if (snapshot.connectionState ==
                              ConnectionState.waiting) {
                            return const Padding(
                              padding: EdgeInsets.all(VoidSpacing.xl),
                              child: Center(
                                child: CircularProgressIndicator(strokeWidth: 1.8),
                              ),
                            );
                          }
                          final comments =
                              snapshot.data ?? const <FeedComment>[];
                          if (comments.isEmpty) {
                            return Padding(
                              padding: const EdgeInsets.all(VoidSpacing.xl),
                              child: Text(
                                'No comments yet.',
                                style: VoidTypography.meta.copyWith(
                                  color: c.inkSecondary,
                                ),
                              ),
                            );
                          }
                          return ListView.separated(
                            shrinkWrap: true,
                            itemCount: comments.length,
                            separatorBuilder: (_, _) =>
                                const VoidDivider(indent: 68),
                            itemBuilder: (_, index) {
                              final cm = comments[index];
                              return Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: VoidSpacing.lg,
                                  vertical: VoidSpacing.md,
                                ),
                                child: Row(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    GestureDetector(
                                      onTap: () {
                                        Navigator.of(ctx).pop();
                                        context.push('/user/${cm.author.id}');
                                      },
                                      child: VoidAvatar(
                                        displayName: cm.author.displayName,
                                        imageUrl: cm.author.avatarUrl,
                                        httpHeaders: authHeaders,
                                        size: 34,
                                      ),
                                    ),
                                    const SizedBox(width: VoidSpacing.md),
                                    Expanded(
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          Row(
                                            children: [
                                              GestureDetector(
                                                onTap: () {
                                                  Navigator.of(ctx).pop();
                                                  context.push(
                                                    '/user/${cm.author.id}',
                                                  );
                                                },
                                                child: Text(
                                                  '@${cm.author.username}',
                                                  style: VoidTypography.meta
                                                      .copyWith(
                                                    color: c.inkPrimary,
                                                    fontWeight: FontWeight.w600,
                                                  ),
                                                ),
                                              ),
                                              const SizedBox(
                                                width: VoidSpacing.sm,
                                              ),
                                              Text(
                                                ChatTimeFormat.listTimestamp(
                                                  cm.createdAt,
                                                ),
                                                style: VoidTypography.micro
                                                    .copyWith(
                                                  color: c.inkMuted,
                                                ),
                                              ),
                                            ],
                                          ),
                                          const SizedBox(height: 2),
                                          Text(
                                            cm.body,
                                            style: VoidTypography.body.copyWith(
                                              color: c.inkPrimary,
                                              fontSize: 14,
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ],
                                ),
                              );
                            },
                          );
                        },
                      ),
                    ),
                    const VoidDivider(),
                    Padding(
                      padding: const EdgeInsets.all(VoidSpacing.md),
                      child: Row(
                        children: [
                          Expanded(
                            child: VoidTextField(
                              controller: commentController,
                              hint: 'Write a comment...',
                              enabled: !submitting,
                              maxLength: 1000,
                            ),
                          ),
                          const SizedBox(width: VoidSpacing.sm),
                          VoidIconButton(
                            icon: Icons.arrow_upward_rounded,
                            backgroundColor: c.accent,
                            color: c.accentInk,
                            onPressed: submitting
                                ? null
                                : () async {
                                    final body = commentController.text.trim();
                                    if (body.isEmpty) return;
                                    setSheetState(() => submitting = true);
                                    try {
                                      await ref
                                          .read(storiesFeedRepositoryProvider)
                                          .addComment(
                                            postId: post.id,
                                            body: body,
                                          );
                                      commentController.clear();
                                      ref
                                          .read(feedPostsProvider.notifier)
                                          .incrementCommentCount(post.id);
                                      setSheetState(() {
                                        submitting = false;
                                        reloadNonce++;
                                      });
                                    } catch (err) {
                                      setSheetState(() => submitting = false);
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
                        ],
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
    commentController.dispose();
  }

  Future<void> _openStoryViewer(List<StoryGroup> groups, int index) async {
    final changed = await Navigator.of(context).push<bool>(
      MaterialPageRoute(
        fullscreenDialog: true,
        builder: (_) => StoryViewerScreen(
          groups: groups,
          initialGroupIndex: index,
        ),
      ),
    );
    if (changed == true) {
      ref.invalidate(storyGroupsProvider);
    }
  }

  Future<void> _confirmDeletePost(FeedPost post) async {
    final c = VoidColors.of(context);
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Delete post?'),
        content: const Text('This removes the post permanently.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: Text('Cancel', style: TextStyle(color: c.inkSecondary)),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: Text('Delete', style: TextStyle(color: c.destructive)),
          ),
        ],
      ),
    );
    if (ok != true) return;
    await ref.read(storiesFeedRepositoryProvider).deletePost(post.id);
    ref.read(feedPostsProvider.notifier).removePost(post.id);
  }

  @override
  Widget build(BuildContext context) {
    final c = VoidColors.of(context);
    final session = ref.watch(authStateProvider).session;
    final authHeaders = ref.watch(authHeadersProvider).asData?.value;
    final storiesAsync = ref.watch(storyGroupsProvider);
    final feedAsync = ref.watch(feedPostsProvider);

    return Scaffold(
      appBar: AppBar(
        title: const Text('Feed'),
        actions: [
          if (_publishing)
            const Padding(
              padding: EdgeInsets.only(right: VoidSpacing.md),
              child: SizedBox(
                width: 18,
                height: 18,
                child: CircularProgressIndicator(strokeWidth: 1.8),
              ),
            )
          else
            VoidIconButton(
              icon: Icons.add_box_outlined,
              tooltip: 'New post',
              onPressed: _newPost,
            ),
          const SizedBox(width: VoidSpacing.sm),
        ],
      ),
      body: RefreshIndicator(
        color: c.inkPrimary,
        backgroundColor: c.surface1,
        onRefresh: _refreshAll,
        child: CustomScrollView(
          physics: const AlwaysScrollableScrollPhysics(),
          slivers: [
            SliverToBoxAdapter(
              child: SizedBox(
                height: 108,
                child: storiesAsync.when(
                  loading: () => _buildStoriesRail(
                    c: c,
                    session: session,
                    authHeaders: authHeaders,
                    groups: const <StoryGroup>[],
                  ),
                  error: (_, _) => _buildStoriesRail(
                    c: c,
                    session: session,
                    authHeaders: authHeaders,
                    groups: const <StoryGroup>[],
                  ),
                  data: (groups) => _buildStoriesRail(
                    c: c,
                    session: session,
                    authHeaders: authHeaders,
                    groups: groups,
                  ),
                ),
              ),
            ),
            const SliverToBoxAdapter(child: VoidDivider()),
            feedAsync.when(
              loading: () => const SliverFillRemaining(
                hasScrollBody: false,
                child: Center(
                  child: SizedBox(
                    width: 22,
                    height: 22,
                    child: CircularProgressIndicator(strokeWidth: 1.8),
                  ),
                ),
              ),
              error: (_, _) => SliverFillRemaining(
                hasScrollBody: false,
                child: Center(
                  child: Padding(
                    padding: const EdgeInsets.all(VoidSpacing.xxl),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          'Could not load feed',
                          style: VoidTypography.title.copyWith(color: c.inkPrimary),
                        ),
                        const SizedBox(height: VoidSpacing.md),
                        VoidButton(
                          label: 'Retry',
                          expanded: false,
                          compact: true,
                          onPressed: _refreshAll,
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              data: (posts) {
                if (posts.isEmpty) {
                  return SliverFillRemaining(
                    hasScrollBody: false,
                    child: Center(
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
                                border: Border.all(color: c.border),
                              ),
                              alignment: Alignment.center,
                              child: Icon(
                                Icons.dynamic_feed_outlined,
                                size: 24,
                                color: c.inkSecondary,
                              ),
                            ),
                            const SizedBox(height: VoidSpacing.lg),
                            Text(
                              'No posts yet',
                              style: VoidTypography.title.copyWith(
                                color: c.inkPrimary,
                              ),
                            ),
                            const SizedBox(height: VoidSpacing.xs + 2),
                            Text(
                              'Share a photo or follow people to populate your feed.',
                              style: VoidTypography.meta.copyWith(
                                color: c.inkSecondary,
                              ),
                              textAlign: TextAlign.center,
                            ),
                            const SizedBox(height: VoidSpacing.lg),
                            VoidButton(
                              label: 'Create post',
                              expanded: false,
                              compact: true,
                              onPressed: _newPost,
                            ),
                          ],
                        ),
                      ),
                    ),
                  );
                }

                return SliverList.separated(
                  itemCount: posts.length,
                  separatorBuilder: (_, _) => const VoidDivider(),
                  itemBuilder: (context, index) {
                    final post = posts[index];
                    final isOwn = session?.userId == post.userId;
                    return _FeedPostCard(
                      post: post,
                      isOwn: isOwn,
                      httpHeaders: authHeaders,
                      onLike: () {
                        HapticFeedback.selectionClick();
                        unawaited(
                          ref
                              .read(feedPostsProvider.notifier)
                              .toggleLike(post.id),
                        );
                      },
                      onSave: () {
                        HapticFeedback.selectionClick();
                        unawaited(
                          ref
                              .read(feedPostsProvider.notifier)
                              .toggleSave(post.id),
                        );
                      },
                      onComment: () => unawaited(_openCommentsSheet(post)),
                      onDelete: () => unawaited(_confirmDeletePost(post)),
                    );
                  },
                );
              },
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildStoriesRail({
    required VoidColors c,
    required AuthUserSession? session,
    required Map<String, String>? authHeaders,
    required List<StoryGroup> groups,
  }) {
    final ownGroupIndex = groups.indexWhere((g) => g.author.id == session?.userId);
    final hasOwnStory = ownGroupIndex >= 0;

    return ListView.builder(
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.symmetric(
        horizontal: VoidSpacing.lg,
        vertical: VoidSpacing.md,
      ),
      itemCount: 1 + groups.length,
      itemBuilder: (context, index) {
        if (index == 0) {
          return Padding(
            padding: const EdgeInsets.only(right: VoidSpacing.md + 2),
            child: GestureDetector(
              onTap: hasOwnStory
                  ? () => unawaited(_openStoryViewer(groups, ownGroupIndex))
                  : () => unawaited(_addStory()),
              onLongPress: () => unawaited(_addStory()),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Stack(
                    clipBehavior: Clip.none,
                    children: [
                      Container(
                        width: 58,
                        height: 58,
                        padding: const EdgeInsets.all(2.5),
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          border: Border.all(
                            color: hasOwnStory ? c.inkPrimary : c.borderStrong,
                            width: hasOwnStory ? 1.8 : 1,
                          ),
                        ),
                        child: VoidAvatar(
                          displayName: session?.displayName ?? 'You',
                          imageUrl: session?.avatarUrl,
                          httpHeaders: authHeaders,
                          size: 51,
                        ),
                      ),
                      Positioned(
                        right: -1,
                        bottom: -1,
                        child: GestureDetector(
                          onTap: () => unawaited(_addStory()),
                          child: Container(
                            width: 21,
                            height: 21,
                            decoration: BoxDecoration(
                              color: c.accent,
                              shape: BoxShape.circle,
                              border: Border.all(color: c.canvas, width: 2),
                            ),
                            child: Icon(
                              Icons.add_rounded,
                              size: 13,
                              color: c.accentInk,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: VoidSpacing.xs + 1),
                  Text(
                    'Your story',
                    style: VoidTypography.micro.copyWith(color: c.inkSecondary),
                  ),
                ],
              ),
            ),
          );
        }

        final groupIndex = index - 1;
        final group = groups[groupIndex];
        if (group.author.id == session?.userId) {
          return const SizedBox.shrink();
        }
        return Padding(
          padding: const EdgeInsets.only(right: VoidSpacing.md + 2),
          child: GestureDetector(
            onTap: () => unawaited(_openStoryViewer(groups, groupIndex)),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 58,
                  height: 58,
                  padding: const EdgeInsets.all(2.5),
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    border: Border.all(
                      color: group.hasUnviewed ? c.inkPrimary : c.borderStrong,
                      width: group.hasUnviewed ? 2.0 : 1.0,
                    ),
                  ),
                  child: VoidAvatar(
                    displayName: group.author.displayName,
                    imageUrl: group.author.avatarUrl,
                    httpHeaders: authHeaders,
                    size: 51,
                  ),
                ),
                const SizedBox(height: VoidSpacing.xs + 1),
                SizedBox(
                  width: 62,
                  child: Text(
                    group.author.username,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    textAlign: TextAlign.center,
                    style: VoidTypography.micro.copyWith(
                      color: group.hasUnviewed ? c.inkPrimary : c.inkSecondary,
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

class _FeedPostCard extends StatelessWidget {
  const _FeedPostCard({
    required this.post,
    required this.isOwn,
    required this.httpHeaders,
    required this.onLike,
    required this.onSave,
    required this.onComment,
    required this.onDelete,
  });

  final FeedPost post;
  final bool isOwn;
  final Map<String, String>? httpHeaders;
  final VoidCallback onLike;
  final VoidCallback onSave;
  final VoidCallback onComment;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final c = VoidColors.of(context);
    final imageUrl = post.mediaUrls.isNotEmpty ? post.mediaUrls.first : null;

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: VoidSpacing.md),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: VoidSpacing.lg),
            child: Row(
              children: [
                GestureDetector(
                  onTap: () => context.push('/user/${post.author.id}'),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      VoidAvatar(
                        displayName: post.author.displayName,
                        imageUrl: post.author.avatarUrl,
                        httpHeaders: httpHeaders,
                        size: 36,
                      ),
                      const SizedBox(width: VoidSpacing.md),
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            post.author.displayName,
                            style: VoidTypography.meta.copyWith(
                              color: c.inkPrimary,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          Text(
                            '@${post.author.username} · ${ChatTimeFormat.listTimestamp(post.createdAt)}',
                            style: VoidTypography.micro.copyWith(
                              color: c.inkMuted,
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
                const Spacer(),
                if (isOwn)
                  VoidIconButton(
                    icon: Icons.delete_outline_rounded,
                    size: 34,
                    iconSize: 18,
                    color: c.inkMuted,
                    onPressed: onDelete,
                  ),
              ],
            ),
          ),
          if (imageUrl != null) ...[
            const SizedBox(height: VoidSpacing.md),
            AspectRatio(
              aspectRatio: 4 / 5,
              child: VoidNetworkImage(
                url: imageUrl,
                httpHeaders: httpHeaders,
                fit: BoxFit.cover,
              ),
            ),
          ],
          Padding(
            padding: const EdgeInsets.fromLTRB(
              VoidSpacing.sm,
              VoidSpacing.xs,
              VoidSpacing.sm,
              0,
            ),
            child: Row(
              children: [
                VoidIconButton(
                  icon: post.likedByMe
                      ? Icons.favorite_rounded
                      : Icons.favorite_border_rounded,
                  color: post.likedByMe ? c.destructive : c.inkPrimary,
                  onPressed: onLike,
                ),
                if (post.likeCount > 0)
                  Padding(
                    padding: const EdgeInsets.only(right: VoidSpacing.sm),
                    child: Text(
                      '${post.likeCount}',
                      style: VoidTypography.meta.copyWith(color: c.inkPrimary),
                    ),
                  ),
                VoidIconButton(
                  icon: Icons.chat_bubble_outline_rounded,
                  iconSize: 19,
                  onPressed: onComment,
                ),
                if (post.commentCount > 0)
                  Padding(
                    padding: const EdgeInsets.only(right: VoidSpacing.sm),
                    child: Text(
                      '${post.commentCount}',
                      style: VoidTypography.meta.copyWith(color: c.inkPrimary),
                    ),
                  ),
                const Spacer(),
                VoidIconButton(
                  icon: post.savedByMe
                      ? Icons.bookmark_rounded
                      : Icons.bookmark_border_rounded,
                  onPressed: onSave,
                ),
              ],
            ),
          ),
          if (post.caption.isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(
                VoidSpacing.lg,
                VoidSpacing.xs,
                VoidSpacing.lg,
                VoidSpacing.xs,
              ),
              child: RichText(
                text: TextSpan(
                  style: VoidTypography.body.copyWith(
                    color: c.inkPrimary,
                    fontSize: 14,
                  ),
                  children: [
                    TextSpan(
                      text: '@${post.author.username}  ',
                      style: const TextStyle(fontWeight: FontWeight.w600),
                    ),
                    TextSpan(text: post.caption),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }
}
