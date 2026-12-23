import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:intl/intl.dart';

import '../../core/crypto/e2ee_service.dart';

/// Parsed prekey bundle returned by `GET /api/auth/keys/:userId`.
@immutable
class PeerKeyBundle {
  const PeerKeyBundle({
    required this.userId,
    required this.deviceId,
    required this.identityPubKey,
    required this.signedPrekeyPub,
    required this.signedPrekeySig,
    this.oneTimePrekey,
  });

  final String userId;
  final String deviceId;
  final String identityPubKey;
  final String signedPrekeyPub;
  final String signedPrekeySig;
  final String? oneTimePrekey;

  factory PeerKeyBundle.fromJson(Map<String, dynamic> json) {
    return PeerKeyBundle(
      userId: json['userId'] as String,
      deviceId: json['deviceId'] as String,
      identityPubKey: json['identityPubKey'] as String,
      signedPrekeyPub: json['signedPrekeyPub'] as String,
      signedPrekeySig: json['signedPrekeySig'] as String,
      oneTimePrekey: json['oneTimePrekey'] as String?,
    );
  }
}

/// Public user returned by `GET /api/users/search`.
@immutable
class UserSearchResult {
  const UserSearchResult({
    required this.id,
    required this.username,
    required this.displayName,
    required this.identityPubKey,
    this.bio = '',
    this.avatarUrl,
  });

  final String id;
  final String username;
  final String displayName;
  final String bio;
  final String? avatarUrl;
  final String identityPubKey;

  factory UserSearchResult.fromJson(Map<String, dynamic> json) {
    return UserSearchResult(
      id: json['id'] as String,
      username: json['username'] as String,
      displayName: json['displayName'] as String,
      bio: (json['bio'] as String?) ?? '',
      avatarUrl: json['avatarUrl'] as String?,
      identityPubKey: (json['identityPubKey'] as String?) ?? '',
    );
  }
}

/// Decrypted metadata carried inside the E2EE envelope of media/voice messages.
@immutable
class EncryptedMediaPayloadMeta {
  const EncryptedMediaPayloadMeta({
    required this.mediaKey,
    required this.mediaNonce,
    required this.mimeType,
    this.caption,
    this.durationMs,
    this.width,
    this.height,
  });

  final String mediaKey;
  final String mediaNonce;
  final String mimeType;
  final String? caption;
  final int? durationMs;
  final int? width;
  final int? height;

  String toJsonString() => jsonEncode(<String, dynamic>{
        'v': 1,
        'mediaKey': mediaKey,
        'mediaNonce': mediaNonce,
        'mimeType': mimeType,
        if (caption != null && caption!.isNotEmpty) 'caption': caption,
        if (durationMs != null) 'durationMs': durationMs,
        if (width != null) 'width': width,
        if (height != null) 'height': height,
      });

  static EncryptedMediaPayloadMeta? tryParse(String? raw) {
    if (raw == null || raw.isEmpty || !raw.startsWith('{')) return null;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) return null;
      final key = decoded['mediaKey'];
      final nonce = decoded['mediaNonce'];
      if (key is! String || nonce is! String) return null;
      return EncryptedMediaPayloadMeta(
        mediaKey: key,
        mediaNonce: nonce,
        mimeType: (decoded['mimeType'] as String?) ?? 'application/octet-stream',
        caption: decoded['caption'] as String?,
        durationMs: (decoded['durationMs'] as num?)?.toInt(),
        width: (decoded['width'] as num?)?.toInt(),
        height: (decoded['height'] as num?)?.toInt(),
      );
    } catch (_) {
      return null;
    }
  }
}

/// Multi-recipient E2EE envelope for group chats using existing X25519 +
/// AES-256-GCM primitives from [E2eeService].
///
/// Payload is encrypted once with a fresh random 256-bit key, and that key is
/// wrapped individually for every member's signed prekey (including sender).
abstract final class GroupE2eeEnvelope {
  static const String markerNonce = 'grp-v1';

  static bool isGroupCiphertext(String ciphertext, String nonce) {
    return nonce == markerNonce && ciphertext.startsWith('{');
  }

  static Future<String> encrypt({
    required E2eeService e2ee,
    required String plaintext,
    required List<PeerKeyBundle> recipientBundles,
  }) async {
    final blob = await e2ee.encryptMediaBlob(
      Uint8List.fromList(utf8.encode(plaintext)),
    );
    final keyPayload = jsonEncode(<String, String>{
      'k': blob.keyBase64,
      'n': blob.nonceBase64,
    });

    final wrapped = <String, Map<String, String>>{};
    for (final bundle in recipientBundles) {
      final env = await e2ee.encryptForRecipient(
        plaintext: keyPayload,
        recipientSignedPrekeyPubB64: bundle.signedPrekeyPub,
        recipientIdentityPubKeyB64: bundle.identityPubKey,
        recipientSignedPrekeySigB64: bundle.signedPrekeySig,
      );
      wrapped[bundle.userId] = <String, String>{
        'ct': env.ciphertext,
        'n': env.nonce,
        'epk': env.ephemeralPubKey,
      };
    }

    return jsonEncode(<String, dynamic>{
      'v': 1,
      'grp': true,
      'ct': base64Encode(blob.ciphertextBytes),
      'n': blob.nonceBase64,
      'keys': wrapped,
    });
  }

  static Future<String?> decrypt({
    required E2eeService e2ee,
    required String selfUserId,
    required String ciphertext,
  }) async {
    try {
      final decoded = jsonDecode(ciphertext);
      if (decoded is! Map<String, dynamic> || decoded['grp'] != true) {
        return null;
      }
      final keys = decoded['keys'];
      if (keys is! Map<String, dynamic>) return null;
      final mine = keys[selfUserId];
      if (mine is! Map<String, dynamic>) return null;

      final unwrappedJson = await e2ee.decryptFromSender(
        ciphertextB64: mine['ct'] as String,
        nonceB64: mine['n'] as String,
        ephemeralPubKeyB64: mine['epk'] as String,
      );
      final keyMap = jsonDecode(unwrappedJson) as Map<String, dynamic>;
      final clearBytes = await e2ee.decryptMediaBlob(
        ciphertextBytes: base64Decode(decoded['ct'] as String),
        keyBase64: keyMap['k'] as String,
        nonceBase64: keyMap['n'] as String,
      );
      return utf8.decode(clearBytes);
    } catch (_) {
      return null;
    }
  }
}

/// Converts backend reactions array `[{ userId, emoji }]` into Drift JSON map
/// `{"❤️": ["uid1", "uid2"]}`.
abstract final class ReactionsCodec {
  static String foldFromServerList(List<dynamic> rawList) {
    final map = <String, List<String>>{};
    for (final entry in rawList) {
      if (entry is! Map) continue;
      final emoji = entry['emoji'] as String?;
      final userId = entry['userId'] as String?;
      if (emoji == null || userId == null) continue;
      final users = map.putIfAbsent(emoji, () => <String>[]);
      if (!users.contains(userId)) {
        users.add(userId);
      }
    }
    return jsonEncode(map);
  }

  static Map<String, List<String>> decode(String reactionsJson) {
    if (reactionsJson.isEmpty || reactionsJson == '{}') {
      return const <String, List<String>>{};
    }
    try {
      final decoded = jsonDecode(reactionsJson);
      if (decoded is! Map) return const <String, List<String>>{};
      final out = <String, List<String>>{};
      decoded.forEach((key, value) {
        if (value is List) {
          final ids = value.whereType<String>().toList(growable: false);
          if (ids.isNotEmpty) {
            out[key.toString()] = ids;
          }
        }
      });
      return out;
    } catch (_) {
      return const <String, List<String>>{};
    }
  }

  static String applyEvent({
    required String existingJson,
    required String emoji,
    required String userId,
    required String action,
  }) {
    final mutable = <String, List<String>>{
      for (final e in decode(existingJson).entries)
        e.key: List<String>.from(e.value),
    };
    final users = mutable.putIfAbsent(emoji, () => <String>[]);
    if (action == 'added') {
      if (!users.contains(userId)) users.add(userId);
    } else {
      users.remove(userId);
      if (users.isEmpty) mutable.remove(emoji);
    }
    return jsonEncode(mutable);
  }
}

/// Concise tabular timestamp helpers for chat lists and thread separators.
abstract final class ChatTimeFormat {
  static final DateFormat _hm = DateFormat('HH:mm');
  static final DateFormat _weekday = DateFormat('EEE');
  static final DateFormat _shortDate = DateFormat('MMM d');
  static final DateFormat _fullDate = DateFormat('MMMM d, y');

  static String listTimestamp(int epochMs) {
    if (epochMs <= 0) return '';
    final dt = DateTime.fromMillisecondsSinceEpoch(epochMs);
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final msgDay = DateTime(dt.year, dt.month, dt.day);
    final diffDays = today.difference(msgDay).inDays;

    if (diffDays <= 0) return _hm.format(dt);
    if (diffDays == 1) return 'Yesterday';
    if (diffDays < 7) return _weekday.format(dt);
    return _shortDate.format(dt);
  }

  static String bubbleTimestamp(int epochMs) {
    final dt = DateTime.fromMillisecondsSinceEpoch(epochMs);
    return _hm.format(dt);
  }

  static String daySeparator(int epochMs) {
    final dt = DateTime.fromMillisecondsSinceEpoch(epochMs);
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final msgDay = DateTime(dt.year, dt.month, dt.day);
    final diffDays = today.difference(msgDay).inDays;

    if (diffDays == 0) return 'Today';
    if (diffDays == 1) return 'Yesterday';
    if (dt.year == now.year) return _shortDate.format(dt);
    return _fullDate.format(dt);
  }

  static bool isSameDay(int aMs, int bMs) {
    final a = DateTime.fromMillisecondsSinceEpoch(aMs);
    final b = DateTime.fromMillisecondsSinceEpoch(bMs);
    return a.year == b.year && a.month == b.month && a.day == b.day;
  }

  static String formatDuration(Duration duration) {
    final totalSec = duration.inSeconds;
    final min = totalSec ~/ 60;
    final sec = totalSec % 60;
    return '$min:${sec.toString().padLeft(2, '0')}';
  }
}

/// Original understated VoidChat presence formatter (never uses WA/TG "last seen").
String formatLastActive(
  int? lastSeenAtMs, {
  required bool isActive,
  DateTime? now,
}) {
  if (isActive) return 'Active now';
  if (lastSeenAtMs == null || lastSeenAtMs <= 0) {
    return 'End-to-end encrypted';
  }
  final current = now ?? DateTime.now();
  final dt = DateTime.fromMillisecondsSinceEpoch(lastSeenAtMs);
  final diff = current.difference(dt);
  if (diff.inSeconds < 60) return 'Active moments ago';
  if (diff.inMinutes < 60) return 'Active ${diff.inMinutes}m ago';

  final hh = dt.hour.toString().padLeft(2, '0');
  final mm = dt.minute.toString().padLeft(2, '0');
  final today = DateTime(current.year, current.month, current.day);
  final targetDay = DateTime(dt.year, dt.month, dt.day);
  final dayDiff = today.difference(targetDay).inDays;

  if (dayDiff == 0) return 'Active today · $hh:$mm';
  if (dayDiff == 1) return 'Active yesterday · $hh:$mm';
  return 'Active ${DateFormat('MMM d').format(dt)}';
}

/// Infers rich bubble kind when a message row arrives as `'text'` carrying a
/// structured JSON payload (GIF, location, or file).
String inferEffectiveMessageKind(String kind, String? plaintext) {
  if (kind != 'text' || plaintext == null || !plaintext.startsWith('{')) {
    return kind;
  }
  try {
    final decoded = jsonDecode(plaintext);
    if (decoded is! Map<String, dynamic>) return kind;
    final gifUrl = decoded['gifUrl'];
    final gifPreviewUrl = decoded['gifPreviewUrl'];
    if ((gifUrl is String && gifUrl.isNotEmpty) ||
        (gifPreviewUrl is String && gifPreviewUrl.isNotEmpty)) {
      return 'gif';
    }
    if (decoded['lat'] is num && decoded['lng'] is num) {
      return 'location';
    }
    if (decoded['fileName'] is String &&
        (decoded['fileName'] as String).isNotEmpty) {
      return 'file';
    }
    if (decoded['callId'] is String && decoded['outcome'] is String) {
      return 'call';
    }
  } catch (_) {}
  return kind;
}

/// Structured metadata stored in `kind: 'call'` timeline event messages.
@immutable
class CallEventMeta {
  const CallEventMeta({
    required this.callId,
    required this.mediaType,
    required this.outcome,
    required this.callerId,
    required this.calleeId,
    required this.durationSeconds,
    required this.startedAt,
    required this.endedAt,
  });

  final String callId;
  final String mediaType; // 'audio' | 'video'
  final String outcome; // 'completed' | 'missed' | 'declined' | 'cancelled' | 'busy'
  final String callerId;
  final String calleeId;
  final int durationSeconds;
  final int startedAt;
  final int endedAt;

  bool get isVideo => mediaType == 'video';

  bool isOutgoing(String? selfId) => selfId != null && callerId == selfId;

  bool isMissedFor(String? selfId) {
    final incoming = selfId == null || calleeId == selfId;
    return incoming && (outcome == 'missed' || outcome == 'cancelled');
  }

  String get formattedDuration {
    final mins = (durationSeconds ~/ 60).toString().padLeft(2, '0');
    final secs = (durationSeconds % 60).toString().padLeft(2, '0');
    return '$mins:$secs';
  }

  String titleFor(String? selfId) {
    final outgoing = isOutgoing(selfId);
    return switch (outcome) {
      'completed' => isVideo ? 'Video call' : 'Voice call',
      'missed' => outgoing
          ? (isVideo ? 'Unanswered video call' : 'Unanswered voice call')
          : (isVideo ? 'Missed video call' : 'Missed voice call'),
      'cancelled' => outgoing
          ? 'Cancelled call'
          : (isVideo ? 'Missed video call' : 'Missed voice call'),
      'declined' => outgoing ? 'Call declined' : 'Declined call',
      'busy' => 'Line busy',
      _ => isVideo ? 'Video call' : 'Voice call',
    };
  }

  String previewFor(String? selfId) {
    final title = titleFor(selfId);
    if (outcome == 'completed' && durationSeconds > 0) {
      return '$title · $formattedDuration';
    }
    return title;
  }

  static CallEventMeta? tryParse(String? raw) {
    if (raw == null || raw.isEmpty || !raw.startsWith('{')) return null;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) return null;
      final callId = decoded['callId'];
      final outcome = decoded['outcome'];
      if (callId is! String || outcome is! String) return null;
      return CallEventMeta(
        callId: callId,
        mediaType: (decoded['mediaType'] as String?) ?? 'audio',
        outcome: outcome,
        callerId: (decoded['callerId'] as String?) ?? '',
        calleeId: (decoded['calleeId'] as String?) ?? '',
        durationSeconds: (decoded['durationSeconds'] as num?)?.toInt() ?? 0,
        startedAt: (decoded['startedAt'] as num?)?.toInt() ?? 0,
        endedAt: (decoded['endedAt'] as num?)?.toInt() ?? 0,
      );
    } catch (_) {
      return null;
    }
  }
}

/// Preview string helper for conversation list rows.
String formatMessagePreview({
  required String kind,
  required String? plaintext,
  bool isDeleted = false,
  String? selfId,
}) {
  if (isDeleted) return 'Message deleted';
  final effectiveKind = inferEffectiveMessageKind(kind, plaintext);
  return switch (effectiveKind) {
    'call' => () {
        final meta = CallEventMeta.tryParse(plaintext);
        if (meta != null) return meta.previewFor(selfId);
        return 'Call';
      }(),
    'file' => 'File',
    'video' => 'Video',
    'location' => 'Location',
    'gif' => 'GIF',
    'media' => () {
        final meta = EncryptedMediaPayloadMeta.tryParse(plaintext);
        final caption = meta?.caption?.trim();
        if (caption != null && caption.isNotEmpty) return 'Photo · $caption';
        return 'Photo';
      }(),
    'voice' => () {
        final meta = EncryptedMediaPayloadMeta.tryParse(plaintext);
        if (meta?.durationMs != null && meta!.durationMs! > 0) {
          return 'Voice note (${ChatTimeFormat.formatDuration(Duration(milliseconds: meta.durationMs!))})';
        }
        return 'Voice note';
      }(),
    'snap' => 'Snap',
    'system' => plaintext ?? 'System message',
    _ => (plaintext != null && plaintext.isNotEmpty)
        ? plaintext
        : 'Encrypted message',
  };
}

/// Rank order so receipt updates never regress (e.g. read -> delivered).
int receiptStatusRank(String status) {
  return switch (status) {
    'failed' => -1,
    'sending' => 0,
    'sent' => 1,
    'delivered' => 2,
    'read' => 3,
    'opened' => 4,
    'screenshotted' => 5,
    _ => 0,
  };
}
