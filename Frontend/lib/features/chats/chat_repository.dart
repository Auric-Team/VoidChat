import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:drift/drift.dart' show Value;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:uuid/uuid.dart';

import '../../app/providers.dart';
import '../../core/crypto/e2ee_service.dart';
import '../../core/db/app_database.dart';
import '../../core/media/media_compressor.dart';
import '../../core/network/api_client.dart';
import '../../core/network/ws_client.dart';
import 'chat_models.dart';
import 'widgets/rich_message_bubbles.dart';

const _uuid = Uuid();

bool _isOfflineError(Object err) {
  if (err is SocketException || err is TimeoutException) return true;
  if (err is DioException) {
    return err.type == DioExceptionType.connectionError ||
        err.type == DioExceptionType.connectionTimeout ||
        err.type == DioExceptionType.receiveTimeout ||
        err.type == DioExceptionType.sendTimeout ||
        (err.type == DioExceptionType.unknown && err.response == null);
  }
  return false;
}

/// Tracks active typing indicators per conversation (`convId -> Set<userId>`).
class TypingUsersNotifier extends Notifier<Map<String, Set<String>>> {
  final Map<String, Timer> _expiryTimers = <String, Timer>{};

  @override
  Map<String, Set<String>> build() {
    ref.onDispose(() {
      for (final timer in _expiryTimers.values) {
        timer.cancel();
      }
      _expiryTimers.clear();
    });
    return const <String, Set<String>>{};
  }

  void setTyping({
    required String conversationId,
    required String userId,
    required bool isTyping,
  }) {
    final timerKey = '$conversationId::$userId';
    _expiryTimers.remove(timerKey)?.cancel();

    final next = <String, Set<String>>{
      for (final entry in state.entries)
        entry.key: Set<String>.from(entry.value),
    };

    if (isTyping) {
      next.putIfAbsent(conversationId, () => <String>{}).add(userId);
      _expiryTimers[timerKey] = Timer(const Duration(seconds: 6), () {
        if (!ref.mounted) return;
        setTyping(
          conversationId: conversationId,
          userId: userId,
          isTyping: false,
        );
      });
    } else {
      final users = next[conversationId];
      if (users != null) {
        users.remove(userId);
        if (users.isEmpty) next.remove(conversationId);
      }
    }

    state = next;
  }
}

final typingUsersProvider =
    NotifierProvider<TypingUsersNotifier, Map<String, Set<String>>>(
  TypingUsersNotifier.new,
);

/// Tracks the currently opened conversation ID so incoming messages do not
/// increment unread counters while the user is actively viewing that thread.
class ActiveConversationNotifier extends Notifier<String?> {
  @override
  String? build() => null;

  String? get activeId => ref.mounted ? state : null;

  void setActive(String? conversationId) {
    if (!ref.mounted) return;
    state = conversationId;
  }
}

final activeConversationProvider =
    NotifierProvider<ActiveConversationNotifier, String?>(
  ActiveConversationNotifier.new,
);

/// Offline-first repository orchestrating Drift, REST API, E2EE, pending queue,
/// and live WebSocket frames.
class ChatRepository {
  ChatRepository({
    required this.db,
    required this.api,
    required this.ws,
    required this.e2ee,
    required this.compressor,
    required this.getSelfUserId,
    required this.getActiveConversationId,
  });

  final AppDatabase db;
  final ApiClient api;
  final WsClient ws;
  final E2eeService e2ee;
  final MediaCompressor compressor;
  final String? Function() getSelfUserId;
  final String? Function() getActiveConversationId;

  final Map<String, PeerKeyBundle> _bundleCache = <String, PeerKeyBundle>{};
  final Map<String, List<String>> _memberIdsCache = <String, List<String>>{};
  bool _isFlushing = false;

  /// Searches users by `@username` or display name via `/api/users/search`.
  Future<List<UserSearchResult>> searchUsers(String query) async {
    final cleaned = query.trim().replaceFirst(RegExp(r'^@'), '');
    if (cleaned.isEmpty) return const <UserSearchResult>[];

    final response = await api.get<Map<String, dynamic>>(
      '/api/users/search',
      queryParameters: <String, dynamic>{'q': cleaned},
    );
    final raw = response.data?['users'];
    if (raw is! List) return const <UserSearchResult>[];

    return raw
        .whereType<Map<String, dynamic>>()
        .map(UserSearchResult.fromJson)
        .toList(growable: false);
  }

  /// Fetches and caches conversations from `/api/chat/conversations`.
  Future<void> syncConversations() async {
    final selfId = getSelfUserId();
    if (selfId == null) return;

    final response = await api.get<Map<String, dynamic>>('/api/chat/conversations');
    final rawList = response.data?['conversations'];
    if (rawList is! List) return;

    final now = DateTime.now().millisecondsSinceEpoch;
    final convCompanions = <LocalConversationsCompanion>[];
    final syncedIds = <String>{};
    final presenceIds = <String>{};

    for (final item in rawList.whereType<Map<String, dynamic>>()) {
      final convId = item['id'] as String;
      if (!syncedIds.add(convId)) continue;
      final type = (item['type'] as String?) ?? 'dm';
      final rawMembers = item['members'];
      final memberList = rawMembers is List
          ? rawMembers.whereType<Map<String, dynamic>>().toList(growable: false)
          : const <Map<String, dynamic>>[];

      _memberIdsCache[convId] =
          memberList.map((m) => m['id'] as String).toList(growable: false);

      for (final m in memberList) {
        final memberId = m['id'] as String;
        if (memberId != selfId) presenceIds.add(memberId);
        await db.upsertUser(
          LocalUsersCompanion(
            id: Value(memberId),
            username: Value((m['username'] as String?) ?? ''),
            displayName: Value((m['displayName'] as String?) ?? ''),
            avatarUrl: Value(m['avatarUrl'] as String?),
            identityPubKey: Value((m['identityPubKey'] as String?) ?? ''),
            isOnline: Value(m['online'] as bool? ?? false),
            lastSeenAt: Value((m['lastSeenAt'] as num?)?.toInt()),
            updatedAt: Value(now),
          ),
        );
      }

      Map<String, dynamic>? peer;
      if (type == 'dm') {
        for (final m in memberList) {
          if (m['id'] != selfId) {
            peer = m;
            break;
          }
        }
      }

      String? lastMsgId;
      String? lastMsgKind;
      String? lastMsgSenderId;
      String? lastMsgPreview;
      final lastMsg = item['lastMessage'];
      if (lastMsg is Map<String, dynamic>) {
        lastMsgId = lastMsg['id'] as String?;
        lastMsgKind = lastMsg['kind'] as String?;
        lastMsgSenderId = lastMsg['senderId'] as String?;
        final isDeleted = lastMsg['deletedAt'] != null;

        if (isDeleted) {
          lastMsgPreview = 'Message deleted';
        } else {
          String? cachedPlain;
          if (lastMsgId != null) {
            final existing = await db.getMessageById(lastMsgId);
            cachedPlain = existing?.plaintext;
          }

          if (lastMsgKind == 'call') {
            cachedPlain = lastMsg['ciphertext'] as String?;
          } else if (cachedPlain == null && lastMsgSenderId != null) {
            cachedPlain = await _tryDecryptMessage(
              selfId: selfId,
              senderId: lastMsgSenderId,
              ciphertext: (lastMsg['ciphertext'] as String?) ?? '',
              nonce: (lastMsg['nonce'] as String?) ?? '',
              ephemeralPubKey: lastMsg['ephemeralPubKey'] as String?,
            );
          }

          lastMsgPreview = formatMessagePreview(
            kind: lastMsgKind ?? 'text',
            plaintext: cachedPlain,
            selfId: selfId,
          );
        }
      }

      convCompanions.add(
        LocalConversationsCompanion(
          id: Value(convId),
          type: Value(type),
          title: Value(item['title'] as String?),
          avatarUrl: Value(item['avatarUrl'] as String?),
          peerUserId: Value(peer?['id'] as String?),
          peerUsername: Value(peer?['username'] as String?),
          peerDisplayName: Value(peer?['displayName'] as String?),
          peerAvatarUrl: Value(peer?['avatarUrl'] as String?),
          peerIdentityPubKey: Value(peer?['identityPubKey'] as String?),
          disappearSeconds: Value((item['disappearSeconds'] as num?)?.toInt()),
          lastMessageId: Value(lastMsgId),
          lastMessagePreview: Value(lastMsgPreview),
          lastMessageKind: Value(lastMsgKind),
          lastMessageSenderId: Value(lastMsgSenderId),
          lastMessageAt: Value(
            (item['lastMessageAt'] as num?)?.toInt() ?? now,
          ),
          unreadCount: Value((item['unreadCount'] as num?)?.toInt() ?? 0),
          isOnline: Value(peer?['online'] as bool? ?? false),
          lastSeenAt: Value((peer?['lastSeenAt'] as num?)?.toInt()),
          updatedAt: Value(now),
        ),
      );
    }

    if (convCompanions.isNotEmpty) {
      await db.upsertConversations(convCompanions);
    }
    await db.pruneConversationsNotIn(syncedIds);
    if (presenceIds.isNotEmpty) {
      ws.subscribePresence(presenceIds.toList(growable: false));
    }
  }

  /// Idempotently creates or fetches a 1:1 DM conversation and caches it locally.
  Future<String> openOrCreateDm(String targetUserId) async {
    final selfId = getSelfUserId();
    if (selfId == null) throw StateError('Not authenticated.');

    final response = await api.post<Map<String, dynamic>>(
      '/api/chat/conversations/dm',
      data: <String, dynamic>{'targetUserId': targetUserId},
    );
    final conv = response.data?['conversation'] as Map<String, dynamic>;
    await _cacheConversationObject(conv, selfId: selfId);
    return conv['id'] as String;
  }

  /// Creates a group conversation and caches it locally.
  Future<String> createGroup({
    required String title,
    required List<String> memberIds,
  }) async {
    final selfId = getSelfUserId();
    if (selfId == null) throw StateError('Not authenticated.');

    final response = await api.post<Map<String, dynamic>>(
      '/api/chat/conversations/group',
      data: <String, dynamic>{
        'title': title.trim(),
        'memberIds': memberIds,
      },
    );
    final conv = response.data?['conversation'] as Map<String, dynamic>;
    await _cacheConversationObject(conv, selfId: selfId);
    return conv['id'] as String;
  }

  /// Fetches message history page from server, decrypts locally, and stores in Drift.
  Future<String?> syncMessages(
    String conversationId, {
    String? before,
    int limit = 50,
  }) async {
    final selfId = getSelfUserId();
    if (selfId == null) return null;

    final response = await api.get<Map<String, dynamic>>(
      '/api/chat/conversations/$conversationId/messages',
      queryParameters: <String, dynamic>{
        'limit': limit,
        'before': ?before,
      },
    );

    final rawMessages = response.data?['messages'];
    if (rawMessages is! List) return null;

    final companions = <LocalMessagesCompanion>[];
    for (final item in rawMessages.whereType<Map<String, dynamic>>()) {
      final msgId = item['id'] as String;
      final senderId = item['senderId'] as String;
      final kind = (item['kind'] as String?) ?? 'text';
      final ciphertext = (item['ciphertext'] as String?) ?? '';
      final nonce = (item['nonce'] as String?) ?? '';
      final ephemeralPubKey = item['ephemeralPubKey'] as String?;
      final editedAt = (item['editedAt'] as num?)?.toInt();
      final deletedAt = (item['deletedAt'] as num?)?.toInt();

      final existing = await db.getMessageById(msgId);
      String? plaintext;
      if (deletedAt != null) {
        plaintext = null;
      } else if (kind == 'call') {
        plaintext = ciphertext;
      } else {
        final serverEdited = editedAt != null &&
            (existing?.editedAt == null || editedAt > existing!.editedAt!);
        final decrypted = serverEdited || existing?.plaintext == null
            ? await _tryDecryptMessage(
                selfId: selfId,
                senderId: senderId,
                ciphertext: ciphertext,
                nonce: nonce,
                ephemeralPubKey: ephemeralPubKey,
              )
            : null;
        // NEVER overwrite an existing non-null local plaintext with null.
        plaintext = decrypted ?? existing?.plaintext;
      }

      String? mediaKey = deletedAt != null ? null : existing?.mediaKey;
      String? mediaNonce = deletedAt != null ? null : existing?.mediaNonce;
      if (deletedAt == null &&
          (kind == 'media' ||
              kind == 'voice' ||
              kind == 'snap' ||
              kind == 'file' ||
              kind == 'video') &&
          (mediaKey == null || mediaNonce == null)) {
        final meta = EncryptedMediaPayloadMeta.tryParse(plaintext);
        if (meta != null) {
          mediaKey = meta.mediaKey;
          mediaNonce = meta.mediaNonce;
        }
      }

      final receipts = item['receipts'] as List<dynamic>? ?? const <dynamic>[];
      final status = _deriveMessageStatus(
        senderId: senderId,
        selfId: selfId,
        receipts: receipts,
        fallback: existing?.status ?? 'sent',
      );

      final rawReactions =
          item['reactions'] as List<dynamic>? ?? const <dynamic>[];
      final reactionsJson = ReactionsCodec.foldFromServerList(rawReactions);

      companions.add(
        LocalMessagesCompanion(
          id: Value(msgId),
          conversationId: Value(conversationId),
          senderId: Value(senderId),
          kind: Value(kind),
          ciphertext: Value(deletedAt != null ? '' : ciphertext),
          nonce: Value(deletedAt != null ? '' : nonce),
          ephemeralPubKey: Value(deletedAt != null ? null : ephemeralPubKey),
          plaintext: Value(plaintext),
          mediaId: Value(deletedAt != null ? null : item['mediaId'] as String?),
          mediaLocalPath: deletedAt != null
              ? const Value(null)
              : (existing?.mediaLocalPath != null
                  ? Value(existing!.mediaLocalPath)
                  : const Value.absent()),
          mediaKey: Value(mediaKey),
          mediaNonce: Value(mediaNonce),
          replyToId: Value(item['replyToId'] as String?),
          reactionsJson: Value(reactionsJson),
          status: Value(status),
          expiresAt: Value((item['expiresAt'] as num?)?.toInt()),
          editedAt: Value(editedAt),
          deletedAt: Value(deletedAt),
          createdAt: Value((item['createdAt'] as num).toInt()),
        ),
      );
    }

    if (companions.isNotEmpty) {
      await db.upsertMessages(companions);
    }

    final hasMore = response.data?['hasMore'] as bool? ?? false;
    return hasMore ? (response.data?['nextCursor'] as String?) : null;
  }

  /// Sends an E2EE text message with optimistic Drift insertion.
  /// Offline sends remain queued with status `'sending'` (clock icon).
  Future<void> sendTextMessage({
    required String conversationId,
    required String text,
    String? replyToId,
  }) async {
    final trimmed = text.trim();
    if (trimmed.isEmpty) return;

    await _sendEncryptedMessage(
      conversationId: conversationId,
      kind: 'text',
      encryptedBody: trimmed,
      localPlaintext: trimmed,
      replyToId: replyToId,
    );
  }

  /// Compresses an image aggressively, encrypts bytes with AES-256-GCM,
  /// uploads ciphertext blob, and sends key+nonce inside the E2EE envelope.
  /// If offline, caches the local compressed file and keeps status `'sending'`.
  Future<void> sendImageMessage({
    required String conversationId,
    required String sourceFilePath,
    String? caption,
    String? replyToId,
  }) async {
    final selfId = getSelfUserId();
    if (selfId == null) return;

    final compressed = await compressor.compressImageFile(sourceFilePath);
    final ext = compressed.mimeType == 'image/webp' ? 'webp' : 'jpg';
    final tempId = _uuid.v4();
    final now = DateTime.now().millisecondsSinceEpoch;
    final encryptedBlob = await e2ee.encryptMediaBlob(compressed.bytes);

    final localPath = await _persistDecryptedMediaFile(
      mediaId: 'pending_$tempId',
      bytes: compressed.bytes,
      extension: ext,
    );

    final meta = EncryptedMediaPayloadMeta(
      mediaKey: encryptedBlob.keyBase64,
      mediaNonce: encryptedBlob.nonceBase64,
      mimeType: compressed.mimeType,
      caption: caption?.trim(),
      width: compressed.width,
      height: compressed.height,
    );
    final metaJson = meta.toJsonString();

    await _queueLocalPendingMessage(
      tempId: tempId,
      conversationId: conversationId,
      selfId: selfId,
      kind: 'media',
      localPlaintext: metaJson,
      mediaLocalPath: localPath,
      mediaKey: encryptedBlob.keyBase64,
      mediaNonce: encryptedBlob.nonceBase64,
      replyToId: replyToId,
      createdAt: now,
    );

    try {
      final uploadRes = await api.uploadMediaBytes(
        bytes: encryptedBlob.ciphertextBytes,
        filename: 'void_$now.$ext.enc',
        mimeType: 'application/octet-stream',
        isEncrypted: true,
        width: compressed.width,
        height: compressed.height,
      );
      final media = uploadRes['media'] as Map<String, dynamic>;
      final mediaId = media['id'] as String;

      await _deliverQueuedMessage(
        tempId: tempId,
        conversationId: conversationId,
        kind: 'media',
        encryptedBody: metaJson,
        localPlaintext: metaJson,
        mediaId: mediaId,
        mediaLocalPath: localPath,
        mediaKey: encryptedBlob.keyBase64,
        mediaNonce: encryptedBlob.nonceBase64,
        replyToId: replyToId,
        createdAt: now,
      );
    } catch (err) {
      if (!_isOfflineError(err)) {
        await db.updateMessageStatus(messageId: 'temp:$tempId', status: 'failed');
        rethrow;
      }
      // Offline: stays queued as 'sending' (clock icon) until reconnect.
    }
  }

  /// Encrypts a recorded voice note, uploads ciphertext blob, and sends
  /// symmetric key + duration inside the E2EE envelope.
  Future<void> sendVoiceMessage({
    required String conversationId,
    required String audioFilePath,
    required int durationMs,
    String? replyToId,
  }) async {
    final selfId = getSelfUserId();
    if (selfId == null) return;

    final sourceFile = File(audioFilePath);
    if (!await sourceFile.exists()) {
      throw StateError('Voice recording file is missing.');
    }
    final rawBytes = await sourceFile.readAsBytes();
    if (rawBytes.isEmpty) {
      throw StateError('Voice recording is empty.');
    }

    final ext = p.extension(audioFilePath).replaceFirst('.', '').toLowerCase();
    final resolvedExt = ext.isEmpty ? 'ogg' : ext;
    final mime = switch (resolvedExt) {
      'webm' => 'audio/webm',
      'm4a' || 'mp4' => 'audio/mp4',
      'aac' => 'audio/aac',
      'mp3' => 'audio/mpeg',
      _ => 'audio/ogg',
    };

    final tempId = _uuid.v4();
    final now = DateTime.now().millisecondsSinceEpoch;
    final encryptedBlob = await e2ee.encryptMediaBlob(rawBytes);

    final localPath = await _persistDecryptedMediaFile(
      mediaId: 'pending_$tempId',
      bytes: rawBytes,
      extension: resolvedExt,
    );

    final meta = EncryptedMediaPayloadMeta(
      mediaKey: encryptedBlob.keyBase64,
      mediaNonce: encryptedBlob.nonceBase64,
      mimeType: mime,
      durationMs: durationMs,
    );
    final metaJson = meta.toJsonString();

    await _queueLocalPendingMessage(
      tempId: tempId,
      conversationId: conversationId,
      selfId: selfId,
      kind: 'voice',
      localPlaintext: metaJson,
      mediaLocalPath: localPath,
      mediaKey: encryptedBlob.keyBase64,
      mediaNonce: encryptedBlob.nonceBase64,
      replyToId: replyToId,
      createdAt: now,
    );

    try {
      final uploadRes = await api.uploadMediaBytes(
        bytes: encryptedBlob.ciphertextBytes,
        filename: 'voice_$now.$resolvedExt.enc',
        mimeType: 'application/octet-stream',
        isEncrypted: true,
        durationMs: durationMs,
      );
      final media = uploadRes['media'] as Map<String, dynamic>;
      final mediaId = media['id'] as String;

      await _deliverQueuedMessage(
        tempId: tempId,
        conversationId: conversationId,
        kind: 'voice',
        encryptedBody: metaJson,
        localPlaintext: metaJson,
        mediaId: mediaId,
        mediaLocalPath: localPath,
        mediaKey: encryptedBlob.keyBase64,
        mediaNonce: encryptedBlob.nonceBase64,
        replyToId: replyToId,
        createdAt: now,
      );
    } catch (err) {
      if (!_isOfflineError(err)) {
        await db.updateMessageStatus(messageId: 'temp:$tempId', status: 'failed');
        rethrow;
      }
      // Offline: stays queued as 'sending' (clock icon) until reconnect.
    }
  }

  /// Edits an own text message: re-encrypts, updates Drift immediately, and
  /// calls `PATCH /api/chat/messages/:id`.
  Future<void> editMessage({
    required String messageId,
    required String conversationId,
    required String newText,
  }) async {
    final trimmed = newText.trim();
    if (trimmed.isEmpty) return;

    final selfId = getSelfUserId();
    if (selfId == null) return;

    final encrypted = await _encryptPayload(
      conversationId: conversationId,
      selfId: selfId,
      plaintext: trimmed,
    );
    final now = DateTime.now().millisecondsSinceEpoch;

    await db.markMessageEdited(
      id: messageId,
      plaintext: trimmed,
      editedAt: now,
      ciphertext: encrypted.ciphertext,
      nonce: encrypted.nonce,
      ephemeralPubKey: encrypted.ephemeralPubKey,
    );

    final conv = await db.getConversationById(conversationId);
    if (conv != null && conv.lastMessageId == messageId) {
      await db.updateConversationPreview(
        conversationId: conversationId,
        messageId: messageId,
        preview: trimmed,
        kind: 'text',
        senderId: selfId,
        createdAt: conv.lastMessageAt,
      );
    }

    if (messageId.startsWith('temp:')) {
      return;
    }

    final response = await api.patch<Map<String, dynamic>>(
      '/api/chat/messages/$messageId',
      data: <String, dynamic>{
        'ciphertext': encrypted.ciphertext,
        'nonce': encrypted.nonce,
        'ephemeralPubKey': ?encrypted.ephemeralPubKey,
      },
    );
    final serverEditedAt =
        (response.data?['editedAt'] as num?)?.toInt() ?? now;
    await db.markMessageEdited(
      id: messageId,
      plaintext: trimmed,
      editedAt: serverEditedAt,
      ciphertext: encrypted.ciphertext,
      nonce: encrypted.nonce,
      ephemeralPubKey: encrypted.ephemeralPubKey,
    );
  }

  /// Deletes a message for everyone via `DELETE /api/chat/messages/:id`.
  Future<void> deleteMessageForEveryone({
    required String messageId,
    required String conversationId,
  }) async {
    if (messageId.startsWith('temp:')) {
      await db.deleteMessageLocally(messageId);
      return;
    }
    final response = await api.delete<Map<String, dynamic>>(
      '/api/chat/messages/$messageId',
    );
    final deletedAt = (response.data?['deletedAt'] as num?)?.toInt() ??
        DateTime.now().millisecondsSinceEpoch;
    await db.markMessageDeleted(id: messageId, deletedAt: deletedAt);

    final conv = await db.getConversationById(conversationId);
    if (conv != null && conv.lastMessageId == messageId) {
      await db.updateConversationPreview(
        conversationId: conversationId,
        messageId: messageId,
        preview: 'Message deleted',
        kind: conv.lastMessageKind ?? 'text',
        senderId: conv.lastMessageSenderId ?? '',
        createdAt: conv.lastMessageAt,
      );
    }
  }

  /// Deletes a message strictly from the local device cache.
  Future<void> deleteMessageForMe(String messageId) async {
    await db.deleteMessageLocally(messageId);
  }

  /// Batch-deletes multiple messages (used by multi-select bar).
  Future<void> deleteMessagesBatch(
    List<String> messageIds, {
    required String conversationId,
    required bool forEveryone,
  }) async {
    for (final messageId in messageIds) {
      if (forEveryone) {
        await deleteMessageForEveryone(
          messageId: messageId,
          conversationId: conversationId,
        );
      } else {
        await deleteMessageForMe(messageId);
      }
    }
  }

  /// Automatically retries all locally queued `'sending'` messages in
  /// chronological order once the socket reconnects.
  Future<void> flushPendingMessages() async {
    if (_isFlushing) return;
    final selfId = getSelfUserId();
    if (selfId == null) return;

    _isFlushing = true;
    try {
      final pending = await db.getPendingMessages();
      for (final msg in pending) {
        final tempId = msg.clientTempId ??
            (msg.id.startsWith('temp:') ? msg.id.substring(5) : msg.id);
        final plaintext = msg.plaintext;
        if (plaintext == null) continue;

        try {
          String? mediaId = msg.mediaId;
          final needsBlobUpload = (msg.kind == 'media' ||
                  msg.kind == 'voice' ||
                  msg.kind == 'file' ||
                  msg.kind == 'video') &&
              mediaId == null;
          if (needsBlobUpload) {
            final localPath = msg.mediaLocalPath;
            if (localPath == null || !File(localPath).existsSync()) continue;
            final rawBytes = await File(localPath).readAsBytes();
            final encryptedBlob = await e2ee.encryptMediaBlob(rawBytes);

            final richMeta = RichPayloadMeta.tryParse(plaintext);
            final mediaMeta = EncryptedMediaPayloadMeta.tryParse(plaintext);
            final fallbackMime = switch (msg.kind) {
              'voice' => 'audio/ogg',
              'video' => 'video/mp4',
              'file' => 'application/octet-stream',
              _ => 'image/webp',
            };
            final resolvedMime =
                richMeta?.mimeType ?? mediaMeta?.mimeType ?? fallbackMime;
            final ext = _extensionForMime(resolvedMime, msg.kind);
            final uploadName = richMeta?.fileName != null
                ? '${richMeta!.fileName}.enc'
                : '${msg.kind}_${msg.createdAt}.$ext.enc';

            final uploadRes = await api.uploadMediaBytes(
              bytes: encryptedBlob.ciphertextBytes,
              filename: uploadName,
              mimeType: 'application/octet-stream',
              isEncrypted: true,
              width: richMeta?.width ?? mediaMeta?.width,
              height: richMeta?.height ?? mediaMeta?.height,
              durationMs: richMeta?.durationMs ?? mediaMeta?.durationMs,
            );
            mediaId = (uploadRes['media'] as Map<String, dynamic>)['id'] as String;

            final refreshedMeta = (msg.kind == 'file' || msg.kind == 'video')
                ? RichPayloadMeta(
                    mediaKey: encryptedBlob.keyBase64,
                    mediaNonce: encryptedBlob.nonceBase64,
                    mimeType: resolvedMime,
                    caption: richMeta?.caption ?? mediaMeta?.caption,
                    fileName: richMeta?.fileName,
                    sizeBytes: richMeta?.sizeBytes ?? rawBytes.length,
                    durationMs: richMeta?.durationMs ?? mediaMeta?.durationMs,
                    width: richMeta?.width ?? mediaMeta?.width,
                    height: richMeta?.height ?? mediaMeta?.height,
                  ).toJsonString()
                : EncryptedMediaPayloadMeta(
                    mediaKey: encryptedBlob.keyBase64,
                    mediaNonce: encryptedBlob.nonceBase64,
                    mimeType: resolvedMime,
                    caption: mediaMeta?.caption,
                    width: mediaMeta?.width,
                    height: mediaMeta?.height,
                    durationMs: mediaMeta?.durationMs,
                  ).toJsonString();

            await _deliverQueuedMessage(
              tempId: tempId,
              conversationId: msg.conversationId,
              kind: msg.kind,
              encryptedBody: refreshedMeta,
              localPlaintext: refreshedMeta,
              mediaId: mediaId,
              mediaLocalPath: localPath,
              mediaKey: encryptedBlob.keyBase64,
              mediaNonce: encryptedBlob.nonceBase64,
              replyToId: msg.replyToId,
              createdAt: msg.createdAt,
            );
          } else {
            await _deliverQueuedMessage(
              tempId: tempId,
              conversationId: msg.conversationId,
              kind: msg.kind,
              encryptedBody: plaintext,
              localPlaintext: plaintext,
              mediaId: mediaId,
              mediaLocalPath: msg.mediaLocalPath,
              mediaKey: msg.mediaKey,
              mediaNonce: msg.mediaNonce,
              replyToId: msg.replyToId,
              createdAt: msg.createdAt,
            );
          }
        } catch (err) {
          if (_isOfflineError(err)) {
            // Stop flushing until the next reconnect cycle.
            break;
          }
          await db.updateMessageStatus(messageId: msg.id, status: 'failed');
        }
      }
    } finally {
      _isFlushing = false;
    }
  }

  /// Encrypts and sends any document/archive/audio/file up to 100 MB.
  Future<void> sendFileMessage({
    required String conversationId,
    required String filePath,
    required String fileName,
    String? replyToId,
  }) async {
    final selfId = getSelfUserId();
    if (selfId == null) return;

    final file = File(filePath);
    if (!await file.exists()) throw StateError('Selected file not found.');
    final rawBytes = await file.readAsBytes();
    if (rawBytes.isEmpty) throw StateError('Selected file is empty.');
    if (rawBytes.length > 100 * 1024 * 1024) {
      throw StateError('File exceeds 100 MB limit.');
    }

    final ext = p.extension(fileName).replaceFirst('.', '').toLowerCase();
    final tempId = _uuid.v4();
    final now = DateTime.now().millisecondsSinceEpoch;
    final encryptedBlob = await e2ee.encryptMediaBlob(rawBytes);

    final localPath = await _persistDecryptedMediaFile(
      mediaId: 'pending_$tempId',
      bytes: rawBytes,
      extension: ext.isEmpty ? 'bin' : ext,
    );

    final metaJson = RichPayloadMeta(
      mediaKey: encryptedBlob.keyBase64,
      mediaNonce: encryptedBlob.nonceBase64,
      mimeType: 'application/octet-stream',
      fileName: fileName,
      sizeBytes: rawBytes.length,
    ).toJsonString();

    await _queueLocalPendingMessage(
      tempId: tempId,
      conversationId: conversationId,
      selfId: selfId,
      kind: 'file',
      localPlaintext: metaJson,
      mediaLocalPath: localPath,
      mediaKey: encryptedBlob.keyBase64,
      mediaNonce: encryptedBlob.nonceBase64,
      replyToId: replyToId,
      createdAt: now,
    );

    try {
      final uploadRes = await api.uploadMediaBytes(
        bytes: encryptedBlob.ciphertextBytes,
        filename: '$fileName.enc',
        mimeType: 'application/octet-stream',
        isEncrypted: true,
      );
      final mediaId = (uploadRes['media'] as Map<String, dynamic>)['id'] as String;
      await _deliverQueuedMessage(
        tempId: tempId,
        conversationId: conversationId,
        kind: 'file',
        encryptedBody: metaJson,
        localPlaintext: metaJson,
        mediaId: mediaId,
        mediaLocalPath: localPath,
        mediaKey: encryptedBlob.keyBase64,
        mediaNonce: encryptedBlob.nonceBase64,
        replyToId: replyToId,
        createdAt: now,
      );
    } catch (err) {
      if (!_isOfflineError(err)) {
        await db.updateMessageStatus(messageId: 'temp:$tempId', status: 'failed');
        rethrow;
      }
    }
  }

  /// Encrypts and sends a video message (`kind: 'video'`).
  Future<void> sendVideoMessage({
    required String conversationId,
    required String videoFilePath,
    String? fileName,
    int? durationMs,
    String? replyToId,
  }) async {
    final selfId = getSelfUserId();
    if (selfId == null) return;

    final file = File(videoFilePath);
    if (!await file.exists()) throw StateError('Video file not found.');
    final rawBytes = await file.readAsBytes();
    if (rawBytes.isEmpty) throw StateError('Video file is empty.');
    if (rawBytes.length > 100 * 1024 * 1024) {
      throw StateError('Video exceeds 100 MB limit.');
    }

    final resolvedName = fileName ?? p.basename(videoFilePath);
    final ext = p.extension(resolvedName).replaceFirst('.', '').toLowerCase();
    final tempId = _uuid.v4();
    final now = DateTime.now().millisecondsSinceEpoch;
    final encryptedBlob = await e2ee.encryptMediaBlob(rawBytes);

    final localPath = await _persistDecryptedMediaFile(
      mediaId: 'pending_$tempId',
      bytes: rawBytes,
      extension: ext.isEmpty ? 'mp4' : ext,
    );

    final metaJson = RichPayloadMeta(
      mediaKey: encryptedBlob.keyBase64,
      mediaNonce: encryptedBlob.nonceBase64,
      mimeType: ext == 'mov'
          ? 'video/quicktime'
          : (ext == 'webm' ? 'video/webm' : 'video/mp4'),
      fileName: resolvedName,
      sizeBytes: rawBytes.length,
      durationMs: durationMs,
    ).toJsonString();

    await _queueLocalPendingMessage(
      tempId: tempId,
      conversationId: conversationId,
      selfId: selfId,
      kind: 'video',
      localPlaintext: metaJson,
      mediaLocalPath: localPath,
      mediaKey: encryptedBlob.keyBase64,
      mediaNonce: encryptedBlob.nonceBase64,
      replyToId: replyToId,
      createdAt: now,
    );

    try {
      final uploadRes = await api.uploadMediaBytes(
        bytes: encryptedBlob.ciphertextBytes,
        filename: 'vid_$now.${ext.isEmpty ? 'mp4' : ext}.enc',
        mimeType: 'application/octet-stream',
        isEncrypted: true,
        durationMs: durationMs,
      );
      final mediaId = (uploadRes['media'] as Map<String, dynamic>)['id'] as String;
      await _deliverQueuedMessage(
        tempId: tempId,
        conversationId: conversationId,
        kind: 'video',
        encryptedBody: metaJson,
        localPlaintext: metaJson,
        mediaId: mediaId,
        mediaLocalPath: localPath,
        mediaKey: encryptedBlob.keyBase64,
        mediaNonce: encryptedBlob.nonceBase64,
        replyToId: replyToId,
        createdAt: now,
      );
    } catch (err) {
      if (!_isOfflineError(err)) {
        await db.updateMessageStatus(messageId: 'temp:$tempId', status: 'failed');
        rethrow;
      }
    }
  }

  /// Sends an E2EE GPS location message (`kind: 'location'`).
  Future<void> sendLocationMessage({
    required String conversationId,
    required double lat,
    required double lng,
    String? label,
    String? replyToId,
  }) async {
    final json = RichPayloadMeta(
      lat: lat,
      lng: lng,
      label: label ?? 'Current location',
    ).toJsonString();
    await _sendEncryptedMessage(
      conversationId: conversationId,
      kind: 'location',
      encryptedBody: json,
      localPlaintext: json,
      replyToId: replyToId,
    );
  }

  /// Sends an E2EE GIF message (`kind: 'gif'`).
  Future<void> sendGifMessage({
    required String conversationId,
    required String gifUrl,
    required String previewUrl,
    String? title,
    int? width,
    int? height,
    String? replyToId,
  }) async {
    final json = RichPayloadMeta(
      gifUrl: gifUrl,
      gifPreviewUrl: previewUrl,
      gifTitle: title,
      width: width,
      height: height,
    ).toJsonString();
    await _sendEncryptedMessage(
      conversationId: conversationId,
      kind: 'gif',
      encryptedBody: json,
      localPlaintext: json,
      replyToId: replyToId,
    );
  }

  /// Downloads, decrypts, and caches an encrypted media/voice/file/video blob locally.
  Future<String> ensureLocalDecryptedMedia(LocalMessage message) async {
    if (message.mediaLocalPath != null) {
      final f = File(message.mediaLocalPath!);
      if (await f.exists()) return f.path;
    }

    final mediaId = message.mediaId;
    if (mediaId == null || mediaId.isEmpty) {
      throw StateError('Message has no media attachment.');
    }

    final meta = EncryptedMediaPayloadMeta.tryParse(message.plaintext);
    final rich = RichPayloadMeta.tryParse(message.plaintext);
    final keyB64 = message.mediaKey ?? meta?.mediaKey ?? rich?.mediaKey;
    final nonceB64 = message.mediaNonce ?? meta?.mediaNonce ?? rich?.mediaNonce;
    if (keyB64 == null || nonceB64 == null) {
      throw StateError('Missing media decryption key.');
    }

    final cipherBytes = await api.downloadMediaBytes(mediaId);
    final clearBytes = await e2ee.decryptMediaBlob(
      ciphertextBytes: cipherBytes,
      keyBase64: keyB64,
      nonceBase64: nonceB64,
    );

    final fileExt = rich?.fileName != null
        ? p.extension(rich!.fileName!).replaceFirst('.', '').toLowerCase()
        : '';
    final ext = fileExt.isNotEmpty
        ? fileExt
        : _extensionForMime(meta?.mimeType ?? rich?.mimeType, message.kind);
    final localPath = await _persistDecryptedMediaFile(
      mediaId: mediaId,
      bytes: clearBytes,
      extension: ext,
    );
    await db.updateMessageMediaLocalPath(
      messageId: message.id,
      localPath: localPath,
    );
    return localPath;
  }

  /// Toggles an emoji reaction via REST (server fans out WS update).
  Future<void> toggleReaction({
    required String messageId,
    required String emoji,
  }) async {
    final response = await api.post<Map<String, dynamic>>(
      '/api/chat/messages/$messageId/reactions',
      data: <String, dynamic>{'emoji': emoji},
    );
    final data = response.data;
    if (data == null) return;
    final msg = await db.getMessageById(messageId);
    if (msg == null) return;
    final updated = ReactionsCodec.applyEvent(
      existingJson: msg.reactionsJson,
      emoji: data['emoji'] as String,
      userId: data['userId'] as String,
      action: data['action'] as String,
    );
    await db.updateMessageReactions(messageId: messageId, reactionsJson: updated);
  }

  /// Marks all messages in a conversation as read on server and locally.
  Future<void> markConversationRead(
    String conversationId, {
    String? latestMessageId,
  }) async {
    await db.clearUnreadCount(conversationId);
    try {
      await api.patch<Map<String, dynamic>>(
        '/api/chat/conversations/$conversationId/read',
        data: <String, dynamic>{'messageId': ?latestMessageId},
      );
    } catch (_) {
      // Non-fatal while offline; next open/sync retries.
    }
  }

  /// Processes an incoming real-time WebSocket event into Drift.
  Future<void> handleWsEvent(
    WsServerEvent event, {
    required void Function(String convId, String userId, bool isTyping)
        onTyping,
  }) async {
    final selfId = getSelfUserId();
    if (selfId == null) return;

    switch (event) {
      case WsMessageNewEvent(:final message):
        final existing = await db.getMessageById(message.id);
        final tempMatch = message.clientTempId != null
            ? await db.getMessageByTempId(message.clientTempId!)
            : null;

        String? plaintext = existing?.plaintext ?? tempMatch?.plaintext;
        if (message.deletedAt == null) {
          if (message.kind == 'call') {
            plaintext = message.ciphertext;
          } else {
            plaintext ??= await _tryDecryptMessage(
              selfId: selfId,
              senderId: message.senderId,
              ciphertext: message.ciphertext,
              nonce: message.nonce,
              ephemeralPubKey: message.ephemeralPubKey,
            );
          }
        } else {
          plaintext = null;
        }

        final meta = EncryptedMediaPayloadMeta.tryParse(plaintext);
        final companion = LocalMessagesCompanion(
          id: Value(message.id),
          clientTempId: Value(message.clientTempId),
          conversationId: Value(message.conversationId),
          senderId: Value(message.senderId),
          kind: Value(message.kind),
          ciphertext: Value(message.deletedAt != null ? '' : message.ciphertext),
          nonce: Value(message.deletedAt != null ? '' : message.nonce),
          ephemeralPubKey:
              Value(message.deletedAt != null ? null : message.ephemeralPubKey),
          plaintext: Value(plaintext),
          mediaId: Value(message.deletedAt != null ? null : message.mediaId),
          mediaKey: Value(meta?.mediaKey ?? tempMatch?.mediaKey),
          mediaNonce: Value(meta?.mediaNonce ?? tempMatch?.mediaNonce),
          mediaLocalPath: tempMatch?.mediaLocalPath != null
              ? Value(tempMatch!.mediaLocalPath)
              : const Value.absent(),
          replyToId: Value(message.replyToId),
          status: Value(message.senderId == selfId ? 'sent' : 'delivered'),
          expiresAt: Value(message.expiresAt),
          editedAt: Value(message.editedAt),
          deletedAt: Value(message.deletedAt),
          createdAt: Value(message.createdAt),
        );

        if (message.clientTempId != null && message.senderId == selfId) {
          await db.reconcileOptimisticMessage(
            clientTempId: message.clientTempId!,
            serverMessage: companion,
          );
        } else {
          await db.upsertMessage(companion);
        }

        final conv = await db.getConversationById(message.conversationId);
        if (conv == null) {
          await syncConversations();
        } else {
          final isViewing = getActiveConversationId() == message.conversationId;
          final isIncoming = message.senderId != selfId;
          await db.updateConversationPreview(
            conversationId: message.conversationId,
            messageId: message.id,
            preview: formatMessagePreview(
              kind: message.kind,
              plaintext: plaintext,
              isDeleted: message.deletedAt != null,
              selfId: selfId,
            ),
            kind: message.kind,
            senderId: message.senderId,
            createdAt: message.createdAt,
            incrementUnread: isIncoming && !isViewing,
          );
        }

        if (message.senderId != selfId) {
          final isViewing = getActiveConversationId() == message.conversationId;
          ws.sendAck(
            messageId: message.id,
            conversationId: message.conversationId,
            status: isViewing ? 'read' : 'delivered',
          );
        }

      case WsMessageEditEvent(
          :final conversationId,
          :final messageId,
          :final ciphertext,
          :final nonce,
          :final ephemeralPubKey,
          :final editedAt,
        ):
        final existing = await db.getMessageById(messageId);
        if (existing == null || existing.deletedAt != null) return;
        String? plaintext = existing.senderId == selfId
            ? existing.plaintext
            : await _tryDecryptMessage(
                selfId: selfId,
                senderId: existing.senderId,
                ciphertext: ciphertext,
                nonce: nonce,
                ephemeralPubKey: ephemeralPubKey,
              );
        plaintext ??= GroupE2eeEnvelope.isGroupCiphertext(ciphertext, nonce)
            ? await GroupE2eeEnvelope.decrypt(
                e2ee: e2ee,
                selfUserId: selfId,
                ciphertext: ciphertext,
              )
            : existing.plaintext;
        if (plaintext == null) return;

        await db.markMessageEdited(
          id: messageId,
          plaintext: plaintext,
          editedAt: editedAt,
          ciphertext: ciphertext,
          nonce: nonce,
          ephemeralPubKey: ephemeralPubKey,
        );
        final conv = await db.getConversationById(conversationId);
        if (conv != null && conv.lastMessageId == messageId) {
          await db.updateConversationPreview(
            conversationId: conversationId,
            messageId: messageId,
            preview: formatMessagePreview(
              kind: existing.kind,
              plaintext: plaintext,
            ),
            kind: existing.kind,
            senderId: existing.senderId,
            createdAt: conv.lastMessageAt,
          );
        }

      case WsMessageDeleteEvent(
          :final conversationId,
          :final messageId,
          :final deletedAt,
        ):
        final existing = await db.getMessageById(messageId);
        await db.markMessageDeleted(id: messageId, deletedAt: deletedAt);
        final conv = await db.getConversationById(conversationId);
        if (conv != null && conv.lastMessageId == messageId) {
          await db.updateConversationPreview(
            conversationId: conversationId,
            messageId: messageId,
            preview: 'Message deleted',
            kind: existing?.kind ?? conv.lastMessageKind ?? 'text',
            senderId: existing?.senderId ?? conv.lastMessageSenderId ?? '',
            createdAt: conv.lastMessageAt,
          );
        }

      case WsMessageAckEvent(:final messageId, :final status, :final userId):
        if (userId == selfId) return;
        final msg = await db.getMessageById(messageId);
        if (msg == null) return;
        if (receiptStatusRank(status) > receiptStatusRank(msg.status)) {
          await db.updateMessageStatus(messageId: messageId, status: status);
        }

      case WsTypingEvent(:final conversationId, :final userId, :final isTyping):
        if (userId == selfId) return;
        onTyping(conversationId, userId, isTyping);

      case WsPresenceEvent(:final userId, :final isActive, :final lastSeenAt):
        await db.setUserPresence(
          userId: userId,
          isOnline: isActive,
          lastSeenAt: lastSeenAt,
        );

      case WsReactionEvent(
          :final messageId,
          :final userId,
          :final emoji,
          :final action,
        ):
        final msg = await db.getMessageById(messageId);
        if (msg == null || msg.deletedAt != null) return;
        final updated = ReactionsCodec.applyEvent(
          existingJson: msg.reactionsJson,
          emoji: emoji,
          userId: userId,
          action: action,
        );
        await db.updateMessageReactions(
          messageId: messageId,
          reactionsJson: updated,
        );

      case WsConversationUpdatedEvent():
        await syncConversations();

      case WsCallIncomingEvent():
      case WsCallRingingEvent():
      case WsCallAcceptedEvent():
      case WsCallDeclinedEvent():
      case WsCallEndedEvent():
      case WsCallOfferEvent():
      case WsCallAnswerEvent():
      case WsCallIceEvent():
      case WsCallVideoUpgradeRequestEvent():
      case WsCallVideoUpgradeResponseEvent():
      case WsCallPromotedToConferenceEvent():
        // Handled by CallController.
        break;

      case WsGroupCallRingEvent():
      case WsGroupCallParticipantsEvent():
      case WsGroupCallOfferEvent():
      case WsGroupCallAnswerEvent():
      case WsGroupCallIceEvent():
      case WsGroupCallEndedEvent():
        // Handled by GroupCallController.
        break;

      case WsErrorEvent(:final ref):
        if (ref != null && ref.isNotEmpty) {
          final tempMsg = await db.getMessageByTempId(ref);
          if (tempMsg != null && tempMsg.status == 'sending') {
            await db.updateMessageStatus(
              messageId: tempMsg.id,
              status: 'failed',
            );
          }
        }
      case WsPongEvent():
        break;
    }
  }

  Future<void> _sendEncryptedMessage({
    required String conversationId,
    required String kind,
    required String encryptedBody,
    required String localPlaintext,
    String? mediaId,
    String? mediaLocalPath,
    String? mediaKey,
    String? mediaNonce,
    String? replyToId,
  }) async {
    final selfId = getSelfUserId();
    if (selfId == null) return;

    final tempId = _uuid.v4();
    final now = DateTime.now().millisecondsSinceEpoch;

    // Always write the optimistic 'sending' row (clock icon) immediately.
    await _queueLocalPendingMessage(
      tempId: tempId,
      conversationId: conversationId,
      selfId: selfId,
      kind: kind,
      localPlaintext: localPlaintext,
      mediaId: mediaId,
      mediaLocalPath: mediaLocalPath,
      mediaKey: mediaKey,
      mediaNonce: mediaNonce,
      replyToId: replyToId,
      createdAt: now,
    );

    try {
      await _deliverQueuedMessage(
        tempId: tempId,
        conversationId: conversationId,
        kind: kind,
        encryptedBody: encryptedBody,
        localPlaintext: localPlaintext,
        mediaId: mediaId,
        mediaLocalPath: mediaLocalPath,
        mediaKey: mediaKey,
        mediaNonce: mediaNonce,
        replyToId: replyToId,
        createdAt: now,
      );
    } catch (err) {
      if (_isOfflineError(err)) {
        // Silent offline queue — stays in Drift with clock icon until reconnect.
        return;
      }
      await db.updateMessageStatus(messageId: 'temp:$tempId', status: 'failed');
      rethrow;
    }
  }

  Future<void> _queueLocalPendingMessage({
    required String tempId,
    required String conversationId,
    required String selfId,
    required String kind,
    required String localPlaintext,
    String? mediaId,
    String? mediaLocalPath,
    String? mediaKey,
    String? mediaNonce,
    String? replyToId,
    required int createdAt,
  }) async {
    await db.upsertMessage(
      LocalMessagesCompanion(
        id: Value('temp:$tempId'),
        clientTempId: Value(tempId),
        conversationId: Value(conversationId),
        senderId: Value(selfId),
        kind: Value(kind),
        ciphertext: const Value(''),
        nonce: const Value(''),
        plaintext: Value(localPlaintext),
        mediaId: Value(mediaId),
        mediaLocalPath: Value(mediaLocalPath),
        mediaKey: Value(mediaKey),
        mediaNonce: Value(mediaNonce),
        replyToId: Value(replyToId),
        status: const Value('sending'),
        createdAt: Value(createdAt),
      ),
    );
    await db.updateConversationPreview(
      conversationId: conversationId,
      messageId: 'temp:$tempId',
      preview: formatMessagePreview(kind: kind, plaintext: localPlaintext),
      kind: kind,
      senderId: selfId,
      createdAt: createdAt,
    );
  }

  Future<void> _deliverQueuedMessage({
    required String tempId,
    required String conversationId,
    required String kind,
    required String encryptedBody,
    required String localPlaintext,
    String? mediaId,
    String? mediaLocalPath,
    String? mediaKey,
    String? mediaNonce,
    String? replyToId,
    required int createdAt,
  }) async {
    final selfId = getSelfUserId();
    if (selfId == null) return;

    final encrypted = await _encryptPayload(
      conversationId: conversationId,
      selfId: selfId,
      plaintext: encryptedBody,
    );

    final sentViaWs = ws.sendMessage(
      conversationId: conversationId,
      kind: kind,
      ciphertext: encrypted.ciphertext,
      nonce: encrypted.nonce,
      ephemeralPubKey: encrypted.ephemeralPubKey,
      clientTempId: tempId,
      mediaId: mediaId,
      replyToId: replyToId,
    );

    if (sentViaWs) return;

    final response = await api.post<Map<String, dynamic>>(
      '/api/chat/conversations/$conversationId/messages',
      data: <String, dynamic>{
        'clientTempId': tempId,
        'kind': kind,
        'ciphertext': encrypted.ciphertext,
        'nonce': encrypted.nonce,
        'ephemeralPubKey': ?encrypted.ephemeralPubKey,
        'mediaId': ?mediaId,
        'replyToId': ?replyToId,
      },
    );
    final msg = response.data?['message'] as Map<String, dynamic>?;
    if (msg != null) {
      final serverId = msg['id'] as String;
      await db.reconcileOptimisticMessage(
        clientTempId: tempId,
        serverMessage: LocalMessagesCompanion(
          id: Value(serverId),
          clientTempId: Value(tempId),
          conversationId: Value(conversationId),
          senderId: Value(selfId),
          kind: Value(kind),
          ciphertext: Value(encrypted.ciphertext),
          nonce: Value(encrypted.nonce),
          ephemeralPubKey: Value(encrypted.ephemeralPubKey),
          plaintext: Value(localPlaintext),
          mediaId: Value(mediaId),
          mediaLocalPath: Value(mediaLocalPath),
          mediaKey: Value(mediaKey),
          mediaNonce: Value(mediaNonce),
          replyToId: Value(replyToId),
          status: const Value('sent'),
          expiresAt: Value((msg['expiresAt'] as num?)?.toInt()),
          createdAt: Value((msg['createdAt'] as num?)?.toInt() ?? createdAt),
        ),
      );
      await db.updateConversationPreview(
        conversationId: conversationId,
        messageId: serverId,
        preview: formatMessagePreview(kind: kind, plaintext: localPlaintext),
        kind: kind,
        senderId: selfId,
        createdAt: (msg['createdAt'] as num?)?.toInt() ?? createdAt,
      );
    }
  }

  Future<({String ciphertext, String nonce, String? ephemeralPubKey})>
      _encryptPayload({
    required String conversationId,
    required String selfId,
    required String plaintext,
  }) async {
    final conv = await db.getConversationById(conversationId);
    if (conv == null) {
      throw StateError('Conversation not found locally.');
    }

    if (conv.type == 'dm') {
      final peerId = conv.peerUserId;
      if (peerId == null) throw StateError('Missing DM recipient.');
      final bundle = await _fetchKeyBundle(peerId);
      final valid = await e2ee.verifyPrekeyBundle(
        identityPubKeyB64: bundle.identityPubKey,
        signedPrekeyPubB64: bundle.signedPrekeyPub,
        signedPrekeySigB64: bundle.signedPrekeySig,
      );
      if (!valid) {
        throw StateError('Recipient signed prekey signature verification failed.');
      }
      // Dual-recipient envelope: encrypt once with random AES-256-GCM key and
      // wrap for BOTH sender and recipient so history survives reinstalls.
      final selfPrekeyPub = await e2ee.getSignedPrekeyPublicKey();
      final ciphertext = await e2ee.encryptForMultiple(
        plaintext: plaintext,
        recipientPubKeys: <String, String>{
          selfId: selfPrekeyPub,
          peerId: bundle.signedPrekeyPub,
        },
      );
      return (
        ciphertext: ciphertext,
        nonce: GroupE2eeEnvelope.markerNonce,
        ephemeralPubKey: null,
      );
    }

    final memberIds = await _getMemberIds(conversationId, selfId);
    final bundles = await Future.wait(memberIds.map(_fetchKeyBundle));
    final ciphertext = await GroupE2eeEnvelope.encrypt(
      e2ee: e2ee,
      plaintext: plaintext,
      recipientBundles: bundles,
    );
    return (
      ciphertext: ciphertext,
      nonce: GroupE2eeEnvelope.markerNonce,
      ephemeralPubKey: null,
    );
  }

  Future<PeerKeyBundle> _fetchKeyBundle(String userId) async {
    final cached = _bundleCache[userId];
    if (cached != null) return cached;

    final response = await api.get<Map<String, dynamic>>('/api/auth/keys/$userId');
    final data = response.data;
    if (data == null) throw StateError('Key bundle missing for user $userId');
    final bundle = PeerKeyBundle.fromJson(data);
    _bundleCache[userId] = bundle;
    return bundle;
  }

  Future<List<String>> _getMemberIds(String conversationId, String selfId) async {
    final cached = _memberIdsCache[conversationId];
    if (cached != null && cached.isNotEmpty) return cached;

    await syncConversations();
    final refreshed = _memberIdsCache[conversationId];
    if (refreshed != null && refreshed.isNotEmpty) return refreshed;
    return <String>[selfId];
  }

  Future<void> _cacheConversationObject(
    Map<String, dynamic> conv, {
    required String selfId,
  }) async {
    final convId = conv['id'] as String;
    final type = (conv['type'] as String?) ?? 'dm';
    final now = DateTime.now().millisecondsSinceEpoch;
    final rawMembers = conv['members'];
    final memberList = rawMembers is List
        ? rawMembers.whereType<Map<String, dynamic>>().toList(growable: false)
        : const <Map<String, dynamic>>[];

    _memberIdsCache[convId] =
        memberList.map((m) => m['id'] as String).toList(growable: false);

    Map<String, dynamic>? peer;
    for (final m in memberList) {
      final memberId = m['id'] as String;
      if (memberId != selfId && type == 'dm') peer = m;
      await db.upsertUser(
        LocalUsersCompanion(
          id: Value(memberId),
          username: Value((m['username'] as String?) ?? ''),
          displayName: Value((m['displayName'] as String?) ?? ''),
          avatarUrl: Value(m['avatarUrl'] as String?),
          identityPubKey: Value((m['identityPubKey'] as String?) ?? ''),
          isOnline: Value(m['online'] as bool? ?? false),
          lastSeenAt: Value((m['lastSeenAt'] as num?)?.toInt()),
          updatedAt: Value(now),
        ),
      );
    }

    await db.upsertConversation(
      LocalConversationsCompanion(
        id: Value(convId),
        type: Value(type),
        title: Value(conv['title'] as String?),
        avatarUrl: Value(conv['avatarUrl'] as String?),
        peerUserId: Value(peer?['id'] as String?),
        peerUsername: Value(peer?['username'] as String?),
        peerDisplayName: Value(peer?['displayName'] as String?),
        peerAvatarUrl: Value(peer?['avatarUrl'] as String?),
        peerIdentityPubKey: Value(peer?['identityPubKey'] as String?),
        disappearSeconds: Value((conv['disappearSeconds'] as num?)?.toInt()),
        lastMessageAt: Value((conv['lastMessageAt'] as num?)?.toInt() ?? now),
        isOnline: Value(peer?['online'] as bool? ?? false),
        lastSeenAt: Value((peer?['lastSeenAt'] as num?)?.toInt()),
        updatedAt: Value(now),
      ),
    );
  }

  Future<String?> _tryDecryptMessage({
    required String selfId,
    required String senderId,
    required String ciphertext,
    required String nonce,
    required String? ephemeralPubKey,
  }) async {
    if (ciphertext.isEmpty) return null;

    if (GroupE2eeEnvelope.isGroupCiphertext(ciphertext, nonce)) {
      try {
        return await e2ee.decryptForSelf(
          payloadJson: ciphertext,
          selfUserId: selfId,
        );
      } catch (_) {
        return null;
      }
    }

    if (ephemeralPubKey == null || ephemeralPubKey.isEmpty) return null;
    if (senderId == selfId) return null;

    try {
      return await e2ee.decryptFromSender(
        ciphertextB64: ciphertext,
        nonceB64: nonce,
        ephemeralPubKeyB64: ephemeralPubKey,
      );
    } catch (_) {
      return null;
    }
  }

  String _deriveMessageStatus({
    required String senderId,
    required String selfId,
    required List<dynamic> receipts,
    required String fallback,
  }) {
    if (senderId != selfId) return 'delivered';
    var best = fallback == 'sending' ? 'sent' : fallback;
    for (final entry in receipts) {
      if (entry is! Map) continue;
      if (entry['userId'] == selfId) continue;
      final s = entry['status'] as String?;
      if (s != null && receiptStatusRank(s) > receiptStatusRank(best)) {
        best = s;
      }
    }
    return best;
  }

  Future<String> _persistDecryptedMediaFile({
    required String mediaId,
    required Uint8List bytes,
    required String extension,
  }) async {
    final docs = await getApplicationDocumentsDirectory();
    final cacheDir = Directory(p.join(docs.path, 'voidchat_media'));
    if (!await cacheDir.exists()) {
      await cacheDir.create(recursive: true);
    }
    final target = File(p.join(cacheDir.path, '$mediaId.$extension'));
    await target.writeAsBytes(bytes, flush: true);
    return target.path;
  }

  String _extensionForMime(String? mime, String kind) {
    return switch (mime) {
      'image/webp' => 'webp',
      'image/jpeg' => 'jpg',
      'image/png' => 'png',
      'image/gif' => 'gif',
      'audio/webm' => 'webm',
      'audio/ogg' => 'ogg',
      'audio/mp4' || 'audio/m4a' || 'audio/x-m4a' => 'm4a',
      'audio/aac' => 'aac',
      'audio/mpeg' => 'mp3',
      'video/mp4' => 'mp4',
      'video/quicktime' => 'mov',
      'video/webm' => 'webm',
      'video/x-matroska' => 'mkv',
      'application/pdf' => 'pdf',
      'application/zip' || 'application/x-zip-compressed' => 'zip',
      'text/plain' => 'txt',
      _ => kind == 'voice' ? 'ogg' : (kind == 'video' ? 'mp4' : 'bin'),
    };
  }
}

final chatRepositoryProvider = Provider<ChatRepository>((ref) {
  return ChatRepository(
    db: ref.watch(databaseProvider),
    api: ref.watch(apiClientProvider),
    ws: ref.watch(wsClientProvider),
    e2ee: ref.watch(e2eeServiceProvider),
    compressor: ref.watch(mediaCompressorProvider),
    getSelfUserId: () => ref.read(authStateProvider).session?.userId,
    getActiveConversationId: () => ref.read(activeConversationProvider),
  );
});

final conversationsStreamProvider = StreamProvider<List<LocalConversation>>((ref) {
  return ref.watch(databaseProvider).watchConversations();
});

final messagesStreamProvider =
    StreamProvider.family<List<LocalMessage>, String>((ref, conversationId) {
  return ref.watch(databaseProvider).watchMessages(conversationId);
});

/// Binds the WS event stream, reconnect conversation sync, and automatic
/// offline pending-queue flushing while authenticated.
final chatSyncControllerProvider = Provider<void>((ref) {
  final auth = ref.watch(authStateProvider);
  if (!auth.isAuthenticated) return;

  final repo = ref.read(chatRepositoryProvider);
  final ws = ref.read(wsClientProvider);

  unawaited(repo.syncConversations().catchError((_) {}));
  if (ws.isConnected) {
    unawaited(repo.flushPendingMessages());
  }

  final sub = ws.events.listen((event) {
    unawaited(
      repo.handleWsEvent(
        event,
        onTyping: (convId, userId, isTyping) {
          ref.read(typingUsersProvider.notifier).setTyping(
                conversationId: convId,
                userId: userId,
                isTyping: isTyping,
              );
        },
      ),
    );
  });

  final statusSub = ws.statusStream.listen((status) {
    if (status == WsConnectionStatus.connected) {
      unawaited(repo.flushPendingMessages());
      unawaited(repo.syncConversations().catchError((_) {}));
    }
  });

  ref.onDispose(() {
    unawaited(sub.cancel());
    unawaited(statusSub.cancel());
  });
});
