import 'dart:io';

import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

part 'app_database.g.dart';

class LocalUsers extends Table {
  TextColumn get id => text()();
  TextColumn get username => text()();
  TextColumn get displayName => text()();
  TextColumn get bio => text().withDefault(const Constant(''))();
  TextColumn get avatarUrl => text().nullable()();
  TextColumn get identityPubKey => text()();
  BoolColumn get isOnline => boolean().withDefault(const Constant(false))();
  IntColumn get lastSeenAt => integer().nullable()();
  IntColumn get updatedAt => integer()();

  @override
  Set<Column<Object>> get primaryKey => {id};
}

class LocalConversations extends Table {
  TextColumn get id => text()();
  TextColumn get type => text()(); // 'dm' | 'group'
  TextColumn get title => text().nullable()();
  TextColumn get avatarUrl => text().nullable()();
  TextColumn get peerUserId => text().nullable()();
  TextColumn get peerUsername => text().nullable()();
  TextColumn get peerDisplayName => text().nullable()();
  TextColumn get peerAvatarUrl => text().nullable()();
  TextColumn get peerIdentityPubKey => text().nullable()();
  IntColumn get disappearSeconds => integer().nullable()();
  TextColumn get lastMessageId => text().nullable()();
  TextColumn get lastMessagePreview => text().nullable()();
  TextColumn get lastMessageKind => text().nullable()();
  TextColumn get lastMessageSenderId => text().nullable()();
  IntColumn get lastMessageAt => integer()();
  IntColumn get unreadCount => integer().withDefault(const Constant(0))();
  BoolColumn get isOnline => boolean().withDefault(const Constant(false))();
  IntColumn get lastSeenAt => integer().nullable()();
  IntColumn get updatedAt => integer()();

  @override
  Set<Column<Object>> get primaryKey => {id};
}

class LocalMessages extends Table {
  TextColumn get id => text()();
  TextColumn get clientTempId => text().nullable()();
  TextColumn get conversationId => text()();
  TextColumn get senderId => text()();
  TextColumn get kind => text()(); // 'text' | 'media' | 'voice' | 'snap' | 'system'
  TextColumn get ciphertext => text()();
  TextColumn get nonce => text()();
  TextColumn get ephemeralPubKey => text().nullable()();
  TextColumn get plaintext => text().nullable()();
  TextColumn get mediaId => text().nullable()();
  TextColumn get mediaLocalPath => text().nullable()();
  TextColumn get mediaKey => text().nullable()();
  TextColumn get mediaNonce => text().nullable()();
  TextColumn get replyToId => text().nullable()();
  TextColumn get reactionsJson => text().withDefault(const Constant('{}'))();
  TextColumn get status => text().withDefault(const Constant('sending'))();
  IntColumn get expiresAt => integer().nullable()();
  IntColumn get editedAt => integer().nullable()();
  IntColumn get deletedAt => integer().nullable()();
  IntColumn get createdAt => integer()();

  @override
  Set<Column<Object>> get primaryKey => {id};
}

/// Stores non-secret session metadata only. JWT tokens and private keys live
/// exclusively in [KeyVault] (Android Keystore / iOS Keychain).
class LocalSession extends Table {
  IntColumn get id => integer().withDefault(const Constant(1))();
  TextColumn get userId => text()();
  TextColumn get deviceId => text()();
  TextColumn get username => text()();
  TextColumn get displayName => text()();
  TextColumn get bio => text().withDefault(const Constant(''))();
  TextColumn get avatarUrl => text().nullable()();
  TextColumn get email => text().nullable()();
  TextColumn get identityPubKey => text()();
  IntColumn get updatedAt => integer()();

  @override
  Set<Column<Object>> get primaryKey => {id};
}

@DriftDatabase(
  tables: [
    LocalUsers,
    LocalConversations,
    LocalMessages,
    LocalSession,
  ],
)
class AppDatabase extends _$AppDatabase {
  AppDatabase([QueryExecutor? executor]) : super(executor ?? _openConnection());

  AppDatabase.forTesting(super.executor);

  @override
  int get schemaVersion => 3;

  @override
  MigrationStrategy get migration => MigrationStrategy(
        onCreate: (m) async {
          await m.createAll();
          await customStatement(
            'CREATE INDEX IF NOT EXISTS idx_local_messages_conv_created '
            'ON local_messages (conversation_id, created_at DESC)',
          );
          await customStatement(
            'CREATE INDEX IF NOT EXISTS idx_local_messages_temp_id '
            'ON local_messages (client_temp_id)',
          );
          await customStatement(
            'CREATE INDEX IF NOT EXISTS idx_local_conv_last_msg '
            'ON local_conversations (last_message_at DESC)',
          );
        },
        onUpgrade: (m, from, to) async {
          if (from < 2) {
            await m.addColumn(localMessages, localMessages.editedAt);
            await m.addColumn(localMessages, localMessages.deletedAt);
          }
          if (from < 3) {
            await m.addColumn(localConversations, localConversations.lastSeenAt);
          }
        },
        beforeOpen: (details) async {
          await customStatement('PRAGMA foreign_keys = ON');
          await customStatement('PRAGMA journal_mode = WAL');
          await customStatement('PRAGMA synchronous = NORMAL');
        },
      );

  // --- Session ---

  Future<LocalSessionData?> getSession() {
    return (select(localSession)..where((t) => t.id.equals(1))).getSingleOrNull();
  }

  Stream<LocalSessionData?> watchSession() {
    return (select(localSession)..where((t) => t.id.equals(1))).watchSingleOrNull();
  }

  Future<void> saveSession(LocalSessionCompanion entry) {
    return into(localSession).insertOnConflictUpdate(
      entry.copyWith(id: const Value(1)),
    );
  }

  Future<void> clearSession() => delete(localSession).go();

  // --- Users ---

  Future<void> upsertUser(LocalUsersCompanion user) {
    return into(localUsers).insertOnConflictUpdate(user);
  }

  Future<LocalUser?> getUserById(String userId) {
    return (select(localUsers)..where((t) => t.id.equals(userId))).getSingleOrNull();
  }

  Future<void> setUserPresence({
    required String userId,
    required bool isOnline,
    int? lastSeenAt,
    bool clearLastSeen = false,
  }) async {
    final shouldClear = clearLastSeen || (!isOnline && lastSeenAt == null);
    await (update(localUsers)..where((t) => t.id.equals(userId))).write(
      LocalUsersCompanion(
        isOnline: Value(isOnline),
        lastSeenAt: shouldClear
            ? const Value(null)
            : (lastSeenAt != null ? Value(lastSeenAt) : const Value.absent()),
        updatedAt: Value(DateTime.now().millisecondsSinceEpoch),
      ),
    );
    await updateConversationPresence(
      userId,
      online: isOnline,
      lastSeenAt: lastSeenAt,
      clearLastSeen: shouldClear,
    );
  }

  /// Updates online state and optional [lastSeenAt] on all DM conversations
  /// referencing [userId]. Passing `clearLastSeen: true` clears a hidden value.
  Future<void> updateConversationPresence(
    String userId, {
    required bool online,
    int? lastSeenAt,
    bool clearLastSeen = false,
  }) {
    return (update(localConversations)..where((t) => t.peerUserId.equals(userId)))
        .write(
      LocalConversationsCompanion(
        isOnline: Value(online),
        lastSeenAt: clearLastSeen
            ? const Value(null)
            : (lastSeenAt != null ? Value(lastSeenAt) : const Value.absent()),
        updatedAt: Value(DateTime.now().millisecondsSinceEpoch),
      ),
    );
  }

  // --- Conversations ---

  Stream<List<LocalConversation>> watchConversations() {
    return (select(localConversations)
          ..orderBy([(t) => OrderingTerm.desc(t.lastMessageAt)]))
        .watch();
  }

  Future<LocalConversation?> getConversationById(String conversationId) {
    return (select(localConversations)..where((t) => t.id.equals(conversationId)))
        .getSingleOrNull();
  }

  Future<void> upsertConversation(LocalConversationsCompanion conversation) {
    return into(localConversations).insertOnConflictUpdate(conversation);
  }

  Future<void> upsertConversations(List<LocalConversationsCompanion> rows) async {
    await batch((b) {
      b.insertAllOnConflictUpdate(localConversations, rows);
    });
  }

  /// Removes stale local conversation cache entries not present in [validIds].
  Future<int> pruneConversationsNotIn(Set<String> validIds) {
    if (validIds.isEmpty) {
      return delete(localConversations).go();
    }
    return (delete(localConversations)..where((t) => t.id.isNotIn(validIds)))
        .go();
  }

  Future<void> updateConversationPreview({
    required String conversationId,
    required String messageId,
    required String preview,
    required String kind,
    required String senderId,
    required int createdAt,
    bool incrementUnread = false,
  }) async {
    final existing = await getConversationById(conversationId);
    if (existing == null) return;
    final nextUnread = incrementUnread ? existing.unreadCount + 1 : existing.unreadCount;
    await (update(localConversations)..where((t) => t.id.equals(conversationId)))
        .write(
      LocalConversationsCompanion(
        lastMessageId: Value(messageId),
        lastMessagePreview: Value(preview),
        lastMessageKind: Value(kind),
        lastMessageSenderId: Value(senderId),
        lastMessageAt: Value(createdAt),
        unreadCount: Value(nextUnread),
        updatedAt: Value(DateTime.now().millisecondsSinceEpoch),
      ),
    );
  }

  Future<void> clearUnreadCount(String conversationId) {
    return (update(localConversations)..where((t) => t.id.equals(conversationId)))
        .write(
      LocalConversationsCompanion(
        unreadCount: const Value(0),
        updatedAt: Value(DateTime.now().millisecondsSinceEpoch),
      ),
    );
  }

  // --- Messages ---

  Stream<List<LocalMessage>> watchMessages(String conversationId) {
    return (select(localMessages)
          ..where((t) => t.conversationId.equals(conversationId))
          ..orderBy([(t) => OrderingTerm.desc(t.createdAt)]))
        .watch();
  }

  Future<LocalMessage?> getMessageById(String messageId) {
    return (select(localMessages)..where((t) => t.id.equals(messageId)))
        .getSingleOrNull();
  }

  Future<LocalMessage?> getMessageByTempId(String clientTempId) {
    return (select(localMessages)
          ..where((t) => t.clientTempId.equals(clientTempId)))
        .getSingleOrNull();
  }

  Future<void> upsertMessage(LocalMessagesCompanion message) {
    return into(localMessages).insertOnConflictUpdate(message);
  }

  Future<void> upsertMessages(List<LocalMessagesCompanion> rows) async {
    await batch((b) {
      b.insertAllOnConflictUpdate(localMessages, rows);
    });
  }

  /// Replaces an optimistic temp row with the server-assigned message row.
  Future<void> reconcileOptimisticMessage({
    required String clientTempId,
    required LocalMessagesCompanion serverMessage,
  }) async {
    await transaction(() async {
      final temp = await getMessageByTempId(clientTempId);
      final merged = temp != null
          ? serverMessage.copyWith(
              plaintext: serverMessage.plaintext.present
                  ? serverMessage.plaintext
                  : Value(temp.plaintext),
              mediaLocalPath: serverMessage.mediaLocalPath.present
                  ? serverMessage.mediaLocalPath
                  : Value(temp.mediaLocalPath),
              mediaKey: serverMessage.mediaKey.present
                  ? serverMessage.mediaKey
                  : Value(temp.mediaKey),
              mediaNonce: serverMessage.mediaNonce.present
                  ? serverMessage.mediaNonce
                  : Value(temp.mediaNonce),
            )
          : serverMessage;

      if (temp != null && temp.id != serverMessage.id.value) {
        await (delete(localMessages)..where((t) => t.id.equals(temp.id))).go();
      }
      await into(localMessages).insertOnConflictUpdate(merged);
    });
  }

  Future<void> updateMessageStatus({
    required String messageId,
    required String status,
  }) {
    return (update(localMessages)..where((t) => t.id.equals(messageId))).write(
      LocalMessagesCompanion(status: Value(status)),
    );
  }

  Future<void> updateMessagePlaintext({
    required String messageId,
    required String plaintext,
  }) {
    return (update(localMessages)..where((t) => t.id.equals(messageId))).write(
      LocalMessagesCompanion(plaintext: Value(plaintext)),
    );
  }

  Future<void> updateMessageReactions({
    required String messageId,
    required String reactionsJson,
  }) {
    return (update(localMessages)..where((t) => t.id.equals(messageId))).write(
      LocalMessagesCompanion(reactionsJson: Value(reactionsJson)),
    );
  }

  Future<void> updateMessageMediaLocalPath({
    required String messageId,
    required String localPath,
  }) {
    return (update(localMessages)..where((t) => t.id.equals(messageId))).write(
      LocalMessagesCompanion(mediaLocalPath: Value(localPath)),
    );
  }

  /// Returns all queued outbound messages waiting for reconnect, oldest first.
  Future<List<LocalMessage>> getPendingMessages() {
    return (select(localMessages)
          ..where((t) => t.status.equals('sending') & t.deletedAt.isNull())
          ..orderBy([(t) => OrderingTerm.asc(t.createdAt)]))
        .get();
  }

  Future<void> markMessageEdited({
    required String id,
    required String plaintext,
    required int editedAt,
    String? ciphertext,
    String? nonce,
    String? ephemeralPubKey,
  }) {
    return (update(localMessages)..where((t) => t.id.equals(id))).write(
      LocalMessagesCompanion(
        plaintext: Value(plaintext),
        editedAt: Value(editedAt),
        ciphertext: ciphertext != null ? Value(ciphertext) : const Value.absent(),
        nonce: nonce != null ? Value(nonce) : const Value.absent(),
        ephemeralPubKey: ephemeralPubKey != null
            ? Value(ephemeralPubKey)
            : const Value.absent(),
      ),
    );
  }

  Future<void> markMessageDeleted({
    required String id,
    required int deletedAt,
  }) {
    return (update(localMessages)..where((t) => t.id.equals(id))).write(
      LocalMessagesCompanion(
        ciphertext: const Value(''),
        nonce: const Value(''),
        ephemeralPubKey: const Value(null),
        plaintext: const Value(null),
        mediaId: const Value(null),
        mediaLocalPath: const Value(null),
        mediaKey: const Value(null),
        mediaNonce: const Value(null),
        deletedAt: Value(deletedAt),
      ),
    );
  }

  Future<int> deleteMessageLocally(String id) {
    return (delete(localMessages)..where((t) => t.id.equals(id))).go();
  }

  Future<int> purgeExpiredMessages(int nowEpochMs) {
    return (delete(localMessages)
          ..where((t) => t.expiresAt.isNotNull() & t.expiresAt.isSmallerOrEqualValue(nowEpochMs)))
        .go();
  }

  /// Wipes all cached local data on sign-out.
  Future<void> wipeAll() async {
    await transaction(() async {
      await delete(localMessages).go();
      await delete(localConversations).go();
      await delete(localUsers).go();
      await delete(localSession).go();
    });
  }
}

LazyDatabase _openConnection() {
  return LazyDatabase(() async {
    final dir = await getApplicationDocumentsDirectory();
    final dbFile = File(p.join(dir.path, 'voidchat_cache.sqlite'));
    return NativeDatabase.createInBackground(dbFile);
  });
}
