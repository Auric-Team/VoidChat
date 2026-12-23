import {
  index,
  integer,
  primaryKey,
  sqliteTable,
  text,
  uniqueIndex,
} from "drizzle-orm/sqlite-core";

export const users = sqliteTable(
  "users",
  {
    id: text("id").primaryKey(),
    username: text("username").notNull(),
    displayName: text("display_name").notNull(),
    bio: text("bio").notNull().default(""),
    avatarUrl: text("avatar_url"),
    passwordHash: text("password_hash").notNull(),
    email: text("email"),
    recoveryHash: text("recovery_hash").notNull(),
    identityPubKey: text("identity_pub_key").notNull(),
    encryptedKeyBackup: text("encrypted_key_backup"),
    lastSeenAt: integer("last_seen_at"),
    hideLastSeen: integer("hide_last_seen", { mode: "boolean" }).notNull().default(false),
    createdAt: integer("created_at").notNull(),
  },
  (table) => [
    uniqueIndex("users_username_idx").on(table.username),
    uniqueIndex("users_email_idx").on(table.email),
  ],
);

export const devices = sqliteTable(
  "devices",
  {
    id: text("id").primaryKey(),
    userId: text("user_id")
      .notNull()
      .references(() => users.id, { onDelete: "cascade" }),
    deviceName: text("device_name").notNull().default("default"),
    signedPrekeyPub: text("signed_prekey_pub").notNull(),
    signedPrekeySig: text("signed_prekey_sig").notNull(),
    oneTimePrekeysJson: text("one_time_prekeys_json").notNull().default("[]"),
    refreshTokenHash: text("refresh_token_hash"),
    pushToken: text("push_token"),
    lastSeenAt: integer("last_seen_at").notNull(),
    createdAt: integer("created_at").notNull(),
  },
  (table) => [
    index("devices_user_id_idx").on(table.userId),
    index("devices_refresh_hash_idx").on(table.refreshTokenHash),
    index("devices_last_seen_idx").on(table.userId, table.lastSeenAt),
  ],
);

export const relationships = sqliteTable(
  "relationships",
  {
    userId: text("user_id")
      .notNull()
      .references(() => users.id, { onDelete: "cascade" }),
    targetId: text("target_id")
      .notNull()
      .references(() => users.id, { onDelete: "cascade" }),
    type: text("type", { enum: ["follow", "close_friend", "block"] }).notNull(),
    createdAt: integer("created_at").notNull(),
  },
  (table) => [
    primaryKey({ columns: [table.userId, table.targetId, table.type] }),
    index("relationships_target_type_idx").on(table.targetId, table.type),
    index("relationships_user_type_idx").on(table.userId, table.type),
  ],
);

export const mediaObjects = sqliteTable(
  "media_objects",
  {
    id: text("id").primaryKey(),
    uploaderId: text("uploader_id")
      .notNull()
      .references(() => users.id, { onDelete: "cascade" }),
    mimeType: text("mime_type").notNull(),
    sizeBytes: integer("size_bytes").notNull(),
    width: integer("width"),
    height: integer("height"),
    durationMs: integer("duration_ms"),
    storageKey: text("storage_key").notNull(),
    isEncrypted: integer("is_encrypted", { mode: "boolean" }).notNull().default(false),
    sha256: text("sha256").notNull(),
    expiresAt: integer("expires_at"),
    createdAt: integer("created_at").notNull(),
  },
  (table) => [
    index("media_objects_uploader_idx").on(table.uploaderId),
    index("media_objects_expires_idx").on(table.expiresAt),
    uniqueIndex("media_objects_storage_key_idx").on(table.storageKey),
  ],
);

export const conversations = sqliteTable(
  "conversations",
  {
    id: text("id").primaryKey(),
    type: text("type", { enum: ["dm", "group"] }).notNull(),
    title: text("title"),
    avatarUrl: text("avatar_url"),
    dmKey: text("dm_key"),
    disappearSeconds: integer("disappear_seconds"),
    createdAt: integer("created_at").notNull(),
    lastMessageAt: integer("last_message_at").notNull(),
  },
  (table) => [
    uniqueIndex("conversations_dm_key_idx").on(table.dmKey),
    index("conversations_last_msg_idx").on(table.lastMessageAt),
  ],
);

export const conversationMembers = sqliteTable(
  "conversation_members",
  {
    conversationId: text("conversation_id")
      .notNull()
      .references(() => conversations.id, { onDelete: "cascade" }),
    userId: text("user_id")
      .notNull()
      .references(() => users.id, { onDelete: "cascade" }),
    role: text("role", { enum: ["owner", "admin", "member"] }).notNull().default("member"),
    mutedUntil: integer("muted_until"),
    lastReadMsgId: text("last_read_msg_id"),
    joinedAt: integer("joined_at").notNull(),
  },
  (table) => [
    primaryKey({ columns: [table.conversationId, table.userId] }),
    index("conv_members_user_idx").on(table.userId),
  ],
);

export const messages = sqliteTable(
  "messages",
  {
    id: text("id").primaryKey(),
    conversationId: text("conversation_id")
      .notNull()
      .references(() => conversations.id, { onDelete: "cascade" }),
    senderId: text("sender_id")
      .notNull()
      .references(() => users.id, { onDelete: "cascade" }),
    clientTempId: text("client_temp_id"),
    kind: text("kind", {
      enum: ["text", "media", "voice", "snap", "system", "file", "video", "location", "gif", "call"],
    }).notNull(),
    ciphertext: text("ciphertext").notNull(),
    nonce: text("nonce").notNull(),
    ephemeralPubKey: text("ephemeral_pub_key"),
    mediaId: text("media_id").references(() => mediaObjects.id, { onDelete: "set null" }),
    replyToId: text("reply_to_id"),
    editedAt: integer("edited_at"),
    deletedAt: integer("deleted_at"),
    expiresAt: integer("expires_at"),
    createdAt: integer("created_at").notNull(),
  },
  (table) => [
    index("messages_conv_id_idx").on(table.conversationId, table.id),
    index("messages_conv_created_idx").on(table.conversationId, table.createdAt),
    index("messages_expires_idx").on(table.expiresAt),
    index("messages_sender_idx").on(table.senderId),
    uniqueIndex("messages_client_temp_idx").on(table.conversationId, table.senderId, table.clientTempId),
  ],
);

export const messageReceipts = sqliteTable(
  "message_receipts",
  {
    messageId: text("message_id")
      .notNull()
      .references(() => messages.id, { onDelete: "cascade" }),
    userId: text("user_id")
      .notNull()
      .references(() => users.id, { onDelete: "cascade" }),
    status: text("status", { enum: ["delivered", "read", "opened", "screenshotted"] }).notNull(),
    updatedAt: integer("updated_at").notNull(),
  },
  (table) => [
    primaryKey({ columns: [table.messageId, table.userId] }),
    index("msg_receipts_user_idx").on(table.userId, table.status),
  ],
);

export const messageReactions = sqliteTable(
  "message_reactions",
  {
    messageId: text("message_id")
      .notNull()
      .references(() => messages.id, { onDelete: "cascade" }),
    userId: text("user_id")
      .notNull()
      .references(() => users.id, { onDelete: "cascade" }),
    emoji: text("emoji").notNull(),
    createdAt: integer("created_at").notNull(),
  },
  (table) => [
    primaryKey({ columns: [table.messageId, table.userId, table.emoji] }),
    index("msg_reactions_msg_idx").on(table.messageId),
  ],
);

export const snapsMeta = sqliteTable("snaps_meta", {
  messageId: text("message_id")
    .primaryKey()
    .references(() => messages.id, { onDelete: "cascade" }),
  viewOnce: integer("view_once", { mode: "boolean" }).notNull().default(true),
  maxViews: integer("max_views").notNull().default(1),
  viewCount: integer("view_count").notNull().default(0),
  burnedAt: integer("burned_at"),
});

export const streaks = sqliteTable(
  "streaks",
  {
    userA: text("user_a")
      .notNull()
      .references(() => users.id, { onDelete: "cascade" }),
    userB: text("user_b")
      .notNull()
      .references(() => users.id, { onDelete: "cascade" }),
    count: integer("count").notNull().default(0),
    lastSnapAt: integer("last_snap_at"),
    expiresAt: integer("expires_at"),
  },
  (table) => [
    primaryKey({ columns: [table.userA, table.userB] }),
    index("streaks_expires_idx").on(table.expiresAt),
  ],
);

export const stories = sqliteTable(
  "stories",
  {
    id: text("id").primaryKey(),
    userId: text("user_id")
      .notNull()
      .references(() => users.id, { onDelete: "cascade" }),
    mediaId: text("media_id")
      .notNull()
      .references(() => mediaObjects.id, { onDelete: "cascade" }),
    caption: text("caption"),
    audience: text("audience", { enum: ["followers", "close_friends"] }).notNull().default("followers"),
    expiresAt: integer("expires_at").notNull(),
    createdAt: integer("created_at").notNull(),
  },
  (table) => [
    index("stories_user_created_idx").on(table.userId, table.createdAt),
    index("stories_expires_idx").on(table.expiresAt),
  ],
);

export const storyViews = sqliteTable(
  "story_views",
  {
    storyId: text("story_id")
      .notNull()
      .references(() => stories.id, { onDelete: "cascade" }),
    viewerId: text("viewer_id")
      .notNull()
      .references(() => users.id, { onDelete: "cascade" }),
    viewedAt: integer("viewed_at").notNull(),
  },
  (table) => [
    primaryKey({ columns: [table.storyId, table.viewerId] }),
    index("story_views_viewer_idx").on(table.viewerId),
  ],
);

export const posts = sqliteTable(
  "posts",
  {
    id: text("id").primaryKey(),
    userId: text("user_id")
      .notNull()
      .references(() => users.id, { onDelete: "cascade" }),
    mediaIdsJson: text("media_ids_json").notNull().default("[]"),
    caption: text("caption").notNull().default(""),
    kind: text("kind", { enum: ["photo", "video"] }).notNull().default("photo"),
    createdAt: integer("created_at").notNull(),
  },
  (table) => [
    index("posts_user_created_idx").on(table.userId, table.createdAt),
    index("posts_created_idx").on(table.createdAt),
  ],
);

export const postLikes = sqliteTable(
  "post_likes",
  {
    postId: text("post_id")
      .notNull()
      .references(() => posts.id, { onDelete: "cascade" }),
    userId: text("user_id")
      .notNull()
      .references(() => users.id, { onDelete: "cascade" }),
    createdAt: integer("created_at").notNull(),
  },
  (table) => [
    primaryKey({ columns: [table.postId, table.userId] }),
    index("post_likes_user_idx").on(table.userId),
  ],
);

export const postComments = sqliteTable(
  "post_comments",
  {
    id: text("id").primaryKey(),
    postId: text("post_id")
      .notNull()
      .references(() => posts.id, { onDelete: "cascade" }),
    userId: text("user_id")
      .notNull()
      .references(() => users.id, { onDelete: "cascade" }),
    body: text("body").notNull(),
    replyToId: text("reply_to_id"),
    createdAt: integer("created_at").notNull(),
  },
  (table) => [
    index("post_comments_post_created_idx").on(table.postId, table.createdAt),
    index("post_comments_user_idx").on(table.userId),
  ],
);

export const postSaves = sqliteTable(
  "post_saves",
  {
    postId: text("post_id")
      .notNull()
      .references(() => posts.id, { onDelete: "cascade" }),
    userId: text("user_id")
      .notNull()
      .references(() => users.id, { onDelete: "cascade" }),
    createdAt: integer("created_at").notNull(),
  },
  (table) => [
    primaryKey({ columns: [table.postId, table.userId] }),
    index("post_saves_user_idx").on(table.userId),
  ],
);

export const userFilters = sqliteTable(
  "user_filters",
  {
    userId: text("user_id")
      .notNull()
      .references(() => users.id, { onDelete: "cascade" }),
    filterId: text("filter_id").notNull(),
    installedAt: integer("installed_at").notNull(),
  },
  (table) => [
    primaryKey({ columns: [table.userId, table.filterId] }),
    index("user_filters_user_idx").on(table.userId),
  ],
);

export const callLogs = sqliteTable(
  "call_logs",
  {
    id: text("id").primaryKey(),
    callId: text("call_id").notNull(),
    conversationId: text("conversation_id"),
    callerId: text("caller_id")
      .notNull()
      .references(() => users.id, { onDelete: "cascade" }),
    calleeId: text("callee_id")
      .notNull()
      .references(() => users.id, { onDelete: "cascade" }),
    mediaType: text("media_type", { enum: ["audio", "video"] }).notNull(),
    outcome: text("outcome", {
      enum: ["completed", "missed", "declined", "cancelled", "busy"],
    }).notNull(),
    durationSeconds: integer("duration_seconds").notNull().default(0),
    startedAt: integer("started_at").notNull(),
    answeredAt: integer("answered_at"),
    endedAt: integer("ended_at").notNull(),
  },
  (table) => [
    uniqueIndex("call_logs_call_id_idx").on(table.callId),
    index("call_logs_caller_started_idx").on(table.callerId, table.startedAt),
    index("call_logs_callee_started_idx").on(table.calleeId, table.startedAt),
  ],
);
