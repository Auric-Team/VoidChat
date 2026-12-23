import { Database } from "bun:sqlite";
import { mkdirSync } from "node:fs";
import { dirname } from "node:path";
import { drizzle } from "drizzle-orm/bun-sqlite";
import { env } from "../config/env";
import * as schema from "./schema/index";

function ensureParentDir(filePath: string): void {
  if (filePath === ":memory:") return;
  mkdirSync(dirname(filePath), { recursive: true });
}

export function applyPragmas(conn: Database): void {
  conn.exec("PRAGMA journal_mode = WAL;");
  conn.exec("PRAGMA synchronous = NORMAL;");
  conn.exec("PRAGMA foreign_keys = ON;");
  conn.exec("PRAGMA busy_timeout = 5000;");
  conn.exec("PRAGMA cache_size = -64000;");
}

const INIT_SCHEMA_SQL = `
CREATE TABLE IF NOT EXISTS users (
  id TEXT PRIMARY KEY NOT NULL,
  username TEXT NOT NULL,
  display_name TEXT NOT NULL,
  bio TEXT NOT NULL DEFAULT '',
  avatar_url TEXT,
  password_hash TEXT NOT NULL,
  email TEXT,
  recovery_hash TEXT NOT NULL,
  identity_pub_key TEXT NOT NULL,
  encrypted_key_backup TEXT,
  last_seen_at INTEGER,
  hide_last_seen INTEGER NOT NULL DEFAULT 0,
  created_at INTEGER NOT NULL
);
CREATE UNIQUE INDEX IF NOT EXISTS users_username_idx ON users (username);
CREATE UNIQUE INDEX IF NOT EXISTS users_email_idx ON users (email);

CREATE TABLE IF NOT EXISTS devices (
  id TEXT PRIMARY KEY NOT NULL,
  user_id TEXT NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  device_name TEXT NOT NULL DEFAULT 'default',
  signed_prekey_pub TEXT NOT NULL,
  signed_prekey_sig TEXT NOT NULL,
  one_time_prekeys_json TEXT NOT NULL DEFAULT '[]',
  refresh_token_hash TEXT,
  push_token TEXT,
  last_seen_at INTEGER NOT NULL,
  created_at INTEGER NOT NULL
);
CREATE INDEX IF NOT EXISTS devices_user_id_idx ON devices (user_id);
CREATE INDEX IF NOT EXISTS devices_refresh_hash_idx ON devices (refresh_token_hash);
CREATE INDEX IF NOT EXISTS devices_last_seen_idx ON devices (user_id, last_seen_at);

CREATE TABLE IF NOT EXISTS relationships (
  user_id TEXT NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  target_id TEXT NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  type TEXT NOT NULL CHECK (type IN ('follow', 'close_friend', 'block')),
  created_at INTEGER NOT NULL,
  PRIMARY KEY (user_id, target_id, type)
);
CREATE INDEX IF NOT EXISTS relationships_target_type_idx ON relationships (target_id, type);
CREATE INDEX IF NOT EXISTS relationships_user_type_idx ON relationships (user_id, type);

CREATE TABLE IF NOT EXISTS media_objects (
  id TEXT PRIMARY KEY NOT NULL,
  uploader_id TEXT NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  mime_type TEXT NOT NULL,
  size_bytes INTEGER NOT NULL,
  width INTEGER,
  height INTEGER,
  duration_ms INTEGER,
  storage_key TEXT NOT NULL,
  is_encrypted INTEGER NOT NULL DEFAULT 0,
  sha256 TEXT NOT NULL,
  expires_at INTEGER,
  created_at INTEGER NOT NULL
);
CREATE INDEX IF NOT EXISTS media_objects_uploader_idx ON media_objects (uploader_id);
CREATE INDEX IF NOT EXISTS media_objects_expires_idx ON media_objects (expires_at);
CREATE UNIQUE INDEX IF NOT EXISTS media_objects_storage_key_idx ON media_objects (storage_key);

CREATE TABLE IF NOT EXISTS conversations (
  id TEXT PRIMARY KEY NOT NULL,
  type TEXT NOT NULL CHECK (type IN ('dm', 'group')),
  title TEXT,
  avatar_url TEXT,
  dm_key TEXT,
  disappear_seconds INTEGER,
  created_at INTEGER NOT NULL,
  last_message_at INTEGER NOT NULL
);
CREATE UNIQUE INDEX IF NOT EXISTS conversations_dm_key_idx ON conversations (dm_key);
CREATE INDEX IF NOT EXISTS conversations_last_msg_idx ON conversations (last_message_at);

CREATE TABLE IF NOT EXISTS conversation_members (
  conversation_id TEXT NOT NULL REFERENCES conversations(id) ON DELETE CASCADE,
  user_id TEXT NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  role TEXT NOT NULL DEFAULT 'member' CHECK (role IN ('owner', 'admin', 'member')),
  muted_until INTEGER,
  last_read_msg_id TEXT,
  joined_at INTEGER NOT NULL,
  PRIMARY KEY (conversation_id, user_id)
);
CREATE INDEX IF NOT EXISTS conv_members_user_idx ON conversation_members (user_id);

CREATE TABLE IF NOT EXISTS messages (
  id TEXT PRIMARY KEY NOT NULL,
  conversation_id TEXT NOT NULL REFERENCES conversations(id) ON DELETE CASCADE,
  sender_id TEXT NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  client_temp_id TEXT,
  kind TEXT NOT NULL CHECK (kind IN ('text', 'media', 'voice', 'snap', 'system', 'file', 'video', 'location', 'gif', 'call')),
  ciphertext TEXT NOT NULL,
  nonce TEXT NOT NULL,
  ephemeral_pub_key TEXT,
  media_id TEXT REFERENCES media_objects(id) ON DELETE SET NULL,
  reply_to_id TEXT,
  edited_at INTEGER,
  deleted_at INTEGER,
  expires_at INTEGER,
  created_at INTEGER NOT NULL
);
CREATE INDEX IF NOT EXISTS messages_conv_id_idx ON messages (conversation_id, id);
CREATE INDEX IF NOT EXISTS messages_conv_created_idx ON messages (conversation_id, created_at);
CREATE INDEX IF NOT EXISTS messages_expires_idx ON messages (expires_at);
CREATE INDEX IF NOT EXISTS messages_sender_idx ON messages (sender_id);
CREATE UNIQUE INDEX IF NOT EXISTS messages_client_temp_idx ON messages (conversation_id, sender_id, client_temp_id);

CREATE TABLE IF NOT EXISTS message_receipts (
  message_id TEXT NOT NULL REFERENCES messages(id) ON DELETE CASCADE,
  user_id TEXT NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  status TEXT NOT NULL CHECK (status IN ('delivered', 'read', 'opened', 'screenshotted')),
  updated_at INTEGER NOT NULL,
  PRIMARY KEY (message_id, user_id)
);
CREATE INDEX IF NOT EXISTS msg_receipts_user_idx ON message_receipts (user_id, status);

CREATE TABLE IF NOT EXISTS message_reactions (
  message_id TEXT NOT NULL REFERENCES messages(id) ON DELETE CASCADE,
  user_id TEXT NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  emoji TEXT NOT NULL,
  created_at INTEGER NOT NULL,
  PRIMARY KEY (message_id, user_id, emoji)
);
CREATE INDEX IF NOT EXISTS msg_reactions_msg_idx ON message_reactions (message_id);

CREATE TABLE IF NOT EXISTS snaps_meta (
  message_id TEXT PRIMARY KEY NOT NULL REFERENCES messages(id) ON DELETE CASCADE,
  view_once INTEGER NOT NULL DEFAULT 1,
  max_views INTEGER NOT NULL DEFAULT 1,
  view_count INTEGER NOT NULL DEFAULT 0,
  burned_at INTEGER
);

CREATE TABLE IF NOT EXISTS streaks (
  user_a TEXT NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  user_b TEXT NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  count INTEGER NOT NULL DEFAULT 0,
  last_snap_at INTEGER,
  expires_at INTEGER,
  PRIMARY KEY (user_a, user_b)
);
CREATE INDEX IF NOT EXISTS streaks_expires_idx ON streaks (expires_at);

CREATE TABLE IF NOT EXISTS stories (
  id TEXT PRIMARY KEY NOT NULL,
  user_id TEXT NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  media_id TEXT NOT NULL REFERENCES media_objects(id) ON DELETE CASCADE,
  caption TEXT,
  audience TEXT NOT NULL DEFAULT 'followers' CHECK (audience IN ('followers', 'close_friends')),
  expires_at INTEGER NOT NULL,
  created_at INTEGER NOT NULL
);
CREATE INDEX IF NOT EXISTS stories_user_created_idx ON stories (user_id, created_at);
CREATE INDEX IF NOT EXISTS stories_expires_idx ON stories (expires_at);

CREATE TABLE IF NOT EXISTS story_views (
  story_id TEXT NOT NULL REFERENCES stories(id) ON DELETE CASCADE,
  viewer_id TEXT NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  viewed_at INTEGER NOT NULL,
  PRIMARY KEY (story_id, viewer_id)
);
CREATE INDEX IF NOT EXISTS story_views_viewer_idx ON story_views (viewer_id);

CREATE TABLE IF NOT EXISTS posts (
  id TEXT PRIMARY KEY NOT NULL,
  user_id TEXT NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  media_ids_json TEXT NOT NULL DEFAULT '[]',
  caption TEXT NOT NULL DEFAULT '',
  kind TEXT NOT NULL DEFAULT 'photo' CHECK (kind IN ('photo', 'video')),
  created_at INTEGER NOT NULL
);
CREATE INDEX IF NOT EXISTS posts_user_created_idx ON posts (user_id, created_at);
CREATE INDEX IF NOT EXISTS posts_created_idx ON posts (created_at);

CREATE TABLE IF NOT EXISTS post_likes (
  post_id TEXT NOT NULL REFERENCES posts(id) ON DELETE CASCADE,
  user_id TEXT NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  created_at INTEGER NOT NULL,
  PRIMARY KEY (post_id, user_id)
);
CREATE INDEX IF NOT EXISTS post_likes_user_idx ON post_likes (user_id);

CREATE TABLE IF NOT EXISTS post_comments (
  id TEXT PRIMARY KEY NOT NULL,
  post_id TEXT NOT NULL REFERENCES posts(id) ON DELETE CASCADE,
  user_id TEXT NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  body TEXT NOT NULL,
  reply_to_id TEXT,
  created_at INTEGER NOT NULL
);
CREATE INDEX IF NOT EXISTS post_comments_post_created_idx ON post_comments (post_id, created_at);
CREATE INDEX IF NOT EXISTS post_comments_user_idx ON post_comments (user_id);

CREATE TABLE IF NOT EXISTS post_saves (
  post_id TEXT NOT NULL REFERENCES posts(id) ON DELETE CASCADE,
  user_id TEXT NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  created_at INTEGER NOT NULL,
  PRIMARY KEY (post_id, user_id)
);
CREATE INDEX IF NOT EXISTS post_saves_user_idx ON post_saves (user_id);

CREATE TABLE IF NOT EXISTS user_filters (
  user_id TEXT NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  filter_id TEXT NOT NULL,
  installed_at INTEGER NOT NULL,
  PRIMARY KEY (user_id, filter_id)
);
CREATE INDEX IF NOT EXISTS user_filters_user_idx ON user_filters (user_id);

CREATE TABLE IF NOT EXISTS call_logs (
  id TEXT PRIMARY KEY NOT NULL,
  call_id TEXT NOT NULL,
  conversation_id TEXT,
  caller_id TEXT NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  callee_id TEXT NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  media_type TEXT NOT NULL CHECK (media_type IN ('audio', 'video')),
  outcome TEXT NOT NULL CHECK (outcome IN ('completed', 'missed', 'declined', 'cancelled', 'busy')),
  duration_seconds INTEGER NOT NULL DEFAULT 0,
  started_at INTEGER NOT NULL,
  answered_at INTEGER,
  ended_at INTEGER NOT NULL
);
CREATE UNIQUE INDEX IF NOT EXISTS call_logs_call_id_idx ON call_logs (call_id);
CREATE INDEX IF NOT EXISTS call_logs_caller_started_idx ON call_logs (caller_id, started_at);
CREATE INDEX IF NOT EXISTS call_logs_callee_started_idx ON call_logs (callee_id, started_at);
`;

ensureParentDir(env.DB_PATH);

export const sqlite = new Database(env.DB_PATH, { create: true });
applyPragmas(sqlite);

export const db = drizzle(sqlite, { schema });

function ensureMessagesPhase2Columns(targetSqlite: Database): void {
  const columns = targetSqlite.query("PRAGMA table_info(messages)").all() as Array<{
    name?: string;
  }>;
  const existing = new Set(columns.map((c) => c.name));
  if (!existing.has("edited_at")) {
    targetSqlite.exec("ALTER TABLE messages ADD COLUMN edited_at INTEGER;");
  }
  if (!existing.has("deleted_at")) {
    targetSqlite.exec("ALTER TABLE messages ADD COLUMN deleted_at INTEGER;");
  }
}

function ensureUsersPhase3Columns(targetSqlite: Database): void {
  const columns = targetSqlite.query("PRAGMA table_info(users)").all() as Array<{
    name?: string;
  }>;
  const existing = new Set(columns.map((c) => c.name));
  if (!existing.has("encrypted_key_backup")) {
    targetSqlite.exec("ALTER TABLE users ADD COLUMN encrypted_key_backup TEXT;");
  }
}

function ensureMessagesKindConstraint(targetSqlite: Database): void {
  const row = targetSqlite
    .query("SELECT sql FROM sqlite_master WHERE type = 'table' AND name = 'messages'")
    .get() as { sql?: string } | null;
  if (!row?.sql || (row.sql.includes("'location'") && row.sql.includes("'call'"))) return;

  targetSqlite.exec("PRAGMA foreign_keys = OFF;");
  try {
    targetSqlite.transaction(() => {
      targetSqlite.exec(`
        CREATE TABLE messages_phase8_new (
          id TEXT PRIMARY KEY NOT NULL,
          conversation_id TEXT NOT NULL REFERENCES conversations(id) ON DELETE CASCADE,
          sender_id TEXT NOT NULL REFERENCES users(id) ON DELETE CASCADE,
          client_temp_id TEXT,
          kind TEXT NOT NULL CHECK (kind IN ('text', 'media', 'voice', 'snap', 'system', 'file', 'video', 'location', 'gif', 'call')),
          ciphertext TEXT NOT NULL,
          nonce TEXT NOT NULL,
          ephemeral_pub_key TEXT,
          media_id TEXT REFERENCES media_objects(id) ON DELETE SET NULL,
          reply_to_id TEXT,
          edited_at INTEGER,
          deleted_at INTEGER,
          expires_at INTEGER,
          created_at INTEGER NOT NULL
        );
        INSERT INTO messages_phase8_new (
          id, conversation_id, sender_id, client_temp_id, kind, ciphertext, nonce,
          ephemeral_pub_key, media_id, reply_to_id, edited_at, deleted_at, expires_at, created_at
        )
        SELECT
          id, conversation_id, sender_id, client_temp_id, kind, ciphertext, nonce,
          ephemeral_pub_key, media_id, reply_to_id, edited_at, deleted_at, expires_at, created_at
        FROM messages;
        DROP TABLE messages;
        ALTER TABLE messages_phase8_new RENAME TO messages;
        CREATE INDEX IF NOT EXISTS messages_conv_id_idx ON messages (conversation_id, id);
        CREATE INDEX IF NOT EXISTS messages_conv_created_idx ON messages (conversation_id, created_at);
        CREATE INDEX IF NOT EXISTS messages_expires_idx ON messages (expires_at);
        CREATE INDEX IF NOT EXISTS messages_sender_idx ON messages (sender_id);
        CREATE UNIQUE INDEX IF NOT EXISTS messages_client_temp_idx ON messages (conversation_id, sender_id, client_temp_id);
      `);
    })();
  } finally {
    targetSqlite.exec("PRAGMA foreign_keys = ON;");
  }
}

function ensureUsersPhase9Columns(targetSqlite: Database): void {
  const columns = targetSqlite.query("PRAGMA table_info(users)").all() as Array<{
    name?: string;
  }>;
  const existing = new Set(columns.map((c) => c.name));
  if (!existing.has("last_seen_at")) {
    targetSqlite.exec("ALTER TABLE users ADD COLUMN last_seen_at INTEGER;");
  }
  if (!existing.has("hide_last_seen")) {
    targetSqlite.exec("ALTER TABLE users ADD COLUMN hide_last_seen INTEGER NOT NULL DEFAULT 0;");
  }
}

export function initDb(targetSqlite: Database = sqlite): void {
  applyPragmas(targetSqlite);
  targetSqlite.exec(INIT_SCHEMA_SQL);
  ensureMessagesPhase2Columns(targetSqlite);
  ensureUsersPhase3Columns(targetSqlite);
  ensureUsersPhase9Columns(targetSqlite);
  ensureMessagesKindConstraint(targetSqlite);
}

initDb(sqlite);

export type VoidChatDb = typeof db;
export { schema };
