import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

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

const _uuid = Uuid();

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
      // Auto-expire typing indicator if stop event never arrives.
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

/// Offline-first repository orchestrating Drift, REST API, E2EE, and WS events.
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
    final presenceIds = <String>{};

    for (final item in rawList.whereType<Map<String, dynamic>>()) {
      final convId = item['id'] as String;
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

        // Preserve locally decrypted plaintext if already cached in Drift.
        String? cachedPlain;
        if (lastMsgId != null) {
          final existing = await db.getMessageById(lastMsgId);
          cachedPlain = existing?.plaintext;
        }

        if (cachedPlain == null && lastMsgSenderId != null) {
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
        );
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
          updatedAt: Value(now),
        ),
      );
    }

    if (convCompanions.isNotEmpty) {
      await db.upsertConversations(convCompanions);
    }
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

      final existing = await db.getMessageById(msgId);
      String? plaintext = existing?.plaintext;
      plaintext ??= await _tryDecryptMessage(
        selfId: selfId,
        senderId: senderId,
        ciphertext: ciphertext,
        nonce: nonce,
        ephemeralPubKey: ephemeralPubKey,
      );

      String? mediaKey = existing?.mediaKey;
      String? mediaNonce = existing?.mediaNonce;
      if ((kind == 'media' || kind == 'voice' || kind == 'snap') &&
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
          ciphertext: Value(ciphertext),
          nonce: Value(nonce),
          ephemeralPubKey: Value(ephemeralPubKey),
          plaintext: Value(plaintext),
          mediaId: Value(item['mediaId'] as String?),
          mediaLocalPath: existing?.mediaLocalPath != null
              ? Value(existing!.mediaLocalPath)
              : const Value.absent(),
          mediaKey: Value(mediaKey),
          mediaNonce: Value(mediaNonce),
          replyToId: Value(item['replyToId'] as String?),
          reactionsJson: Value(reactionsJson),
          status: Value(status),
          expiresAt: Value((item['expiresAt'] as num?)?.toInt()),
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
  Future<void> sendImageMessage({
    required String conversationId,
    required String sourceFilePath,
    String? caption,
    String? replyToId,
  }) async {
    final compressed = await compressor.compressImageFile(sourceFilePath);
    final encryptedBlob = await e2ee.encryptMediaBlob(compressed.bytes);

    final ext = compressed.mimeType == 'image/webp' ? 'webp' : 'jpg';
    final uploadRes = await api.uploadMediaBytes(
      bytes: encryptedBlob.ciphertextBytes,
      filename: 'void_${DateTime.now().millisecondsSinceEpoch}.$ext.enc',
      mimeType: 'application/octet-stream',
      isEncrypted: true,
      width: compressed.width,
      height: compressed.height,
    );
    final media = uploadRes['media'] as Map<String, dynamic>;
    final mediaId = media['id'] as String;

    final localPath = await _persistDecryptedMediaFile(
      mediaId: mediaId,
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

    await _sendEncryptedMessage(
      conversationId: conversationId,
      kind: 'media',
      encryptedBody: meta.toJsonString(),
      localPlaintext: meta.toJsonString(),
      mediaId: mediaId,
      mediaLocalPath: localPath,
      mediaKey: encryptedBlob.keyBase64,
      mediaNonce: encryptedBlob.nonceBase64,
      replyToId: replyToId,
    );
  }

  /// Encrypts a recorded voice note, uploads ciphertext blob, and sends
  /// symmetric key + duration inside the E2EE envelope.
  Future<void> sendVoiceMessage({
    required String conversationId,
    required String audioFilePath,
    required int durationMs,
    String? replyToId,
  }) async {
    final rawBytes = await File(audioFilePath).readAsBytes();
    final encryptedBlob = await e2ee.encryptMediaBlob(rawBytes);
    final ext = p.extension(audioFilePath).replaceFirst('.', '');
    final resolvedExt = ext.isEmpty ? 'ogg' : ext;

    final uploadRes = await api.uploadMediaBytes(
      bytes: encryptedBlob.ciphertextBytes,
      filename: 'voice_${DateTime.now().millisecondsSinceEpoch}.$resolvedExt.enc',
      mimeType: 'application/octet-stream',
      isEncrypted: true,
      durationMs: durationMs,
    );
    final media = uploadRes['media'] as Map<String, dynamic>;
    final mediaId = media['id'] as String;

    final localPath = await _persistDecryptedMediaFile(
      mediaId: mediaId,
      bytes: rawBytes,
      extension: resolvedExt,
    );

    final meta = EncryptedMediaPayloadMeta(
      mediaKey: encryptedBlob.keyBase64,
      mediaNonce: encryptedBlob.nonceBase64,
      mimeType: switch (resolvedExt.toLowerCase()) {
        'webm' => 'audio/webm',
        'm4a' || 'mp4' => 'audio/mp4',
        _ => 'audio/ogg',
      },
      durationMs: durationMs,
    );

    await _sendEncryptedMessage(
      conversationId: conversationId,
      kind: 'voice',
      encryptedBody: meta.toJsonString(),
      localPlaintext: meta.toJsonString(),
      mediaId: mediaId,
      mediaLocalPath: localPath,
      mediaKey: encryptedBlob.keyBase64,
      mediaNonce: encryptedBlob.nonceBase64,
      replyToId: replyToId,
    );
  }

  /// Downloads, decrypts, and caches an encrypted media/voice blob locally.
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
    final keyB64 = message.mediaKey ?? meta?.mediaKey;
    final nonceB64 = message.mediaNonce ?? meta?.mediaNonce;
    if (keyB64 == null || nonceB64 == null) {
      throw StateError('Missing media decryption key.');
    }

    final cipherBytes = await api.downloadMediaBytes(mediaId);
    final clearBytes = await e2ee.decryptMediaBlob(
      ciphertextBytes: cipherBytes,
      keyBase64: keyB64,
      nonceBase64: nonceB64,
    );

    final ext = _extensionForMime(meta?.mimeType, message.kind);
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
        plaintext ??= await _tryDecryptMessage(
          selfId: selfId,
          senderId: message.senderId,
          ciphertext: message.ciphertext,
          nonce: message.nonce,
          ephemeralPubKey: message.ephemeralPubKey,
        );

        final meta = EncryptedMediaPayloadMeta.tryParse(plaintext);
        final companion = LocalMessagesCompanion(
          id: Value(message.id),
          clientTempId: Value(message.clientTempId),
          conversationId: Value(message.conversationId),
          senderId: Value(message.senderId),
          kind: Value(message.kind),
          ciphertext: Value(message.ciphertext),
          nonce: Value(message.nonce),
          ephemeralPubKey: Value(message.ephemeralPubKey),
          plaintext: Value(plaintext),
          mediaId: Value(message.mediaId),
          mediaKey: Value(meta?.mediaKey ?? tempMatch?.mediaKey),
          mediaNonce: Value(meta?.mediaNonce ?? tempMatch?.mediaNonce),
          mediaLocalPath: tempMatch?.mediaLocalPath != null
              ? Value(tempMatch!.mediaLocalPath)
              : const Value.absent(),
          replyToId: Value(message.replyToId),
          status: Value(message.senderId == selfId ? 'sent' : 'delivered'),
          expiresAt: Value(message.expiresAt),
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

      case WsPresenceEvent(:final userId, :final online, :final lastSeenAt):
        await db.setUserPresence(
          userId: userId,
          isOnline: online,
          lastSeenAt: lastSeenAt,
        );

      case WsReactionEvent(
          :final messageId,
          :final userId,
          :final emoji,
          :final action,
        ):
        final msg = await db.getMessageById(messageId);
        if (msg == null) return;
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
    if (selfId == null) throw StateError('Not authenticated.');

    final conv = await db.getConversationById(conversationId);
    if (conv == null) {
      throw StateError('Conversation not found locally.');
    }

    final tempId = _uuid.v4();
    final now = DateTime.now().millisecondsSinceEpoch;

    String ciphertext = '';
    String nonce = '';
    String? ephemeralPubKey;

    if (conv.type == 'dm') {
      final peerId = conv.peerUserId;
      if (peerId == null) throw StateError('Missing DM recipient.');
      final bundle = await _fetchKeyBundle(peerId);
      final env = await e2ee.encryptForRecipient(
        plaintext: encryptedBody,
        recipientSignedPrekeyPubB64: bundle.signedPrekeyPub,
        recipientIdentityPubKeyB64: bundle.identityPubKey,
        recipientSignedPrekeySigB64: bundle.signedPrekeySig,
      );
      ciphertext = env.ciphertext;
      nonce = env.nonce;
      ephemeralPubKey = env.ephemeralPubKey;
    } else {
      final memberIds = await _getMemberIds(conversationId, selfId);
      final bundles = await Future.wait(memberIds.map(_fetchKeyBundle));
      ciphertext = await GroupE2eeEnvelope.encrypt(
        e2ee: e2ee,
        plaintext: encryptedBody,
        recipientBundles: bundles,
      );
      nonce = GroupE2eeEnvelope.markerNonce;
      ephemeralPubKey = null;
    }

    final optimistic = LocalMessagesCompanion(
      id: Value('temp:$tempId'),
      clientTempId: Value(tempId),
      conversationId: Value(conversationId),
      senderId: Value(selfId),
      kind: Value(kind),
      ciphertext: Value(ciphertext),
      nonce: Value(nonce),
      ephemeralPubKey: Value(ephemeralPubKey),
      plaintext: Value(localPlaintext),
      mediaId: Value(mediaId),
      mediaLocalPath: Value(mediaLocalPath),
      mediaKey: Value(mediaKey),
      mediaNonce: Value(mediaNonce),
      replyToId: Value(replyToId),
      status: const Value('sending'),
      createdAt: Value(now),
    );
    await db.upsertMessage(optimistic);
    await db.updateConversationPreview(
      conversationId: conversationId,
      messageId: 'temp:$tempId',
      preview: formatMessagePreview(kind: kind, plaintext: localPlaintext),
      kind: kind,
      senderId: selfId,
      createdAt: now,
    );

    final sentViaWs = ws.sendMessage(
      conversationId: conversationId,
      kind: kind,
      ciphertext: ciphertext,
      nonce: nonce,
      ephemeralPubKey: ephemeralPubKey,
      clientTempId: tempId,
      mediaId: mediaId,
      replyToId: replyToId,
    );

    if (!sentViaWs) {
      try {
        final response = await api.post<Map<String, dynamic>>(
          '/api/chat/conversations/$conversationId/messages',
          data: <String, dynamic>{
            'clientTempId': tempId,
            'kind': kind,
            'ciphertext': ciphertext,
            'nonce': nonce,
            'ephemeralPubKey': ?ephemeralPubKey,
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
              ciphertext: Value(ciphertext),
              nonce: Value(nonce),
              ephemeralPubKey: Value(ephemeralPubKey),
              plaintext: Value(localPlaintext),
              mediaId: Value(mediaId),
              mediaLocalPath: Value(mediaLocalPath),
              mediaKey: Value(mediaKey),
              mediaNonce: Value(mediaNonce),
              replyToId: Value(replyToId),
              status: const Value('sent'),
              expiresAt: Value((msg['expiresAt'] as num?)?.toInt()),
              createdAt: Value((msg['createdAt'] as num?)?.toInt() ?? now),
            ),
          );
          await db.updateConversationPreview(
            conversationId: conversationId,
            messageId: serverId,
            preview: formatMessagePreview(kind: kind, plaintext: localPlaintext),
            kind: kind,
            senderId: selfId,
            createdAt: (msg['createdAt'] as num?)?.toInt() ?? now,
          );
        }
      } catch (_) {
        await db.updateMessageStatus(messageId: 'temp:$tempId', status: 'failed');
        rethrow;
      }
    }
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
      return GroupE2eeEnvelope.decrypt(
        e2ee: e2ee,
        selfUserId: selfId,
        ciphertext: ciphertext,
      );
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
      'audio/webm' => 'webm',
      'audio/ogg' => 'ogg',
      'audio/mp4' => 'm4a',
      'video/mp4' => 'mp4',
      _ => kind == 'voice' ? 'ogg' : 'bin',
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

/// Binds the WS event stream and periodic conversation sync while authenticated.
final chatSyncControllerProvider = Provider<void>((ref) {
  final auth = ref.watch(authStateProvider);
  if (!auth.isAuthenticated) return;

  final repo = ref.read(chatRepositoryProvider);
  final ws = ref.read(wsClientProvider);

  unawaited(repo.syncConversations().catchError((_) {}));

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
      unawaited(repo.syncConversations().catchError((_) {}));
    }
  });

  ref.onDispose(() {
    unawaited(sub.cancel());
    unawaited(statusSub.cancel());
  });
});
