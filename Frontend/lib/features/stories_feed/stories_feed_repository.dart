import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart';
import '../../core/media/media_compressor.dart';
import '../../core/network/api_client.dart';

@immutable
class SocialAuthor {
  const SocialAuthor({
    required this.id,
    required this.username,
    required this.displayName,
    this.avatarUrl,
  });

  final String id;
  final String username;
  final String displayName;
  final String? avatarUrl;

  factory SocialAuthor.fromJson(Map<String, dynamic> json) {
    return SocialAuthor(
      id: json['id'] as String,
      username: (json['username'] as String?) ?? '',
      displayName: (json['displayName'] as String?) ?? '',
      avatarUrl: json['avatarUrl'] as String?,
    );
  }
}

@immutable
class StoryItem {
  const StoryItem({
    required this.id,
    required this.userId,
    required this.mediaId,
    required this.mediaUrl,
    required this.audience,
    required this.expiresAt,
    required this.createdAt,
    required this.viewedByMe,
    this.caption,
    this.viewCount,
  });

  final String id;
  final String userId;
  final String mediaId;
  final String mediaUrl;
  final String? caption;
  final String audience;
  final int expiresAt;
  final int createdAt;
  final bool viewedByMe;
  final int? viewCount;

  factory StoryItem.fromJson(Map<String, dynamic> json) {
    return StoryItem(
      id: json['id'] as String,
      userId: json['userId'] as String,
      mediaId: json['mediaId'] as String,
      mediaUrl: (json['mediaUrl'] as String?) ?? '/api/media/${json['mediaId']}',
      caption: json['caption'] as String?,
      audience: (json['audience'] as String?) ?? 'followers',
      expiresAt: (json['expiresAt'] as num).toInt(),
      createdAt: (json['createdAt'] as num).toInt(),
      viewedByMe: json['viewedByMe'] as bool? ?? false,
      viewCount: (json['viewCount'] as num?)?.toInt(),
    );
  }
}

@immutable
class StoryGroup {
  const StoryGroup({
    required this.author,
    required this.hasUnviewed,
    required this.latestAt,
    required this.stories,
  });

  final SocialAuthor author;
  final bool hasUnviewed;
  final int latestAt;
  final List<StoryItem> stories;

  factory StoryGroup.fromJson(Map<String, dynamic> json) {
    final rawStories = json['stories'] as List<dynamic>? ?? const <dynamic>[];
    return StoryGroup(
      author: SocialAuthor.fromJson(json['author'] as Map<String, dynamic>),
      hasUnviewed: json['hasUnviewed'] as bool? ?? false,
      latestAt: (json['latestAt'] as num?)?.toInt() ?? 0,
      stories: rawStories
          .whereType<Map<String, dynamic>>()
          .map(StoryItem.fromJson)
          .toList(growable: false),
    );
  }
}

@immutable
class StoryViewer {
  const StoryViewer({
    required this.userId,
    required this.username,
    required this.displayName,
    required this.viewedAt,
    this.avatarUrl,
  });

  final String userId;
  final String username;
  final String displayName;
  final String? avatarUrl;
  final int viewedAt;

  factory StoryViewer.fromJson(Map<String, dynamic> json) {
    return StoryViewer(
      userId: json['userId'] as String,
      username: (json['username'] as String?) ?? '',
      displayName: (json['displayName'] as String?) ?? '',
      avatarUrl: json['avatarUrl'] as String?,
      viewedAt: (json['viewedAt'] as num).toInt(),
    );
  }
}

@immutable
class FeedPost {
  const FeedPost({
    required this.id,
    required this.userId,
    required this.author,
    required this.mediaIds,
    required this.mediaUrls,
    required this.caption,
    required this.kind,
    required this.likeCount,
    required this.commentCount,
    required this.likedByMe,
    required this.savedByMe,
    required this.createdAt,
  });

  final String id;
  final String userId;
  final SocialAuthor author;
  final List<String> mediaIds;
  final List<String> mediaUrls;
  final String caption;
  final String kind;
  final int likeCount;
  final int commentCount;
  final bool likedByMe;
  final bool savedByMe;
  final int createdAt;

  FeedPost copyWith({
    int? likeCount,
    int? commentCount,
    bool? likedByMe,
    bool? savedByMe,
  }) {
    return FeedPost(
      id: id,
      userId: userId,
      author: author,
      mediaIds: mediaIds,
      mediaUrls: mediaUrls,
      caption: caption,
      kind: kind,
      likeCount: likeCount ?? this.likeCount,
      commentCount: commentCount ?? this.commentCount,
      likedByMe: likedByMe ?? this.likedByMe,
      savedByMe: savedByMe ?? this.savedByMe,
      createdAt: createdAt,
    );
  }

  factory FeedPost.fromJson(Map<String, dynamic> json) {
    final ids = (json['mediaIds'] as List<dynamic>? ?? const <dynamic>[])
        .whereType<String>()
        .toList(growable: false);
    final urls = (json['mediaUrls'] as List<dynamic>? ?? const <dynamic>[])
        .whereType<String>()
        .toList(growable: false);
    return FeedPost(
      id: json['id'] as String,
      userId: json['userId'] as String,
      author: SocialAuthor.fromJson(json['author'] as Map<String, dynamic>),
      mediaIds: ids,
      mediaUrls: urls.isNotEmpty
          ? urls
          : ids.map((id) => '/api/media/$id').toList(growable: false),
      caption: (json['caption'] as String?) ?? '',
      kind: (json['kind'] as String?) ?? 'photo',
      likeCount: (json['likeCount'] as num?)?.toInt() ?? 0,
      commentCount: (json['commentCount'] as num?)?.toInt() ?? 0,
      likedByMe: json['likedByMe'] as bool? ?? false,
      savedByMe: json['savedByMe'] as bool? ?? false,
      createdAt: (json['createdAt'] as num).toInt(),
    );
  }
}

@immutable
class FeedComment {
  const FeedComment({
    required this.id,
    required this.postId,
    required this.userId,
    required this.author,
    required this.body,
    required this.createdAt,
  });

  final String id;
  final String postId;
  final String userId;
  final SocialAuthor author;
  final String body;
  final int createdAt;

  factory FeedComment.fromJson(Map<String, dynamic> json) {
    return FeedComment(
      id: json['id'] as String,
      postId: json['postId'] as String,
      userId: json['userId'] as String,
      author: SocialAuthor.fromJson(json['author'] as Map<String, dynamic>),
      body: (json['body'] as String?) ?? '',
      createdAt: (json['createdAt'] as num).toInt(),
    );
  }
}

class StoriesFeedRepository {
  StoriesFeedRepository({
    required this.api,
    required this.compressor,
  });

  final ApiClient api;
  final MediaCompressor compressor;

  Future<({String id, String url})> uploadPublicImage(
    String filePath, {
    bool isAvatar = false,
  }) async {
    final compressed = isAvatar
        ? await compressor.compressAvatarFile(File(filePath))
        : await compressor.compressImageFile(filePath);
    final ext = compressed.mimeType == 'image/webp' ? 'webp' : 'jpg';
    final res = await api.uploadMediaBytes(
      bytes: compressed.bytes,
      filename: 'public_${DateTime.now().millisecondsSinceEpoch}.$ext',
      mimeType: compressed.mimeType,
      isEncrypted: false,
      width: compressed.width,
      height: compressed.height,
    );
    final media = res['media'] as Map<String, dynamic>;
    final id = media['id'] as String;
    final url = (media['url'] as String?) ?? '/api/media/$id';
    return (id: id, url: url);
  }

  Future<List<StoryGroup>> fetchStories() async {
    final res = await api.get<Map<String, dynamic>>('/api/stories');
    final raw = res.data?['groups'] as List<dynamic>? ?? const <dynamic>[];
    return raw
        .whereType<Map<String, dynamic>>()
        .map(StoryGroup.fromJson)
        .toList(growable: false);
  }

  Future<StoryItem> createStory({
    required String imagePath,
    String? caption,
    String audience = 'followers',
  }) async {
    final uploaded = await uploadPublicImage(imagePath);
    final res = await api.post<Map<String, dynamic>>(
      '/api/stories',
      data: <String, dynamic>{
        'mediaId': uploaded.id,
        if (caption != null && caption.trim().isNotEmpty)
          'caption': caption.trim(),
        'audience': audience,
      },
    );
    return StoryItem.fromJson(res.data!['story'] as Map<String, dynamic>);
  }

  Future<void> markStoryViewed(String storyId) async {
    try {
      await api.post<Map<String, dynamic>>('/api/stories/$storyId/view');
    } catch (_) {
      // Non-fatal view ack.
    }
  }

  Future<List<StoryViewer>> fetchStoryViewers(String storyId) async {
    final res = await api.get<Map<String, dynamic>>(
      '/api/stories/$storyId/viewers',
    );
    final raw = res.data?['viewers'] as List<dynamic>? ?? const <dynamic>[];
    return raw
        .whereType<Map<String, dynamic>>()
        .map(StoryViewer.fromJson)
        .toList(growable: false);
  }

  Future<void> deleteStory(String storyId) async {
    await api.delete<Map<String, dynamic>>('/api/stories/$storyId');
  }

  Future<({List<FeedPost> posts, String? nextCursor})> fetchFeed({
    String? before,
    String? userId,
    int limit = 20,
  }) async {
    final res = await api.get<Map<String, dynamic>>(
      '/api/feed',
      queryParameters: <String, dynamic>{
        'limit': limit,
        'before': ?before,
        'userId': ?userId,
      },
    );
    final raw = res.data?['posts'] as List<dynamic>? ?? const <dynamic>[];
    final posts = raw
        .whereType<Map<String, dynamic>>()
        .map(FeedPost.fromJson)
        .toList(growable: false);
    final hasMore = res.data?['hasMore'] as bool? ?? false;
    final nextCursor = hasMore ? (res.data?['nextCursor'] as String?) : null;
    return (posts: posts, nextCursor: nextCursor);
  }

  Future<FeedPost> createPost({
    required String imagePath,
    String caption = '',
  }) async {
    final uploaded = await uploadPublicImage(imagePath);
    final res = await api.post<Map<String, dynamic>>(
      '/api/feed/posts',
      data: <String, dynamic>{
        'mediaIds': <String>[uploaded.id],
        'caption': caption.trim(),
        'kind': 'photo',
      },
    );
    return FeedPost.fromJson(res.data!['post'] as Map<String, dynamic>);
  }

  Future<void> deletePost(String postId) async {
    await api.delete<Map<String, dynamic>>('/api/feed/posts/$postId');
  }

  Future<({bool liked, int likeCount})> toggleLike(String postId) async {
    final res = await api.post<Map<String, dynamic>>(
      '/api/feed/posts/$postId/like',
    );
    return (
      liked: res.data?['liked'] as bool? ?? false,
      likeCount: (res.data?['likeCount'] as num?)?.toInt() ?? 0,
    );
  }

  Future<bool> toggleSave(String postId) async {
    final res = await api.post<Map<String, dynamic>>(
      '/api/feed/posts/$postId/save',
    );
    return res.data?['saved'] as bool? ?? false;
  }

  Future<List<FeedComment>> fetchComments(String postId) async {
    final res = await api.get<Map<String, dynamic>>(
      '/api/feed/posts/$postId/comments',
    );
    final raw = res.data?['comments'] as List<dynamic>? ?? const <dynamic>[];
    return raw
        .whereType<Map<String, dynamic>>()
        .map(FeedComment.fromJson)
        .toList(growable: false);
  }

  Future<FeedComment> addComment({
    required String postId,
    required String body,
  }) async {
    final res = await api.post<Map<String, dynamic>>(
      '/api/feed/posts/$postId/comments',
      data: <String, dynamic>{'body': body.trim()},
    );
    return FeedComment.fromJson(res.data!['comment'] as Map<String, dynamic>);
  }
}

final storiesFeedRepositoryProvider = Provider<StoriesFeedRepository>((ref) {
  return StoriesFeedRepository(
    api: ref.watch(apiClientProvider),
    compressor: ref.watch(mediaCompressorProvider),
  );
});

final storyGroupsProvider = FutureProvider<List<StoryGroup>>((ref) {
  return ref.watch(storiesFeedRepositoryProvider).fetchStories();
});

class FeedPostsNotifier extends AsyncNotifier<List<FeedPost>> {
  @override
  Future<List<FeedPost>> build() async {
    final page = await ref.read(storiesFeedRepositoryProvider).fetchFeed();
    return page.posts;
  }

  Future<void> refresh() async {
    state = const AsyncLoading();
    state = await AsyncValue.guard(() async {
      final page = await ref.read(storiesFeedRepositoryProvider).fetchFeed();
      return page.posts;
    });
  }

  void prependPost(FeedPost post) {
    final current = state.asData?.value ?? const <FeedPost>[];
    state = AsyncData(<FeedPost>[post, ...current]);
  }

  void removePost(String postId) {
    final current = state.asData?.value;
    if (current == null) return;
    state = AsyncData(
      current.where((p) => p.id != postId).toList(growable: false),
    );
  }

  Future<void> toggleLike(String postId) async {
    final current = state.asData?.value;
    if (current == null) return;
    final res = await ref.read(storiesFeedRepositoryProvider).toggleLike(postId);
    if (!ref.mounted) return;
    state = AsyncData(
      current
          .map(
            (p) => p.id == postId
                ? p.copyWith(likedByMe: res.liked, likeCount: res.likeCount)
                : p,
          )
          .toList(growable: false),
    );
  }

  Future<void> toggleSave(String postId) async {
    final current = state.asData?.value;
    if (current == null) return;
    final saved = await ref.read(storiesFeedRepositoryProvider).toggleSave(postId);
    if (!ref.mounted) return;
    state = AsyncData(
      current
          .map((p) => p.id == postId ? p.copyWith(savedByMe: saved) : p)
          .toList(growable: false),
    );
  }

  void incrementCommentCount(String postId) {
    final current = state.asData?.value;
    if (current == null) return;
    state = AsyncData(
      current
          .map(
            (p) => p.id == postId
                ? p.copyWith(commentCount: p.commentCount + 1)
                : p,
          )
          .toList(growable: false),
    );
  }
}

final feedPostsProvider =
    AsyncNotifierProvider<FeedPostsNotifier, List<FeedPost>>(
  FeedPostsNotifier.new,
);

final userPostsProvider =
    FutureProvider.family<List<FeedPost>, String>((ref, userId) async {
  final page = await ref
      .watch(storiesFeedRepositoryProvider)
      .fetchFeed(userId: userId, limit: 30);
  return page.posts;
});
