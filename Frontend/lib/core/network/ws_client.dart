import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:web_socket_channel/web_socket_channel.dart';

import 'api_config.dart';

enum WsConnectionStatus { disconnected, connecting, connected }

/// Parsed server -> client WebSocket frame matching `Backend/src/ws/protocol.ts`.
sealed class WsServerEvent {
  const WsServerEvent();

  static WsServerEvent? tryParse(String raw) {
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) return null;
      return switch (decoded['type']) {
        'msg.new' => WsMessageNewEvent.fromJson(decoded),
        'msg.ack' => WsMessageAckEvent.fromJson(decoded),
        'msg.edit' => WsMessageEditEvent.fromJson(decoded),
        'msg.delete' => WsMessageDeleteEvent.fromJson(decoded),
        'typing' => WsTypingEvent.fromJson(decoded),
        'presence' => WsPresenceEvent.fromJson(decoded),
        'msg.reaction' => WsReactionEvent.fromJson(decoded),
        'conv.updated' => WsConversationUpdatedEvent.fromJson(decoded),
        'call.incoming' => WsCallIncomingEvent.fromJson(decoded),
        'call.ringing' => WsCallRingingEvent.fromJson(decoded),
        'call.accepted' => WsCallAcceptedEvent.fromJson(decoded),
        'call.declined' => WsCallDeclinedEvent.fromJson(decoded),
        'call.ended' => WsCallEndedEvent.fromJson(decoded),
        'call.offer' => WsCallOfferEvent.fromJson(decoded),
        'call.answer' => WsCallAnswerEvent.fromJson(decoded),
        'call.ice' => WsCallIceEvent.fromJson(decoded),
        'call.video_upgrade_request' =>
          WsCallVideoUpgradeRequestEvent.fromJson(decoded),
        'call.video_upgrade_response' =>
          WsCallVideoUpgradeResponseEvent.fromJson(decoded),
        'call.promoted_to_conference' =>
          WsCallPromotedToConferenceEvent.fromJson(decoded),
        'group_call.ring' => WsGroupCallRingEvent.fromJson(decoded),
        'group_call.participants' =>
          WsGroupCallParticipantsEvent.fromJson(decoded),
        'group_call.offer' => WsGroupCallOfferEvent.fromJson(decoded),
        'group_call.answer' => WsGroupCallAnswerEvent.fromJson(decoded),
        'group_call.ice' => WsGroupCallIceEvent.fromJson(decoded),
        'group_call.ended' => WsGroupCallEndedEvent.fromJson(decoded),
        'error' => WsErrorEvent.fromJson(decoded),
        'pong' => WsPongEvent(ts: (decoded['ts'] as num?)?.toInt() ?? 0),
        _ => null,
      };
    } catch (_) {
      return null;
    }
  }
}

class WsMessagePayload {
  const WsMessagePayload({
    required this.id,
    required this.conversationId,
    required this.senderId,
    required this.kind,
    required this.ciphertext,
    required this.nonce,
    required this.createdAt,
    this.ephemeralPubKey,
    this.mediaId,
    this.replyToId,
    this.expiresAt,
    this.editedAt,
    this.deletedAt,
    this.clientTempId,
  });

  final String id;
  final String conversationId;
  final String senderId;
  final String kind;
  final String ciphertext;
  final String nonce;
  final String? ephemeralPubKey;
  final String? mediaId;
  final String? replyToId;
  final int? expiresAt;
  final int? editedAt;
  final int? deletedAt;
  final int createdAt;
  final String? clientTempId;

  factory WsMessagePayload.fromJson(Map<String, dynamic> json) {
    return WsMessagePayload(
      id: json['id'] as String,
      conversationId: json['conversationId'] as String,
      senderId: json['senderId'] as String,
      kind: (json['kind'] as String?) ?? 'text',
      ciphertext: json['ciphertext'] as String,
      nonce: json['nonce'] as String,
      ephemeralPubKey: json['ephemeralPubKey'] as String?,
      mediaId: json['mediaId'] as String?,
      replyToId: json['replyToId'] as String?,
      expiresAt: (json['expiresAt'] as num?)?.toInt(),
      editedAt: (json['editedAt'] as num?)?.toInt(),
      deletedAt: (json['deletedAt'] as num?)?.toInt(),
      createdAt: (json['createdAt'] as num).toInt(),
      clientTempId: json['clientTempId'] as String?,
    );
  }
}

class WsMessageNewEvent extends WsServerEvent {
  const WsMessageNewEvent({required this.message});
  final WsMessagePayload message;

  factory WsMessageNewEvent.fromJson(Map<String, dynamic> json) {
    return WsMessageNewEvent(
      message: WsMessagePayload.fromJson(json['message'] as Map<String, dynamic>),
    );
  }
}

class WsMessageEditEvent extends WsServerEvent {
  const WsMessageEditEvent({
    required this.conversationId,
    required this.messageId,
    required this.ciphertext,
    required this.nonce,
    required this.editedAt,
    this.ephemeralPubKey,
  });

  final String conversationId;
  final String messageId;
  final String ciphertext;
  final String nonce;
  final String? ephemeralPubKey;
  final int editedAt;

  factory WsMessageEditEvent.fromJson(Map<String, dynamic> json) {
    return WsMessageEditEvent(
      conversationId: json['conversationId'] as String,
      messageId: json['messageId'] as String,
      ciphertext: json['ciphertext'] as String,
      nonce: json['nonce'] as String,
      ephemeralPubKey: json['ephemeralPubKey'] as String?,
      editedAt: (json['editedAt'] as num).toInt(),
    );
  }
}

class WsMessageDeleteEvent extends WsServerEvent {
  const WsMessageDeleteEvent({
    required this.conversationId,
    required this.messageId,
    required this.deletedAt,
  });

  final String conversationId;
  final String messageId;
  final int deletedAt;

  factory WsMessageDeleteEvent.fromJson(Map<String, dynamic> json) {
    return WsMessageDeleteEvent(
      conversationId: json['conversationId'] as String,
      messageId: json['messageId'] as String,
      deletedAt: (json['deletedAt'] as num).toInt(),
    );
  }
}

class WsMessageAckEvent extends WsServerEvent {
  const WsMessageAckEvent({
    required this.messageId,
    required this.conversationId,
    required this.userId,
    required this.status,
    required this.updatedAt,
    this.clientTempId,
  });

  final String messageId;
  final String conversationId;
  final String userId;
  final String status;
  final int updatedAt;
  final String? clientTempId;

  factory WsMessageAckEvent.fromJson(Map<String, dynamic> json) {
    return WsMessageAckEvent(
      messageId: json['messageId'] as String,
      conversationId: json['conversationId'] as String,
      userId: json['userId'] as String,
      status: json['status'] as String,
      updatedAt: (json['updatedAt'] as num).toInt(),
      clientTempId: json['clientTempId'] as String?,
    );
  }
}

class WsTypingEvent extends WsServerEvent {
  const WsTypingEvent({
    required this.conversationId,
    required this.userId,
    required this.isTyping,
    required this.ts,
  });

  final String conversationId;
  final String userId;
  final bool isTyping;
  final int ts;

  factory WsTypingEvent.fromJson(Map<String, dynamic> json) {
    return WsTypingEvent(
      conversationId: json['conversationId'] as String,
      userId: json['userId'] as String,
      isTyping: json['isTyping'] as bool? ?? false,
      ts: (json['ts'] as num?)?.toInt() ?? 0,
    );
  }
}

class WsPresenceEvent extends WsServerEvent {
  const WsPresenceEvent({
    required this.userId,
    required this.online,
    required this.status,
    this.lastSeenAt,
  });

  final String userId;
  final bool online;
  final String status; // 'active' | 'offline'
  final int? lastSeenAt;

  bool get isActive => status == 'active' && online;

  factory WsPresenceEvent.fromJson(Map<String, dynamic> json) {
    final online = json['online'] as bool? ?? false;
    final rawStatus = json['status'] as String?;
    return WsPresenceEvent(
      userId: json['userId'] as String,
      online: online,
      status: rawStatus ?? (online ? 'active' : 'offline'),
      lastSeenAt: (json['lastSeenAt'] as num?)?.toInt(),
    );
  }
}

class WsReactionEvent extends WsServerEvent {
  const WsReactionEvent({
    required this.conversationId,
    required this.messageId,
    required this.userId,
    required this.emoji,
    required this.action,
    required this.ts,
  });

  final String conversationId;
  final String messageId;
  final String userId;
  final String emoji;
  final String action; // 'added' | 'removed'
  final int ts;

  factory WsReactionEvent.fromJson(Map<String, dynamic> json) {
    return WsReactionEvent(
      conversationId: json['conversationId'] as String,
      messageId: json['messageId'] as String,
      userId: json['userId'] as String,
      emoji: json['emoji'] as String,
      action: json['action'] as String,
      ts: (json['ts'] as num?)?.toInt() ?? 0,
    );
  }
}

class WsErrorEvent extends WsServerEvent {
  const WsErrorEvent({
    required this.code,
    required this.message,
    this.ref,
  });

  final String code;
  final String message;
  final String? ref;

  factory WsErrorEvent.fromJson(Map<String, dynamic> json) {
    return WsErrorEvent(
      code: (json['code'] as String?) ?? 'unknown',
      message: (json['message'] as String?) ?? 'WebSocket error',
      ref: json['ref'] as String?,
    );
  }
}

class WsPongEvent extends WsServerEvent {
  const WsPongEvent({required this.ts});
  final int ts;
}

class WsConversationUpdatedEvent extends WsServerEvent {
  const WsConversationUpdatedEvent({
    required this.conversationId,
    required this.reason,
    required this.actorUserId,
  });

  final String conversationId;
  final String reason; // 'metadata' | 'members' | 'role'
  final String actorUserId;

  factory WsConversationUpdatedEvent.fromJson(Map<String, dynamic> json) {
    return WsConversationUpdatedEvent(
      conversationId: json['conversationId'] as String,
      reason: (json['reason'] as String?) ?? 'metadata',
      actorUserId: (json['actorUserId'] as String?) ?? '',
    );
  }
}

class WsCallCaller {
  const WsCallCaller({
    required this.id,
    required this.username,
    required this.displayName,
    this.avatarUrl,
  });

  final String id;
  final String username;
  final String displayName;
  final String? avatarUrl;

  factory WsCallCaller.fromJson(Map<String, dynamic> json) {
    return WsCallCaller(
      id: json['id'] as String,
      username: (json['username'] as String?) ?? '',
      displayName: (json['displayName'] as String?) ?? '',
      avatarUrl: json['avatarUrl'] as String?,
    );
  }
}

class WsCallIncomingEvent extends WsServerEvent {
  const WsCallIncomingEvent({
    required this.callId,
    required this.mediaType,
    required this.caller,
    required this.createdAt,
    this.conversationId,
  });

  final String callId;
  final String? conversationId;
  final String mediaType; // 'audio' | 'video'
  final WsCallCaller caller;
  final int createdAt;

  factory WsCallIncomingEvent.fromJson(Map<String, dynamic> json) {
    return WsCallIncomingEvent(
      callId: json['callId'] as String,
      conversationId: json['conversationId'] as String?,
      mediaType: (json['mediaType'] as String?) ?? 'audio',
      caller: WsCallCaller.fromJson(json['caller'] as Map<String, dynamic>),
      createdAt: (json['createdAt'] as num?)?.toInt() ?? 0,
    );
  }
}

class WsCallRingingEvent extends WsServerEvent {
  const WsCallRingingEvent({
    required this.callId,
    required this.calleeOnline,
  });

  final String callId;
  final bool calleeOnline;

  factory WsCallRingingEvent.fromJson(Map<String, dynamic> json) {
    return WsCallRingingEvent(
      callId: json['callId'] as String,
      calleeOnline: json['calleeOnline'] as bool? ?? false,
    );
  }
}

class WsCallAcceptedEvent extends WsServerEvent {
  const WsCallAcceptedEvent({
    required this.callId,
    required this.acceptedByUserId,
    required this.acceptedByDeviceId,
  });

  final String callId;
  final String acceptedByUserId;
  final String acceptedByDeviceId;

  factory WsCallAcceptedEvent.fromJson(Map<String, dynamic> json) {
    return WsCallAcceptedEvent(
      callId: json['callId'] as String,
      acceptedByUserId: (json['acceptedByUserId'] as String?) ?? '',
      acceptedByDeviceId: (json['acceptedByDeviceId'] as String?) ?? '',
    );
  }
}

class WsCallDeclinedEvent extends WsServerEvent {
  const WsCallDeclinedEvent({
    required this.callId,
    required this.reason,
  });

  final String callId;
  final String reason;

  factory WsCallDeclinedEvent.fromJson(Map<String, dynamic> json) {
    return WsCallDeclinedEvent(
      callId: json['callId'] as String,
      reason: (json['reason'] as String?) ?? 'declined',
    );
  }
}

class WsCallEndedEvent extends WsServerEvent {
  const WsCallEndedEvent({
    required this.callId,
    required this.reason,
    required this.endedByUserId,
  });

  final String callId;
  final String reason;
  final String endedByUserId;

  factory WsCallEndedEvent.fromJson(Map<String, dynamic> json) {
    return WsCallEndedEvent(
      callId: json['callId'] as String,
      reason: (json['reason'] as String?) ?? 'ended',
      endedByUserId: (json['endedByUserId'] as String?) ?? '',
    );
  }
}

class WsCallOfferEvent extends WsServerEvent {
  const WsCallOfferEvent({
    required this.callId,
    required this.fromUserId,
    required this.sdp,
    required this.sdpType,
  });

  final String callId;
  final String fromUserId;
  final String sdp;
  final String sdpType;

  factory WsCallOfferEvent.fromJson(Map<String, dynamic> json) {
    return WsCallOfferEvent(
      callId: json['callId'] as String,
      fromUserId: (json['fromUserId'] as String?) ?? '',
      sdp: json['sdp'] as String,
      sdpType: (json['sdpType'] as String?) ?? 'offer',
    );
  }
}

class WsCallAnswerEvent extends WsServerEvent {
  const WsCallAnswerEvent({
    required this.callId,
    required this.fromUserId,
    required this.sdp,
    required this.sdpType,
  });

  final String callId;
  final String fromUserId;
  final String sdp;
  final String sdpType;

  factory WsCallAnswerEvent.fromJson(Map<String, dynamic> json) {
    return WsCallAnswerEvent(
      callId: json['callId'] as String,
      fromUserId: (json['fromUserId'] as String?) ?? '',
      sdp: json['sdp'] as String,
      sdpType: (json['sdpType'] as String?) ?? 'answer',
    );
  }
}

class WsCallIceEvent extends WsServerEvent {
  const WsCallIceEvent({
    required this.callId,
    required this.fromUserId,
    required this.candidate,
    this.sdpMid,
    this.sdpMLineIndex,
  });

  final String callId;
  final String fromUserId;
  final String candidate;
  final String? sdpMid;
  final int? sdpMLineIndex;

  factory WsCallIceEvent.fromJson(Map<String, dynamic> json) {
    return WsCallIceEvent(
      callId: json['callId'] as String,
      fromUserId: (json['fromUserId'] as String?) ?? '',
      candidate: json['candidate'] as String,
      sdpMid: json['sdpMid'] as String?,
      sdpMLineIndex: (json['sdpMLineIndex'] as num?)?.toInt(),
    );
  }
}

class WsCallVideoUpgradeRequestEvent extends WsServerEvent {
  const WsCallVideoUpgradeRequestEvent({
    required this.callId,
    required this.fromUserId,
  });

  final String callId;
  final String fromUserId;

  factory WsCallVideoUpgradeRequestEvent.fromJson(Map<String, dynamic> json) {
    return WsCallVideoUpgradeRequestEvent(
      callId: json['callId'] as String,
      fromUserId: (json['fromUserId'] as String?) ?? '',
    );
  }
}

class WsCallVideoUpgradeResponseEvent extends WsServerEvent {
  const WsCallVideoUpgradeResponseEvent({
    required this.callId,
    required this.fromUserId,
    required this.accepted,
  });

  final String callId;
  final String fromUserId;
  final bool accepted;

  factory WsCallVideoUpgradeResponseEvent.fromJson(Map<String, dynamic> json) {
    return WsCallVideoUpgradeResponseEvent(
      callId: json['callId'] as String,
      fromUserId: (json['fromUserId'] as String?) ?? '',
      accepted: json['accepted'] as bool? ?? false,
    );
  }
}

class WsCallPromotedToConferenceEvent extends WsServerEvent {
  const WsCallPromotedToConferenceEvent({
    required this.callId,
    required this.conversationId,
    required this.mediaType,
    required this.participants,
  });

  final String callId;
  final String conversationId;
  final String mediaType;
  final List<WsGroupCallParticipant> participants;

  factory WsCallPromotedToConferenceEvent.fromJson(Map<String, dynamic> json) {
    final rawList = (json['participants'] as List<dynamic>?) ?? const <dynamic>[];
    return WsCallPromotedToConferenceEvent(
      callId: json['callId'] as String,
      conversationId: (json['conversationId'] as String?) ?? '',
      mediaType: (json['mediaType'] as String?) ?? 'audio',
      participants: rawList
          .whereType<Map<String, dynamic>>()
          .map(WsGroupCallParticipant.fromJson)
          .toList(growable: false),
    );
  }
}

class WsGroupCallParticipant {
  const WsGroupCallParticipant({
    required this.userId,
    required this.username,
    required this.displayName,
    this.avatarUrl,
  });

  final String userId;
  final String username;
  final String displayName;
  final String? avatarUrl;

  factory WsGroupCallParticipant.fromJson(Map<String, dynamic> json) {
    return WsGroupCallParticipant(
      userId: json['userId'] as String,
      username: (json['username'] as String?) ?? '',
      displayName: (json['displayName'] as String?) ?? '',
      avatarUrl: json['avatarUrl'] as String?,
    );
  }
}

class WsGroupCallRingEvent extends WsServerEvent {
  const WsGroupCallRingEvent({
    required this.callId,
    required this.conversationId,
    required this.groupTitle,
    required this.mediaType,
    required this.startedBy,
    required this.participants,
  });

  final String callId;
  final String conversationId;
  final String groupTitle;
  final String mediaType;
  final WsCallCaller startedBy;
  final List<WsGroupCallParticipant> participants;

  factory WsGroupCallRingEvent.fromJson(Map<String, dynamic> json) {
    final rawList = (json['participants'] as List<dynamic>?) ?? const <dynamic>[];
    return WsGroupCallRingEvent(
      callId: json['callId'] as String,
      conversationId: json['conversationId'] as String,
      groupTitle: (json['groupTitle'] as String?) ?? 'Group call',
      mediaType: (json['mediaType'] as String?) ?? 'audio',
      startedBy: WsCallCaller.fromJson(json['startedBy'] as Map<String, dynamic>),
      participants: rawList
          .whereType<Map<String, dynamic>>()
          .map(WsGroupCallParticipant.fromJson)
          .toList(growable: false),
    );
  }
}

class WsGroupCallParticipantsEvent extends WsServerEvent {
  const WsGroupCallParticipantsEvent({
    required this.callId,
    required this.conversationId,
    required this.mediaType,
    required this.participants,
  });

  final String callId;
  final String conversationId;
  final String mediaType;
  final List<WsGroupCallParticipant> participants;

  factory WsGroupCallParticipantsEvent.fromJson(Map<String, dynamic> json) {
    final rawList = (json['participants'] as List<dynamic>?) ?? const <dynamic>[];
    return WsGroupCallParticipantsEvent(
      callId: json['callId'] as String,
      conversationId: json['conversationId'] as String,
      mediaType: (json['mediaType'] as String?) ?? 'audio',
      participants: rawList
          .whereType<Map<String, dynamic>>()
          .map(WsGroupCallParticipant.fromJson)
          .toList(growable: false),
    );
  }
}

class WsGroupCallOfferEvent extends WsServerEvent {
  const WsGroupCallOfferEvent({
    required this.callId,
    required this.fromUserId,
    required this.sdp,
    required this.sdpType,
  });

  final String callId;
  final String fromUserId;
  final String sdp;
  final String sdpType;

  factory WsGroupCallOfferEvent.fromJson(Map<String, dynamic> json) {
    return WsGroupCallOfferEvent(
      callId: json['callId'] as String,
      fromUserId: (json['fromUserId'] as String?) ?? '',
      sdp: json['sdp'] as String,
      sdpType: (json['sdpType'] as String?) ?? 'offer',
    );
  }
}

class WsGroupCallAnswerEvent extends WsServerEvent {
  const WsGroupCallAnswerEvent({
    required this.callId,
    required this.fromUserId,
    required this.sdp,
    required this.sdpType,
  });

  final String callId;
  final String fromUserId;
  final String sdp;
  final String sdpType;

  factory WsGroupCallAnswerEvent.fromJson(Map<String, dynamic> json) {
    return WsGroupCallAnswerEvent(
      callId: json['callId'] as String,
      fromUserId: (json['fromUserId'] as String?) ?? '',
      sdp: json['sdp'] as String,
      sdpType: (json['sdpType'] as String?) ?? 'answer',
    );
  }
}

class WsGroupCallIceEvent extends WsServerEvent {
  const WsGroupCallIceEvent({
    required this.callId,
    required this.fromUserId,
    required this.candidate,
    this.sdpMid,
    this.sdpMLineIndex,
  });

  final String callId;
  final String fromUserId;
  final String candidate;
  final String? sdpMid;
  final int? sdpMLineIndex;

  factory WsGroupCallIceEvent.fromJson(Map<String, dynamic> json) {
    return WsGroupCallIceEvent(
      callId: json['callId'] as String,
      fromUserId: (json['fromUserId'] as String?) ?? '',
      candidate: json['candidate'] as String,
      sdpMid: json['sdpMid'] as String?,
      sdpMLineIndex: (json['sdpMLineIndex'] as num?)?.toInt(),
    );
  }
}

class WsGroupCallEndedEvent extends WsServerEvent {
  const WsGroupCallEndedEvent({
    required this.callId,
    required this.conversationId,
    required this.reason,
  });

  final String callId;
  final String conversationId;
  final String reason;

  factory WsGroupCallEndedEvent.fromJson(Map<String, dynamic> json) {
    return WsGroupCallEndedEvent(
      callId: json['callId'] as String,
      conversationId: json['conversationId'] as String,
      reason: (json['reason'] as String?) ?? 'ended',
    );
  }
}

/// Real-time WebSocket client with 25s heartbeat and exponential backoff.
class WsClient {
  WsClient({
    required this.tokenProvider,
    this.onBeforeReconnect,
    String? wsUrl,
    this.heartbeatInterval = const Duration(seconds: 25),
    this.maxReconnectDelay = const Duration(seconds: 30),
  }) : _wsUrl = wsUrl ?? ApiConfig.wsUrl;

  final Future<String?> Function() tokenProvider;
  final Future<void> Function(int attempt)? onBeforeReconnect;
  final String _wsUrl;
  final Duration heartbeatInterval;
  final Duration maxReconnectDelay;

  final StreamController<WsServerEvent> _eventController =
      StreamController<WsServerEvent>.broadcast();
  final StreamController<WsConnectionStatus> _statusController =
      StreamController<WsConnectionStatus>.broadcast();

  WebSocketChannel? _channel;
  StreamSubscription<dynamic>? _subscription;
  Timer? _heartbeatTimer;
  Timer? _reconnectTimer;

  WsConnectionStatus _status = WsConnectionStatus.disconnected;
  int _reconnectAttempts = 0;
  bool _shouldStayConnected = false;
  bool _disposed = false;

  Stream<WsServerEvent> get events => _eventController.stream;
  Stream<WsConnectionStatus> get statusStream => _statusController.stream;
  WsConnectionStatus get status => _status;
  bool get isConnected => _status == WsConnectionStatus.connected;

  Future<void> connect() async {
    if (_disposed) return;
    _shouldStayConnected = true;
    _reconnectTimer?.cancel();
    if (_status == WsConnectionStatus.connected ||
        _status == WsConnectionStatus.connecting) {
      return;
    }
    await _openSocket();
  }

  Future<void> disconnect() async {
    _shouldStayConnected = false;
    _reconnectAttempts = 0;
    _reconnectTimer?.cancel();
    _stopHeartbeat();
    await _teardownChannel();
    _setStatus(WsConnectionStatus.disconnected);
  }

  Future<void> _openSocket() async {
    if (_disposed || !_shouldStayConnected) return;
    _setStatus(WsConnectionStatus.connecting);

    final token = await tokenProvider();
    if (token == null || token.isEmpty) {
      _setStatus(WsConnectionStatus.disconnected);
      return;
    }

    try {
      final uri = Uri.parse(_wsUrl).replace(
        queryParameters: <String, String>{
          'token': token,
          'mode': 'foreground',
        },
      );
      final channel = WebSocketChannel.connect(uri);
      _channel = channel;

      await channel.ready;
      if (_disposed || !_shouldStayConnected || _channel != channel) {
        await channel.sink.close();
        return;
      }

      _reconnectAttempts = 0;
      _setStatus(WsConnectionStatus.connected);
      _startHeartbeat();

      _subscription = channel.stream.listen(
        (dynamic data) {
          if (data is String) {
            final event = WsServerEvent.tryParse(data);
            if (event != null && !_eventController.isClosed) {
              _eventController.add(event);
            }
          }
        },
        onError: (_) => _handleDisconnect(),
        onDone: _handleDisconnect,
        cancelOnError: true,
      );
    } catch (_) {
      _handleDisconnect();
    }
  }

  void _handleDisconnect() {
    _stopHeartbeat();
    unawaited(_teardownChannel());
    if (_disposed || !_shouldStayConnected) {
      _setStatus(WsConnectionStatus.disconnected);
      return;
    }
    _setStatus(WsConnectionStatus.disconnected);
    _scheduleReconnect();
  }

  void _scheduleReconnect() {
    _reconnectTimer?.cancel();
    final attempt = _reconnectAttempts;
    final exponent = math.min(attempt, 6);
    final delayMs = math.min(
      500 * (1 << exponent),
      maxReconnectDelay.inMilliseconds,
    );
    _reconnectAttempts++;

    _reconnectTimer = Timer(Duration(milliseconds: delayMs), () async {
      if (_disposed || !_shouldStayConnected) return;
      if (onBeforeReconnect != null) {
        await onBeforeReconnect!(attempt);
      }
      await _openSocket();
    });
  }

  void _startHeartbeat() {
    _stopHeartbeat();
    _heartbeatTimer = Timer.periodic(heartbeatInterval, (_) {
      sendPing();
    });
  }

  void _stopHeartbeat() {
    _heartbeatTimer?.cancel();
    _heartbeatTimer = null;
  }

  Future<void> _teardownChannel() async {
    final sub = _subscription;
    _subscription = null;
    await sub?.cancel();

    final ch = _channel;
    _channel = null;
    if (ch != null) {
      try {
        await ch.sink.close();
      } catch (_) {
        // Socket may already be closed.
      }
    }
  }

  void _setStatus(WsConnectionStatus next) {
    if (_status == next) return;
    _status = next;
    if (!_statusController.isClosed) {
      _statusController.add(next);
    }
  }

  bool _sendJson(Map<String, dynamic> payload) {
    final channel = _channel;
    if (channel == null || _status != WsConnectionStatus.connected) {
      return false;
    }
    try {
      channel.sink.add(jsonEncode(payload));
      return true;
    } catch (_) {
      return false;
    }
  }

  bool sendMessage({
    required String conversationId,
    required String ciphertext,
    required String nonce,
    String kind = 'text',
    String? ephemeralPubKey,
    String? clientTempId,
    String? mediaId,
    String? replyToId,
    int? expiresAt,
    bool? viewOnce,
    int? maxViews,
  }) {
    return _sendJson(<String, dynamic>{
      'type': 'msg.send',
      'conversationId': conversationId,
      'kind': kind,
      'ciphertext': ciphertext,
      'nonce': nonce,
      'clientTempId': ?clientTempId,
      'ephemeralPubKey': ?ephemeralPubKey,
      'mediaId': ?mediaId,
      'replyToId': ?replyToId,
      'expiresAt': ?expiresAt,
      'viewOnce': ?viewOnce,
      'maxViews': ?maxViews,
    });
  }

  bool sendAck({
    required String messageId,
    required String status,
    String? conversationId,
  }) {
    return _sendJson(<String, dynamic>{
      'type': 'msg.ack',
      'messageId': messageId,
      'conversationId': ?conversationId,
      'status': status,
    });
  }

  bool sendTypingStart(String conversationId) {
    return _sendJson(<String, dynamic>{
      'type': 'typing.start',
      'conversationId': conversationId,
    });
  }

  bool sendTypingStop(String conversationId) {
    return _sendJson(<String, dynamic>{
      'type': 'typing.stop',
      'conversationId': conversationId,
    });
  }

  bool subscribePresence(List<String> userIds) {
    if (userIds.isEmpty) return true;
    return _sendJson(<String, dynamic>{
      'type': 'presence.subscribe',
      'userIds': userIds.take(200).toList(growable: false),
    });
  }

  bool sendPing() {
    return _sendJson(<String, dynamic>{
      'type': 'ping',
      'ts': DateTime.now().millisecondsSinceEpoch,
    });
  }

  bool sendCallInvite({
    required String callId,
    required String targetUserId,
    required String mediaType,
    String? conversationId,
  }) {
    return _sendJson(<String, dynamic>{
      'type': 'call.invite',
      'callId': callId,
      'targetUserId': targetUserId,
      'mediaType': mediaType,
      'conversationId': ?conversationId,
    });
  }

  bool sendCallAccept({required String callId}) {
    return _sendJson(<String, dynamic>{
      'type': 'call.accept',
      'callId': callId,
    });
  }

  bool sendCallDecline({required String callId, String? reason}) {
    return _sendJson(<String, dynamic>{
      'type': 'call.decline',
      'callId': callId,
      'reason': ?reason,
    });
  }

  bool sendCallEnd({required String callId, String? reason}) {
    return _sendJson(<String, dynamic>{
      'type': 'call.end',
      'callId': callId,
      'reason': ?reason,
    });
  }

  bool sendCallOffer({
    required String callId,
    required String sdp,
    String sdpType = 'offer',
  }) {
    return _sendJson(<String, dynamic>{
      'type': 'call.offer',
      'callId': callId,
      'sdp': sdp,
      'sdpType': sdpType,
    });
  }

  bool sendCallAnswer({
    required String callId,
    required String sdp,
    String sdpType = 'answer',
  }) {
    return _sendJson(<String, dynamic>{
      'type': 'call.answer',
      'callId': callId,
      'sdp': sdp,
      'sdpType': sdpType,
    });
  }

  bool sendCallIce({
    required String callId,
    required String candidate,
    String? sdpMid,
    int? sdpMLineIndex,
  }) {
    return _sendJson(<String, dynamic>{
      'type': 'call.ice',
      'callId': callId,
      'candidate': candidate,
      'sdpMid': ?sdpMid,
      'sdpMLineIndex': ?sdpMLineIndex,
    });
  }

  bool sendCallVideoUpgradeRequest(String callId) {
    return _sendJson(<String, dynamic>{
      'type': 'call.video_upgrade_request',
      'callId': callId,
    });
  }

  bool sendCallVideoUpgradeResponse(String callId, {required bool accepted}) {
    return _sendJson(<String, dynamic>{
      'type': 'call.video_upgrade_response',
      'callId': callId,
      'accepted': accepted,
    });
  }

  bool sendCallAddParticipant({
    required String callId,
    required String targetUserId,
  }) {
    return _sendJson(<String, dynamic>{
      'type': 'call.add_participant',
      'callId': callId,
      'targetUserId': targetUserId,
    });
  }

  bool sendGroupCallStart({
    required String conversationId,
    required String mediaType,
  }) {
    return _sendJson(<String, dynamic>{
      'type': 'group_call.start',
      'conversationId': conversationId,
      'mediaType': mediaType,
    });
  }

  bool sendGroupCallJoin({required String callId}) {
    return _sendJson(<String, dynamic>{
      'type': 'group_call.join',
      'callId': callId,
    });
  }

  bool sendGroupCallLeave({required String callId}) {
    return _sendJson(<String, dynamic>{
      'type': 'group_call.leave',
      'callId': callId,
    });
  }

  bool sendGroupCallOffer({
    required String callId,
    required String targetUserId,
    required String sdp,
    String sdpType = 'offer',
  }) {
    return _sendJson(<String, dynamic>{
      'type': 'group_call.offer',
      'callId': callId,
      'targetUserId': targetUserId,
      'sdp': sdp,
      'sdpType': sdpType,
    });
  }

  bool sendGroupCallAnswer({
    required String callId,
    required String targetUserId,
    required String sdp,
    String sdpType = 'answer',
  }) {
    return _sendJson(<String, dynamic>{
      'type': 'group_call.answer',
      'callId': callId,
      'targetUserId': targetUserId,
      'sdp': sdp,
      'sdpType': sdpType,
    });
  }

  bool sendGroupCallIce({
    required String callId,
    required String targetUserId,
    required String candidate,
    String? sdpMid,
    int? sdpMLineIndex,
  }) {
    return _sendJson(<String, dynamic>{
      'type': 'group_call.ice',
      'callId': callId,
      'targetUserId': targetUserId,
      'candidate': candidate,
      'sdpMid': ?sdpMid,
      'sdpMLineIndex': ?sdpMLineIndex,
    });
  }

  Future<void> dispose() async {
    _disposed = true;
    await disconnect();
    await _eventController.close();
    await _statusController.close();
  }
}
