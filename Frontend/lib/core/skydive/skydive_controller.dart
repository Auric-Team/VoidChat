import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:record/record.dart';

import '../../app/providers.dart';
import '../../app/router.dart';
import '../network/api_config.dart';
import 'skydive_bridge.dart';
import 'skydive_protocol.dart';
import 'skydive_safety.dart';
import 'skydive_transport.dart';

enum SkydiveConnectionStatus { disconnected, connecting, connected, error }

enum SkydiveVoicePhase { idle, listening, speaking, muted }

@immutable
class SkydiveRelayInfo {
  const SkydiveRelayInfo({
    required this.protocolVersion,
    required this.relayEnabled,
    required this.allowed,
    required this.busy,
    this.wsPath = '/ws/skydive',
    this.mode,
    this.provider,
  });

  final int protocolVersion;
  final bool relayEnabled;
  final bool allowed;
  final bool busy;
  final String wsPath;
  final String? mode;
  final String? provider;

  factory SkydiveRelayInfo.fromJson(Map<String, dynamic> json) {
    return SkydiveRelayInfo(
      protocolVersion: (json['protocolVersion'] as num?)?.toInt() ?? 1,
      relayEnabled: json['relayEnabled'] as bool? ?? false,
      allowed: json['allowed'] as bool? ?? false,
      busy: json['busy'] as bool? ?? false,
      wsPath: (json['wsPath'] as String?) ?? '/ws/skydive',
      mode: json['mode'] as String?,
      provider: json['provider'] as String?,
    );
  }
}

@immutable
class SkydiveStepTrace {
  const SkydiveStepTrace({
    required this.command,
    required this.ok,
    required this.timestampMs,
    this.note,
  });

  final String command;
  final bool ok;
  final String? note;
  final int timestampMs;
}

@immutable
class SkydiveTimelineEntry {
  const SkydiveTimelineEntry({
    required this.id,
    required this.kind,
    required this.title,
    required this.timestampMs,
    this.detail,
    this.outcome,
    this.risk,
    this.latencyMs,
    this.ok,
    this.steps = const <SkydiveStepTrace>[],
  });

  final String id;
  final String kind; // 'user' | 'command' | 'safety' | 'say' | 'error' | 'system'
  final String title;
  final String? detail;
  final String? outcome; // 'allow' | 'confirm' | 'block'
  final double? risk;
  final double? latencyMs;
  final bool? ok;
  final int timestampMs;
  final List<SkydiveStepTrace> steps;

  SkydiveTimelineEntry copyWith({
    String? title,
    String? detail,
    String? outcome,
    double? risk,
    double? latencyMs,
    bool? ok,
    List<SkydiveStepTrace>? steps,
  }) {
    return SkydiveTimelineEntry(
      id: id,
      kind: kind,
      title: title ?? this.title,
      timestampMs: timestampMs,
      detail: detail ?? this.detail,
      outcome: outcome ?? this.outcome,
      risk: risk ?? this.risk,
      latencyMs: latencyMs ?? this.latencyMs,
      ok: ok ?? this.ok,
      steps: steps ?? this.steps,
    );
  }
}

@immutable
class SkydivePendingConfirm {
  const SkydivePendingConfirm({
    required this.confirmId,
    required this.summary,
    required this.remainingSeconds,
    required this.totalSeconds,
    required this.isLocalClientGate,
    this.cmdId,
    this.risk,
    this.reason,
  });

  final String confirmId;
  final String? cmdId;
  final String summary;
  final int remainingSeconds;
  final int totalSeconds;
  final bool isLocalClientGate;
  final double? risk;
  final String? reason;

  SkydivePendingConfirm copyWith({int? remainingSeconds}) {
    return SkydivePendingConfirm(
      confirmId: confirmId,
      cmdId: cmdId,
      summary: summary,
      remainingSeconds: remainingSeconds ?? this.remainingSeconds,
      totalSeconds: totalSeconds,
      isLocalClientGate: isLocalClientGate,
      risk: risk,
      reason: reason,
    );
  }
}

@immutable
class SkydiveInAppMark {
  const SkydiveInAppMark({
    required this.id,
    required this.shape,
    required this.x,
    required this.y,
    this.w = 0,
    this.h = 0,
    this.x2 = 0,
    this.y2 = 0,
    this.r = 24,
    this.label,
    this.step,
    this.colorHex,
    this.frameWidth = 1080,
    this.frameHeight = 2400,
  });

  final String id;
  final String shape;
  final double x;
  final double y;
  final double w;
  final double h;
  final double x2;
  final double y2;
  final double r;
  final String? label;
  final int? step;
  final String? colorHex;
  final int frameWidth;
  final int frameHeight;
}

@immutable
class SkydiveHistoryItem {
  const SkydiveHistoryItem({
    required this.title,
    required this.mode,
    required this.state,
    required this.timestampMs,
    this.summary,
  });

  final String title;
  final String mode;
  final String state;
  final int timestampMs;
  final String? summary;

  Map<String, dynamic> toJson() => <String, dynamic>{
        'title': title,
        'mode': mode,
        'state': state,
        'timestampMs': timestampMs,
        if (summary != null) 'summary': summary,
      };

  factory SkydiveHistoryItem.fromJson(Map<String, dynamic> json) {
    return SkydiveHistoryItem(
      title: (json['title'] as String?) ?? '',
      mode: (json['mode'] as String?) ?? 'dry-run',
      state: (json['state'] as String?) ?? 'done',
      timestampMs: (json['timestampMs'] as num?)?.toInt() ?? 0,
      summary: json['summary'] as String?,
    );
  }
}

@immutable
class SkydiveSettings {
  const SkydiveSettings({
    this.engine = SkydiveEngineKind.openSkydiveBrain,
    this.mode = SkydiveMode.drive,
    this.brainUrl = '',
    this.wirePlatform = 'linux',
    this.driveConsent = true,
    this.confirmations = false,
    this.confirmEveryAction = false,
    this.checkSteps = false,
    this.drawEnabled = true,
    this.voiceOutEnabled = true,
    this.byokProvider = SkydiveByokProvider.gemini,
    this.byokModel = 'gemini-2.5-flash',
    this.byokApiKey = '',
    this.byokBaseUrl = '',
    this.memory = '',
  });

  static const int currentSchemaVersion = 3;
  static const String _legacyLocalBrainUrl = 'ws://127.0.0.1:8765/v1/session';

  static String get defaultBrainUrl => ApiConfig.skydiveWsUrl;

  final SkydiveEngineKind engine;
  final SkydiveMode mode;
  final String brainUrl;
  final String wirePlatform;
  final bool driveConsent;
  final bool confirmations;
  final bool confirmEveryAction;
  final bool checkSteps;
  final bool drawEnabled;
  final bool voiceOutEnabled;
  final SkydiveByokProvider byokProvider;
  final String byokModel;
  final String byokApiKey;
  final String byokBaseUrl;
  final String memory;

  /// Effective WebSocket URL, defaulting cleanly to VoidChat's live relay
  /// (`ApiConfig.skydiveWsUrl`, e.g. `ws://82.41.67.10:1111/ws/skydive`).
  String get resolvedBrainUrl {
    final trimmed = brainUrl.trim();
    if (trimmed.isEmpty || trimmed == _legacyLocalBrainUrl) {
      return ApiConfig.skydiveWsUrl;
    }
    return trimmed;
  }

  SkydiveSettings copyWith({
    SkydiveEngineKind? engine,
    SkydiveMode? mode,
    String? brainUrl,
    String? wirePlatform,
    bool? driveConsent,
    bool? confirmations,
    bool? confirmEveryAction,
    bool? checkSteps,
    bool? drawEnabled,
    bool? voiceOutEnabled,
    SkydiveByokProvider? byokProvider,
    String? byokModel,
    String? byokApiKey,
    String? byokBaseUrl,
    String? memory,
  }) {
    return SkydiveSettings(
      engine: engine ?? this.engine,
      mode: mode ?? this.mode,
      brainUrl: brainUrl ?? this.brainUrl,
      wirePlatform: wirePlatform ?? this.wirePlatform,
      driveConsent: driveConsent ?? this.driveConsent,
      confirmations: confirmations ?? this.confirmations,
      confirmEveryAction: confirmEveryAction ?? this.confirmEveryAction,
      checkSteps: checkSteps ?? this.checkSteps,
      drawEnabled: drawEnabled ?? this.drawEnabled,
      voiceOutEnabled: voiceOutEnabled ?? this.voiceOutEnabled,
      byokProvider: byokProvider ?? this.byokProvider,
      byokModel: byokModel ?? this.byokModel,
      byokApiKey: byokApiKey ?? this.byokApiKey,
      byokBaseUrl: byokBaseUrl ?? this.byokBaseUrl,
      memory: memory ?? this.memory,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'schemaVersion': currentSchemaVersion,
        'engine': engine.id,
        'mode': mode.wireValue,
        'brainUrl': brainUrl,
        'wirePlatform': wirePlatform,
        'driveConsent': driveConsent,
        'confirmations': confirmations,
        'confirmEveryAction': confirmEveryAction,
        'checkSteps': checkSteps,
        'drawEnabled': drawEnabled,
        'voiceOutEnabled': voiceOutEnabled,
        'byokProvider': byokProvider.id,
        'byokModel': byokModel,
        'byokApiKey': byokApiKey,
        'byokBaseUrl': byokBaseUrl,
        'memory': memory,
      };

  factory SkydiveSettings.fromJson(Map<String, dynamic> json) {
    final provider = SkydiveByokProvider.fromId(json['byokProvider'] as String?);
    final rawUrl = (json['brainUrl'] as String?)?.trim() ?? '';
    final schemaVersion = (json['schemaVersion'] as num?)?.toInt() ?? 1;
    final rawEngine = SkydiveEngineKind.fromId(json['engine'] as String?);
    final isLegacyDryRun = schemaVersion < 2 &&
        rawEngine == SkydiveEngineKind.demoDryRun &&
        (rawUrl.isEmpty || rawUrl == _legacyLocalBrainUrl);
    final engine =
        isLegacyDryRun ? SkydiveEngineKind.openSkydiveBrain : rawEngine;
    final mode = isLegacyDryRun
        ? SkydiveMode.drive
        : SkydiveMode.fromWire(json['mode'] as String?);
    final driveConsent =
        isLegacyDryRun ? true : (json['driveConsent'] as bool? ?? true);
    // Schema v3: default confirmations off so explicit user commands don't loop
    // on "CONFIRM ACTION: click Send" (users can re-enable in Settings).
    final confirmations = schemaVersion < 3
        ? false
        : (json['confirmations'] as bool? ?? false);
    return SkydiveSettings(
      engine: engine,
      mode: mode,
      brainUrl: rawUrl == _legacyLocalBrainUrl ? '' : rawUrl,
      wirePlatform: (json['wirePlatform'] as String?) ?? 'linux',
      driveConsent: driveConsent,
      confirmations: confirmations,
      confirmEveryAction: json['confirmEveryAction'] as bool? ?? false,
      checkSteps: json['checkSteps'] as bool? ?? false,
      drawEnabled: json['drawEnabled'] as bool? ?? true,
      voiceOutEnabled: json['voiceOutEnabled'] as bool? ?? true,
      byokProvider: provider,
      byokModel: (json['byokModel'] as String?) ?? provider.defaultModel,
      byokApiKey: (json['byokApiKey'] as String?) ?? '',
      byokBaseUrl: (json['byokBaseUrl'] as String?) ?? '',
      memory: (json['memory'] as String?) ?? '',
    );
  }
}

@immutable
class SkydiveState {
  const SkydiveState({
    this.settings = const SkydiveSettings(),
    this.nativeStatus = SkydiveNativeStatus.unsupported,
    this.relayInfo,
    this.connectionStatus = SkydiveConnectionStatus.disconnected,
    this.brainLabel = 'Idle',
    this.brainVersion,
    this.activeProvider,
    this.activeTaskId,
    this.activeTaskTitle,
    this.activeTaskState,
    this.latestAnswer,
    this.lastError,
    this.isRecordingVoice = false,
    this.isVoicePlaying = false,
    this.isLiveVoiceActive = false,
    this.isVoiceMuted = false,
    this.voicePhase = SkydiveVoicePhase.idle,
    this.hudPinned = false,
    this.pendingConfirm,
    this.timeline = const <SkydiveTimelineEntry>[],
    this.history = const <SkydiveHistoryItem>[],
    this.inAppMarks = const <SkydiveInAppMark>[],
    this.lastElements = const <SkydiveAxElement>[],
    this.lastClocks = const <SkydiveClockReportEvent>[],
  });

  final SkydiveSettings settings;
  final SkydiveNativeStatus nativeStatus;
  final SkydiveRelayInfo? relayInfo;
  final SkydiveConnectionStatus connectionStatus;
  final String brainLabel;
  final String? brainVersion;
  final String? activeProvider;
  final String? activeTaskId;
  final String? activeTaskTitle;
  final String? activeTaskState;
  final String? latestAnswer;
  final String? lastError;
  final bool isRecordingVoice;
  final bool isVoicePlaying;
  final bool isLiveVoiceActive;
  final bool isVoiceMuted;
  final SkydiveVoicePhase voicePhase;
  final bool hudPinned;
  final SkydivePendingConfirm? pendingConfirm;
  final List<SkydiveTimelineEntry> timeline;
  final List<SkydiveHistoryItem> history;
  final List<SkydiveInAppMark> inAppMarks;
  final List<SkydiveAxElement> lastElements;
  final List<SkydiveClockReportEvent> lastClocks;

  bool get isConnected => connectionStatus == SkydiveConnectionStatus.connected;
  bool get isTaskActive =>
      activeTaskState == 'active' ||
      brainLabel == 'Thinking' ||
      brainLabel == 'Working' ||
      brainLabel == 'Waiting for you';
  bool get isSessionKeepingAlive => isConnected && (isTaskActive || hudPinned);

  SkydiveState copyWith({
    SkydiveSettings? settings,
    SkydiveNativeStatus? nativeStatus,
    SkydiveRelayInfo? relayInfo,
    SkydiveConnectionStatus? connectionStatus,
    String? brainLabel,
    String? brainVersion,
    String? activeProvider,
    String? activeTaskId,
    String? activeTaskTitle,
    String? activeTaskState,
    String? latestAnswer,
    String? lastError,
    bool clearError = false,
    bool clearAnswer = false,
    bool clearConfirm = false,
    bool? isRecordingVoice,
    bool? isVoicePlaying,
    bool? isLiveVoiceActive,
    bool? isVoiceMuted,
    SkydiveVoicePhase? voicePhase,
    bool? hudPinned,
    SkydivePendingConfirm? pendingConfirm,
    List<SkydiveTimelineEntry>? timeline,
    List<SkydiveHistoryItem>? history,
    List<SkydiveInAppMark>? inAppMarks,
    List<SkydiveAxElement>? lastElements,
    List<SkydiveClockReportEvent>? lastClocks,
  }) {
    return SkydiveState(
      settings: settings ?? this.settings,
      nativeStatus: nativeStatus ?? this.nativeStatus,
      relayInfo: relayInfo ?? this.relayInfo,
      connectionStatus: connectionStatus ?? this.connectionStatus,
      brainLabel: brainLabel ?? this.brainLabel,
      brainVersion: brainVersion ?? this.brainVersion,
      activeProvider: activeProvider ?? this.activeProvider,
      activeTaskId: activeTaskId ?? this.activeTaskId,
      activeTaskTitle: activeTaskTitle ?? this.activeTaskTitle,
      activeTaskState: activeTaskState ?? this.activeTaskState,
      latestAnswer: clearAnswer ? null : (latestAnswer ?? this.latestAnswer),
      lastError: clearError ? null : (lastError ?? this.lastError),
      isRecordingVoice: isRecordingVoice ?? this.isRecordingVoice,
      isVoicePlaying: isVoicePlaying ?? this.isVoicePlaying,
      isLiveVoiceActive: isLiveVoiceActive ?? this.isLiveVoiceActive,
      isVoiceMuted: isVoiceMuted ?? this.isVoiceMuted,
      voicePhase: voicePhase ?? this.voicePhase,
      hudPinned: hudPinned ?? this.hudPinned,
      pendingConfirm:
          clearConfirm ? null : (pendingConfirm ?? this.pendingConfirm),
      timeline: timeline ?? this.timeline,
      history: history ?? this.history,
      inAppMarks: inAppMarks ?? this.inAppMarks,
      lastElements: lastElements ?? this.lastElements,
      lastClocks: lastClocks ?? this.lastClocks,
    );
  }
}

final skydiveCaptureBoundaryKeyProvider = Provider<GlobalKey>((ref) {
  return GlobalKey(debugLabel: 'skydive_capture_boundary');
});

final skydiveNativeBridgeProvider = Provider<SkydiveNativeBridge>((ref) {
  final bridge = SkydiveNativeBridge(
    captureBoundaryKey: ref.watch(skydiveCaptureBoundaryKeyProvider),
  );
  ref.onDispose(() {
    unawaited(bridge.dispose());
  });
  return bridge;
});

final skydiveTransportFactoryProvider =
    Provider<SkydiveSessionTransport Function(SkydiveEngineKind)>((ref) {
  return (engine) => switch (engine) {
        SkydiveEngineKind.openSkydiveBrain => WsProtocolV1Transport(),
        SkydiveEngineKind.standaloneByok => StandaloneByokTransport(),
        SkydiveEngineKind.demoDryRun => DryRunDemoTransport(),
      };
});

final skydiveControllerProvider =
    NotifierProvider<SkydiveController, SkydiveState>(
  SkydiveController.new,
);

class SkydiveController extends Notifier<SkydiveState> {
  static const String _settingsVaultKey = 'voidchat.skydive.settings.v1';
  static const String _historyVaultKey = 'voidchat.skydive.history.v1';

  final SkydiveClientSafetyGate _safetyGate = SkydiveClientSafetyGate();
  SkydiveSessionTransport? _transport;
  StreamSubscription<SkydiveInboundEvent>? _transportSub;
  StreamSubscription<SkydiveNativeEvent>? _nativeSub;
  Timer? _confirmTicker;
  Timer? _voiceOutQuietTimer;
  Completer<bool>? _localConfirmCompleter;

  AudioRecorder? _audioRecorder;
  StreamSubscription<Uint8List>? _audioStreamSub;
  int _frameSeq = 0;
  int _audioSeq = 0;
  int _entrySeq = 0;
  int _lastFrameW = 1080;
  int _lastFrameH = 2400;
  String? _lastFrontmostApp;
  String? _lastFrontmostPackage;
  String? _activeAssistantEntryId;
  String? _liveUserEntryId;
  String? _liveAssistantEntryId;
  DateTime? _lastFrameSentAt;
  final Set<String> _approvedTaskSignatures = <String>{};
  bool _studioForeground = false;

  /// Called by [SkydiveScreen] so native system overlays never duplicate or
  /// cover the in-app Flutter Safety Confirmation card while Studio is visible.
  void setStudioForeground(bool visible) {
    _studioForeground = visible;
    if (!ref.mounted) return;
    final bridge = ref.read(skydiveNativeBridgeProvider);
    if (visible) {
      unawaited(bridge.hideConfirmOverlay());
      if (!state.hudPinned) {
        unawaited(bridge.hideHud());
      }
    } else if (state.pendingConfirm != null &&
        state.nativeStatus.accessibilityConnected) {
      unawaited(
        bridge.showConfirmOverlay(
          confirmId: state.pendingConfirm!.confirmId,
          summary: state.pendingConfirm!.summary,
        ),
      );
    }
  }

  @override
  SkydiveState build() {
    final bridge = ref.read(skydiveNativeBridgeProvider);
    bridge.startListening();
    _nativeSub = bridge.events.listen(_onNativeEvent);

    ref.onDispose(() {
      _confirmTicker?.cancel();
      _voiceOutQuietTimer?.cancel();
      unawaited(_nativeSub?.cancel());
      unawaited(_transportSub?.cancel());
      unawaited(_audioStreamSub?.cancel());
      unawaited(_audioRecorder?.dispose());
      unawaited(_transport?.disconnect());
    });

    unawaited(_hydrate());
    return const SkydiveState();
  }

  Future<void> _hydrate() async {
    final vault = ref.read(keyVaultProvider);
    final bridge = ref.read(skydiveNativeBridgeProvider);
    final status = await bridge.getStatus();

    SkydiveSettings loadedSettings = state.settings;
    List<SkydiveHistoryItem> loadedHistory = state.history;
    try {
      final rawSettings = await vault.read(_settingsVaultKey);
      if (rawSettings != null && rawSettings.isNotEmpty) {
        final decoded = jsonDecode(rawSettings);
        if (decoded is Map<String, dynamic>) {
          loadedSettings = SkydiveSettings.fromJson(decoded);
          if ((decoded['schemaVersion'] as num?)?.toInt() !=
              SkydiveSettings.currentSchemaVersion) {
            unawaited(
              vault.write(
                _settingsVaultKey,
                jsonEncode(loadedSettings.toJson()),
              ),
            );
          }
        }
      }
    } catch (_) {}

    try {
      final rawHistory = await vault.read(_historyVaultKey);
      if (rawHistory != null && rawHistory.isNotEmpty) {
        final decoded = jsonDecode(rawHistory);
        if (decoded is List) {
          loadedHistory = decoded
              .whereType<Map<String, dynamic>>()
              .map(SkydiveHistoryItem.fromJson)
              .take(30)
              .toList(growable: false);
        }
      }
    } catch (_) {}

    if (!ref.mounted) return;
    state = state.copyWith(
      settings: loadedSettings,
      nativeStatus: status,
      history: loadedHistory,
    );
    unawaited(checkRelayStatus());
  }

  Future<SkydiveRelayInfo?> checkRelayStatus() async {
    try {
      final token = await ref.read(tokenStoreProvider).getAccessToken();
      if (token == null || token.isEmpty) return null;
      final res = await ref.read(apiClientProvider).raw.get<Map<String, dynamic>>(
        '/api/skydive/info',
      );
      final data = res.data;
      if (data == null) return null;
      final info = SkydiveRelayInfo.fromJson(data);
      if (ref.mounted) {
        state = state.copyWith(relayInfo: info);
      }
      return info;
    } catch (_) {
      return null;
    }
  }

  Future<void> refreshNativeStatus() async {
    final status = await ref.read(skydiveNativeBridgeProvider).getStatus();
    if (!ref.mounted) return;
    state = state.copyWith(nativeStatus: status);
  }

  Future<void> updateSettings(SkydiveSettings next) async {
    final prevEngine = state.settings.engine;
    final prevMode = state.settings.mode;
    final prevUrl = state.settings.brainUrl;
    final prevKey = state.settings.byokApiKey;
    final prevProvider = state.settings.byokProvider;
    final prevModel = state.settings.byokModel;
    final prevBase = state.settings.byokBaseUrl;
    state = state.copyWith(settings: next, clearError: true);

    await ref.read(keyVaultProvider).write(
          _settingsVaultKey,
          jsonEncode(next.toJson()),
        );

    if (state.isConnected) {
      if (prevEngine != next.engine ||
          prevMode != next.mode ||
          prevUrl != next.brainUrl ||
          prevKey != next.byokApiKey ||
          prevProvider != next.byokProvider ||
          prevModel != next.byokModel ||
          prevBase != next.byokBaseUrl) {
        await connect();
      } else {
        await _transport?.sendMemory(next.memory);
      }
    }
  }

  Future<void> setMode(SkydiveMode mode) async {
    var next = state.settings.copyWith(mode: mode);
    if (mode == SkydiveMode.drive && !next.driveConsent) {
      next = next.copyWith(driveConsent: true);
    }
    await updateSettings(next);
  }

  Future<void> connect() async {
    await disconnect(silent: true);
    final s = state.settings;
    state = state.copyWith(
      connectionStatus: SkydiveConnectionStatus.connecting,
      brainLabel: 'Connecting',
      clearError: true,
    );

    final bridge = ref.read(skydiveNativeBridgeProvider);
    final nativeStatus = await bridge.getStatus();
    if (!ref.mounted) return;
    state = state.copyWith(nativeStatus: nativeStatus);

    final factory = ref.read(skydiveTransportFactoryProvider);
    final transport = factory(s.engine);
    _transport = transport;
    _transportSub = transport.events.listen(_onTransportEvent);

    final token = await ref.read(tokenStoreProvider).getAccessToken();
    final targetBrainUrl = s.resolvedBrainUrl;
    final isVoidChatRelay = targetBrainUrl.contains('/ws/skydive');

    if (s.engine == SkydiveEngineKind.openSkydiveBrain && isVoidChatRelay) {
      final info = await checkRelayStatus();
      if (!ref.mounted) return;
      if (info != null) {
        if (!info.relayEnabled) {
          state = state.copyWith(
            connectionStatus: SkydiveConnectionStatus.error,
            brainLabel: 'Unavailable',
            lastError:
                'Skydive relay is not enabled on the server. Switch to Direct Model (BYOK) or Dry-Run.',
          );
          return;
        }
        if (!info.allowed) {
          state = state.copyWith(
            connectionStatus: SkydiveConnectionStatus.error,
            brainLabel: 'Restricted',
            lastError: 'This account is not allowed to use the Skydive relay.',
          );
          return;
        }
        if (info.busy) {
          state = state.copyWith(
            connectionStatus: SkydiveConnectionStatus.error,
            brainLabel: 'Busy',
            lastError: 'Skydive Brain is busy with another active session.',
          );
          return;
        }
      }
    }

    try {
      await transport.connect(
        SkydiveSessionConfig(
          engine: s.engine,
          mode: s.mode,
          brainUrl: targetBrainUrl,
          wirePlatform: s.wirePlatform,
          displayWidth: _lastFrameW,
          displayHeight: _lastFrameH,
          driveConsent: s.driveConsent,
          confirmations: s.confirmations,
          confirmEveryAction: s.confirmEveryAction,
          checkSteps: s.checkSteps,
          drawEnabled: s.drawEnabled,
          voiceOutEnabled: s.voiceOutEnabled,
          byokProvider: s.byokProvider,
          byokModel: s.byokModel,
          byokApiKey: s.byokApiKey,
          byokBaseUrl: s.byokBaseUrl,
          memory: s.memory,
          authToken: token,
        ),
      );
      if (!ref.mounted) return;
      state = state.copyWith(
        connectionStatus: SkydiveConnectionStatus.connected,
        clearError: true,
      );
      if (state.hudPinned && nativeStatus.accessibilityConnected) {
        await bridge.showHud(
          status: 'Skydive',
          detail: 'Ready (${s.mode.label})',
          active: false,
        );
      }
    } catch (err) {
      await disconnect(silent: true);
      if (!ref.mounted) return;
      state = state.copyWith(
        connectionStatus: SkydiveConnectionStatus.error,
        brainLabel: 'Unreachable',
        lastError: '$err',
      );
    }
  }

  Future<void> disconnect({bool silent = false}) async {
    _confirmTicker?.cancel();
    _localConfirmCompleter?.complete(false);
    _localConfirmCompleter = null;
    _approvedTaskSignatures.clear();

    await stopVoiceInput(sendEnd: false);
    await _transportSub?.cancel();
    _transportSub = null;
    await _transport?.disconnect();
    _transport = null;

    final bridge = ref.read(skydiveNativeBridgeProvider);
    await bridge.setDrivingMode(false);
    await bridge.setVoiceSessionActive(false);
    await bridge.hideConfirmOverlay();
    await bridge.stopForegroundKeepAlive();
    await bridge.stopVoiceOut();
    if (!state.hudPinned) {
      await bridge.hideHud();
    }

    if (!silent && ref.mounted) {
      _liveUserEntryId = null;
      _liveAssistantEntryId = null;
      state = state.copyWith(
        connectionStatus: SkydiveConnectionStatus.disconnected,
        brainLabel: 'Idle',
        isLiveVoiceActive: false,
        isVoiceMuted: false,
        isVoicePlaying: false,
        voicePhase: SkydiveVoicePhase.idle,
        clearConfirm: true,
        inAppMarks: const <SkydiveInAppMark>[],
      );
    }
  }

  Future<void> toggleHudPinned() async {
    final next = !state.hudPinned;
    state = state.copyWith(hudPinned: next);
    final bridge = ref.read(skydiveNativeBridgeProvider);
    if (next) {
      await bridge.showHud(
        status: 'Skydive',
        detail: state.brainLabel,
        active: state.isTaskActive,
      );
    } else if (!state.isTaskActive) {
      await bridge.hideHud();
    }
  }

  Future<void> sendPrompt(String rawPrompt, {bool replay = false}) async {
    final prompt = rawPrompt.trim();
    if (prompt.isEmpty) return;

    if (!state.isConnected) {
      await connect();
      if (!state.isConnected) return;
    }

    _safetyGate.resetTask();
    _approvedTaskSignatures.clear();
    _activeAssistantEntryId = null;
    _appendTimeline(
      SkydiveTimelineEntry(
        id: 'u_${++_entrySeq}',
        kind: 'user',
        title: prompt,
        detail: replay ? 'Replayed from history' : state.settings.mode.label,
        timestampMs: DateTime.now().millisecondsSinceEpoch,
      ),
    );

    final bridge = ref.read(skydiveNativeBridgeProvider);
    if (state.settings.mode == SkydiveMode.drive &&
        state.nativeStatus.accessibilityConnected) {
      await bridge.setDrivingMode(true);
      await bridge.startForegroundKeepAlive(
        status: 'Working',
        task: prompt,
        voiceActive: state.isRecordingVoice,
      );
      await bridge.showHud(
        status: 'Working',
        detail: prompt,
        active: true,
      );
    }

    // Capture a fresh screen frame right before sending the prompt so the Brain/VLM
    // always sees current state (blocked on /auth/recovery or /auth/login!).
    await captureAndSendFrame();
    await _transport?.sendText(prompt, replay: replay);
  }

  Future<bool> captureAndSendFrame() async {
    if (!state.isConnected) return false;
    final route = _currentVoidChatRoute();
    if (route != null &&
        (route.startsWith('/auth/recovery') || route.startsWith('/auth/login'))) {
      _appendTimeline(
        SkydiveTimelineEntry(
          id: 'priv_${++_entrySeq}',
          kind: 'system',
          title: 'Screen capture paused on protected auth screen',
          timestampMs: DateTime.now().millisecondsSinceEpoch,
        ),
      );
      return false;
    }

    final bridge = ref.read(skydiveNativeBridgeProvider);
    final includeSom =
        state.settings.engine == SkydiveEngineKind.standaloneByok ||
            state.settings.engine == SkydiveEngineKind.openSkydiveBrain;
    final cap = await bridge.captureScreen(includeSomBadges: includeSom);
    if (!ref.mounted) return false;

    _lastFrontmostApp = cap.frontmostApp;
    _lastFrontmostPackage = cap.frontmostPackage;
    if (cap.width > 0 && cap.height > 0) {
      _lastFrameW = cap.width;
      _lastFrameH = cap.height;
    }
    if (cap.elements.isNotEmpty) {
      state = state.copyWith(lastElements: cap.elements);
    }

    if (cap.ok && cap.jpegBytes != null && cap.jpegBytes!.isNotEmpty) {
      _lastFrameSentAt = DateTime.now();
      final seq = ++_frameSeq;
      await _transport?.sendScreenFrame(
        jpegBytes: cap.jpegBytes!,
        seq: seq,
        width: cap.width,
        height: cap.height,
        elements: cap.elements,
        frontmostApp: cap.frontmostApp,
      );
      return true;
    }

    // FLAG_SECURE graceful fallback: still share AX element snapshot without pixels.
    if (cap.secureBlocked && cap.elements.isNotEmpty) {
      await _transport?.sendAxResult(
        queryId: 'secure_${++_frameSeq}',
        elements: cap.elements,
        frameWidth: _lastFrameW,
        frameHeight: _lastFrameH,
        app: cap.frontmostApp,
      );
    }
    return false;
  }

  Future<void> toggleLiveVoice() async {
    if (state.isLiveVoiceActive) {
      await stopVoiceInput(sendEnd: false);
      await _transport?.sendLiveToggle(false);
      final bridge = ref.read(skydiveNativeBridgeProvider);
      await bridge.setVoiceSessionActive(false);
      await bridge.flushVoiceOut();
      if (!state.isTaskActive) {
        await bridge.stopForegroundKeepAlive();
      }
      _liveUserEntryId = null;
      _liveAssistantEntryId = null;
      if (ref.mounted) {
        state = state.copyWith(
          isLiveVoiceActive: false,
          isVoiceMuted: false,
          isVoicePlaying: false,
          voicePhase: SkydiveVoicePhase.idle,
          brainLabel: state.isConnected ? 'Ready' : 'Idle',
        );
      }
      return;
    }

    final inCall = ref.read(callControllerProvider).isActive ||
        ref.read(groupCallControllerProvider).isActive;
    if (inCall) {
      state = state.copyWith(
        lastError: 'Live voice is unavailable while on a VoidChat call.',
      );
      return;
    }

    if (!state.isConnected) {
      await connect();
      if (!state.isConnected) return;
    }

    final bridge = ref.read(skydiveNativeBridgeProvider);
    await bridge.setVoiceSessionActive(true);
    await _transport?.sendLiveToggle(true);
    if (ref.mounted) {
      state = state.copyWith(
        isLiveVoiceActive: true,
        isVoiceMuted: false,
        voicePhase: SkydiveVoicePhase.listening,
      );
    }
    await startVoiceInput();
    if (ref.mounted && !state.isRecordingVoice) {
      await _transport?.sendLiveToggle(false);
      await bridge.setVoiceSessionActive(false);
      state = state.copyWith(
        isLiveVoiceActive: false,
        isVoiceMuted: false,
        voicePhase: SkydiveVoicePhase.idle,
      );
      return;
    }
    if (state.nativeStatus.accessibilityConnected) {
      unawaited(
        bridge.startForegroundKeepAlive(
          status: 'Live Voice',
          task: 'Listening...',
          voiceActive: true,
        ),
      );
    }
  }

  void toggleVoiceMute() {
    if (!state.isLiveVoiceActive) return;
    final nextMuted = !state.isVoiceMuted;
    state = state.copyWith(
      isVoiceMuted: nextMuted,
      voicePhase: nextMuted
          ? SkydiveVoicePhase.muted
          : (state.isVoicePlaying
              ? SkydiveVoicePhase.speaking
              : SkydiveVoicePhase.listening),
    );
  }

  Future<void> startVoiceInput() async {
    if (state.isRecordingVoice) return;

    // Hard interlock against active WebRTC 1:1 or Group calls.
    final inCall = ref.read(callControllerProvider).isActive ||
        ref.read(groupCallControllerProvider).isActive;
    if (inCall) {
      state = state.copyWith(
        lastError: 'Voice input is unavailable while on a VoidChat call.',
      );
      return;
    }

    if (!state.isConnected) {
      await connect();
      if (!state.isConnected) return;
    }

    final bridge = ref.read(skydiveNativeBridgeProvider);
    // Barge-in: flush any playing agent voice before listening.
    await bridge.flushVoiceOut();

    try {
      _audioRecorder ??= AudioRecorder();
      final hasPerm = await _audioRecorder!.hasPermission();
      if (!hasPerm) {
        state = state.copyWith(
          lastError: 'Microphone permission is required for voice commands.',
        );
        return;
      }

      // Send a fresh frame before voice so Brain has visual context.
      unawaited(captureAndSendFrame());

      final stream = await _audioRecorder!.startStream(
        const RecordConfig(
          encoder: AudioEncoder.pcm16bits,
          sampleRate: SkydiveProtocol.audioSampleRateHz,
          numChannels: 1,
          echoCancel: true,
          noiseSuppress: true,
          autoGain: true,
        ),
      );

      state = state.copyWith(
        isRecordingVoice: true,
        isVoiceMuted: false,
        voicePhase: SkydiveVoicePhase.listening,
        brainLabel: 'Listening',
        clearError: true,
      );

      _audioStreamSub = stream.listen(
        (Uint8List chunk) {
          if (!state.isRecordingVoice || state.isVoiceMuted) return;
          // In live duplex voice mode, hardware AEC runs so stream continuously
          // for natural barge-in; non-live voice stays half-duplex.
          if (!state.isLiveVoiceActive && state.isVoicePlaying) return;
          unawaited(_transport?.sendAudioChunk(chunk, ++_audioSeq));
        },
        onError: (_) {
          unawaited(stopVoiceInput(sendEnd: false));
        },
      );
    } catch (err) {
      state = state.copyWith(
        isRecordingVoice: false,
        voicePhase: SkydiveVoicePhase.idle,
        lastError: 'Could not start microphone: $err',
      );
    }
  }

  Future<void> stopVoiceInput({bool sendEnd = true}) async {
    if (!state.isRecordingVoice && _audioStreamSub == null) return;
    await _audioStreamSub?.cancel();
    _audioStreamSub = null;
    try {
      await _audioRecorder?.stop();
    } catch (_) {}
    if (ref.mounted) {
      state = state.copyWith(
        isRecordingVoice: false,
        voicePhase: state.isVoicePlaying
            ? SkydiveVoicePhase.speaking
            : SkydiveVoicePhase.idle,
      );
    }
    if (sendEnd && state.isConnected) {
      await _transport?.sendAudioEnd();
    }
  }

  Future<void> emergencyStop({String source = 'user'}) async {
    _confirmTicker?.cancel();
    _localConfirmCompleter?.complete(false);
    _localConfirmCompleter = null;
    _approvedTaskSignatures.clear();
    _liveUserEntryId = null;
    _liveAssistantEntryId = null;

    await stopVoiceInput(sendEnd: false);
    if (state.isLiveVoiceActive) {
      await _transport?.sendLiveToggle(false);
    }
    await _transport?.sendInputNack(scope: 'escape');

    final bridge = ref.read(skydiveNativeBridgeProvider);
    await bridge.setDrivingMode(false);
    await bridge.setVoiceSessionActive(false);
    await bridge.clearDrawings();
    await bridge.hideConfirmOverlay();
    await bridge.stopForegroundKeepAlive();
    await bridge.flushVoiceOut();
    if (!state.hudPinned) {
      await bridge.hideHud();
    } else {
      await bridge.showHud(status: 'Stopped', detail: 'Ready', active: false);
    }

    if (!ref.mounted) return;
    state = state.copyWith(
      brainLabel: 'Paused',
      activeTaskState: 'stopped',
      isLiveVoiceActive: false,
      isVoiceMuted: false,
      isVoicePlaying: false,
      voicePhase: SkydiveVoicePhase.idle,
      clearConfirm: true,
      inAppMarks: const <SkydiveInAppMark>[],
    );
    _appendTimeline(
      SkydiveTimelineEntry(
        id: 'stop_${++_entrySeq}',
        kind: 'system',
        title: 'Emergency stop triggered ($source)',
        timestampMs: DateTime.now().millisecondsSinceEpoch,
      ),
    );
  }

  Future<void> replyToConfirm(bool approved) async {
    final pending = state.pendingConfirm;
    if (pending == null) return;
    _confirmTicker?.cancel();
    await ref.read(skydiveNativeBridgeProvider).hideConfirmOverlay();

    state = state.copyWith(clearConfirm: true);
    if (pending.isLocalClientGate) {
      if (_localConfirmCompleter != null && !_localConfirmCompleter!.isCompleted) {
        _localConfirmCompleter!.complete(approved);
      }
    } else {
      await _transport?.sendConfirmReply(
        confirmId: pending.confirmId,
        approved: approved,
      );
    }

    _appendTimeline(
      SkydiveTimelineEntry(
        id: 'cfm_${++_entrySeq}',
        kind: 'safety',
        title: approved ? 'Approved: ${pending.summary}' : 'Denied: ${pending.summary}',
        outcome: approved ? 'allow' : 'block',
        timestampMs: DateTime.now().millisecondsSinceEpoch,
      ),
    );
  }

  void clearInAppMarks() {
    state = state.copyWith(inAppMarks: const <SkydiveInAppMark>[]);
    unawaited(ref.read(skydiveNativeBridgeProvider).clearDrawings());
  }

  void clearTimeline() {
    _activeAssistantEntryId = null;
    _liveUserEntryId = null;
    _liveAssistantEntryId = null;
    if (state.isConnected) {
      unawaited(_transport?.sendMemoryClear());
    }
    state = state.copyWith(
      timeline: const <SkydiveTimelineEntry>[],
      clearAnswer: true,
      clearError: true,
    );
  }

  Future<void> clearHistory() async {
    state = state.copyWith(history: const <SkydiveHistoryItem>[]);
    await ref.read(keyVaultProvider).delete(_historyVaultKey);
  }

  // --- Event Handlers ---

  void _onNativeEvent(SkydiveNativeEvent ev) {
    if (!ref.mounted) return;
    switch (ev.event) {
      case 'service_state':
        unawaited(refreshNativeStatus());
      case 'emergency_stop':
        unawaited(emergencyStop(source: ev.source ?? 'native'));
      case 'confirm_reply':
        if (ev.confirmId != null &&
            state.pendingConfirm?.confirmId == ev.confirmId) {
          unawaited(replyToConfirm(ev.approved == true));
        }
    }
  }

  void _onTransportEvent(SkydiveInboundEvent event) {
    if (!ref.mounted) return;
    switch (event) {
      case SkydiveSessionCreatedEvent():
        state = state.copyWith(
          connectionStatus: SkydiveConnectionStatus.connected,
          brainVersion: event.brain,
          activeProvider: event.provider,
          brainLabel: 'Ready',
          clearError: true,
        );

      case SkydiveLabelUpdatedEvent():
        state = state.copyWith(brainLabel: event.label);
        if ((state.isTaskActive || state.hudPinned) &&
            (!_studioForeground || state.hudPinned) &&
            state.settings.mode == SkydiveMode.drive) {
          unawaited(
            ref.read(skydiveNativeBridgeProvider).showHud(
                  status: event.label,
                  detail: event.detail ??
                      state.activeTaskTitle ??
                      state.settings.mode.label,
                  active: event.label == 'Thinking' || event.label == 'Working',
                ),
          );
        }

      case SkydiveTaskUpdatedEvent():
        final doneOrStopped = event.state == 'done' || event.state == 'stopped';
        state = state.copyWith(
          activeTaskId: event.taskId,
          activeTaskTitle: event.title,
          activeTaskState: event.state,
        );
        if (doneOrStopped) {
          unawaited(_finishTaskCleanup(event));
        }

      case SkydiveSafetyEvent():
        if (!event.started && event.outcome != 'allow') {
          _recordStepTrace(
            SkydiveStepTrace(
              command: 'safety:${event.outcome ?? "check"}',
              ok: event.outcome != 'block',
              note: event.reason,
              timestampMs: DateTime.now().millisecondsSinceEpoch,
            ),
          );
        }

      case SkydiveConfirmRequestEvent():
        _startConfirmPrompt(
          confirmId: event.confirmId,
          cmdId: event.cmdId,
          summary: event.summary,
          countdownSeconds: event.countdownSeconds.round().clamp(5, 120),
          isLocalClientGate: false,
        );

      case SkydiveInkDrawEvent():
        _handleInkDraw(event);

      case SkydiveCommandsEvent():
        unawaited(_executeWireCommands(event));

      case SkydiveSayEvent():
        if (event.text.trim().isNotEmpty) {
          final text = event.text.trim();
          state = state.copyWith(latestAnswer: text);
          _upsertAssistantMessage(text: text);
        }

      case SkydiveClockReportEvent():
        final nextClocks = <SkydiveClockReportEvent>[
          event,
          ...state.lastClocks,
        ].take(20).toList(growable: false);
        state = state.copyWith(lastClocks: nextClocks);

      case SkydiveErrorEvent():
        state = state.copyWith(lastError: event.message);
        _appendTimeline(
          SkydiveTimelineEntry(
            id: 'err_${++_entrySeq}',
            kind: 'error',
            title: event.message,
            detail: event.code,
            timestampMs: DateTime.now().millisecondsSinceEpoch,
          ),
        );

      case SkydiveAxQueryEvent():
        unawaited(_replyAxQuery(event.queryId));

      case SkydiveVoiceOutEvent():
        if (state.settings.voiceOutEnabled) {
          state = state.copyWith(
            isVoicePlaying: true,
            voicePhase: state.isVoiceMuted
                ? SkydiveVoicePhase.muted
                : SkydiveVoicePhase.speaking,
          );
          _voiceOutQuietTimer?.cancel();
          _voiceOutQuietTimer = Timer(const Duration(milliseconds: 600), () {
            if (!ref.mounted) return;
            state = state.copyWith(
              isVoicePlaying: false,
              voicePhase: state.isVoiceMuted
                  ? SkydiveVoicePhase.muted
                  : (state.isLiveVoiceActive
                      ? SkydiveVoicePhase.listening
                      : SkydiveVoicePhase.idle),
            );
          });
          unawaited(
            ref
                .read(skydiveNativeBridgeProvider)
                .playVoiceOutPcm16(event.pcmBytes),
          );
        }

      case SkydiveLiveTranscriptEvent():
        final txt = event.text.trim();
        if (txt.isNotEmpty) {
          _upsertLiveTranscript(
            role: event.role,
            text: txt,
            isFinal: event.isFinal,
          );
        }

      case SkydiveLiveStateEvent():
        if (event.error != null && event.error!.isNotEmpty) {
          state = state.copyWith(lastError: event.error);
        }

      case SkydiveLiveActivityEvent():
        if (event.interrupted) {
          _handleLiveInterrupted();
        }

      case SkydiveLiveInterruptedEvent():
        _handleLiveInterrupted();
    }
  }

  void _handleLiveInterrupted() {
    _voiceOutQuietTimer?.cancel();
    unawaited(ref.read(skydiveNativeBridgeProvider).flushAudio());
    _liveAssistantEntryId = null;
    if (ref.mounted) {
      state = state.copyWith(
        isVoicePlaying: false,
        voicePhase: state.isVoiceMuted
            ? SkydiveVoicePhase.muted
            : (state.isLiveVoiceActive
                ? SkydiveVoicePhase.listening
                : SkydiveVoicePhase.idle),
      );
    }
  }

  void _upsertLiveTranscript({
    required String role,
    required String text,
    required bool isFinal,
  }) {
    final isUser = role == 'user';
    final existingId = isUser ? _liveUserEntryId : _liveAssistantEntryId;
    if (existingId != null) {
      final idx = state.timeline.indexWhere((e) => e.id == existingId);
      if (idx >= 0) {
        final next = List<SkydiveTimelineEntry>.of(state.timeline);
        next[idx] = state.timeline[idx].copyWith(title: text);
        state = state.copyWith(
          timeline: next,
          latestAnswer: isUser ? null : text,
        );
        if (isFinal) {
          if (isUser) {
            _liveUserEntryId = null;
          } else {
            _liveAssistantEntryId = null;
          }
        }
        return;
      }
    }

    final id = 'tr_${++_entrySeq}';
    if (!isFinal) {
      if (isUser) {
        _liveUserEntryId = id;
      } else {
        _liveAssistantEntryId = id;
      }
    }
    if (!isUser) {
      state = state.copyWith(latestAnswer: text);
    }
    _appendTimeline(
      SkydiveTimelineEntry(
        id: id,
        kind: isUser ? 'user' : 'say',
        title: text,
        detail: 'Live voice',
        timestampMs: DateTime.now().millisecondsSinceEpoch,
      ),
    );
  }

  Future<void> _finishTaskCleanup(SkydiveTaskUpdatedEvent ev) async {
    final bridge = ref.read(skydiveNativeBridgeProvider);
    await bridge.setDrivingMode(false);
    await bridge.stopForegroundKeepAlive();
    if (!state.hudPinned) {
      await bridge.hideHud();
    } else {
      await bridge.showHud(
        status: 'Skydive',
        detail: ev.state == 'done' ? 'Done' : 'Stopped',
        active: false,
      );
    }

    if (ev.origin == 'user' && ev.title.trim().isNotEmpty) {
      final item = SkydiveHistoryItem(
        title: ev.title.trim(),
        mode: state.settings.mode.wireValue,
        state: ev.state,
        timestampMs: DateTime.now().millisecondsSinceEpoch,
        summary: state.latestAnswer,
      );
      final updated = <SkydiveHistoryItem>[item, ...state.history]
          .take(30)
          .toList(growable: false);
      if (ref.mounted) {
        state = state.copyWith(history: updated);
      }
      await ref.read(keyVaultProvider).write(
            _historyVaultKey,
            jsonEncode(updated.map((e) => e.toJson()).toList()),
          );
    }
  }

  Future<void> _replyAxQuery(String queryId) async {
    final now = DateTime.now();
    final route = _currentVoidChatRoute();
    final isAuthRoute = route != null &&
        (route.startsWith('/auth/recovery') || route.startsWith('/auth/login'));
    final canCaptureFrame = !isAuthRoute &&
        (_lastFrameSentAt == null ||
            now.difference(_lastFrameSentAt!) >=
                const Duration(milliseconds: 700));

    final bridge = ref.read(skydiveNativeBridgeProvider);
    List<SkydiveAxElement> elements;
    String? app;

    if (canCaptureFrame) {
      final cap = await bridge.captureScreen(includeSomBadges: true);
      if (!ref.mounted) return;
      if (cap.width > 0 && cap.height > 0) {
        _lastFrameW = cap.width;
        _lastFrameH = cap.height;
      }
      if (cap.frontmostApp != null && cap.frontmostApp!.isNotEmpty) {
        _lastFrontmostApp = cap.frontmostApp;
      }
      if (cap.frontmostPackage != null && cap.frontmostPackage!.isNotEmpty) {
        _lastFrontmostPackage = cap.frontmostPackage;
      }
      elements = cap.elements;
      app = cap.frontmostApp ?? _lastFrontmostApp;
      if (elements.isNotEmpty) {
        state = state.copyWith(lastElements: elements);
      }
      if (cap.ok && cap.jpegBytes != null && cap.jpegBytes!.isNotEmpty) {
        _lastFrameSentAt = DateTime.now();
        await _transport?.sendScreenFrame(
          jpegBytes: cap.jpegBytes!,
          seq: ++_frameSeq,
          width: cap.width,
          height: cap.height,
          elements: elements,
          frontmostApp: app,
        );
      }
    } else {
      final snapshot = await bridge.getAxSnapshot();
      if (!ref.mounted) return;
      if (snapshot.frameWidth > 0 && snapshot.frameHeight > 0) {
        _lastFrameW = snapshot.frameWidth;
        _lastFrameH = snapshot.frameHeight;
      }
      if (snapshot.frontmostApp != null && snapshot.frontmostApp!.isNotEmpty) {
        _lastFrontmostApp = snapshot.frontmostApp;
      }
      if (snapshot.frontmostPackage != null &&
          snapshot.frontmostPackage!.isNotEmpty) {
        _lastFrontmostPackage = snapshot.frontmostPackage;
      }
      elements = snapshot.elements;
      app = snapshot.frontmostApp ?? _lastFrontmostApp;
      if (elements.isNotEmpty) {
        state = state.copyWith(lastElements: elements);
      }
    }

    await _transport?.sendAxResult(
      queryId: queryId,
      elements: elements,
      frameWidth: _lastFrameW,
      frameHeight: _lastFrameH,
      app: app,
    );
  }

  Future<void> _executeWireCommands(SkydiveCommandsEvent event) async {
    final results = <Map<String, dynamic>>[];
    final bridge = ref.read(skydiveNativeBridgeProvider);
    final mode = state.settings.mode;

    for (final wireCmd in event.commands) {
      final parsed = ParsedSkydiveCommand.parse(
        wireCmd.line,
        fallbackElementN: wireCmd.elementN,
      );

      // 1. Drawing commands (allowed in all modes including Guide).
      if (parsed.isDrawVerb) {
        _handleDrawCommand(parsed);
        results.add(<String, dynamic>{
          'cmd_id': wireCmd.cmdId,
          'ok': true,
          'at': SkydiveProtocol.nowSeconds(),
          'observed': const <String, dynamic>{'via': 'overlay'},
        });
        continue;
      }

      // 2. Non-input wait/say/done.
      if (parsed.verb == 'wait') {
        await Future<void>.delayed(
          Duration(milliseconds: parsed.durationMs ?? 800),
        );
        results.add(<String, dynamic>{
          'cmd_id': wireCmd.cmdId,
          'ok': true,
          'at': SkydiveProtocol.nowSeconds(),
          'observed': const <String, dynamic>{'via': 'noop'},
        });
        continue;
      }

      // 3. Deterministic client-side safety gate (cannot be bypassed by prompt injection).
      final targetEl = parsed.elementN != null
          ? state.lastElements
              .where((e) => e.n == parsed.elementN)
              .firstOrNull
          : null;
      final targetLabel = targetEl?.displayText ?? parsed.text;
      final verdict = _safetyGate.evaluate(
        command: parsed,
        mode: mode,
        confirmationsEnabled: state.settings.confirmations,
        confirmEveryAction: state.settings.confirmEveryAction,
        targetElementLabel: targetLabel,
        frontmostApp: _lastFrontmostApp,
        frontmostPackage: _lastFrontmostPackage,
        currentVoidChatRoute: _currentVoidChatRoute(),
      );

      if (verdict.kind == SkydiveSafetyVerdictKind.block) {
        _recordStepTrace(
          SkydiveStepTrace(
            command: wireCmd.line,
            ok: false,
            note: verdict.reason,
            timestampMs: DateTime.now().millisecondsSinceEpoch,
          ),
        );
        results.add(<String, dynamic>{
          'cmd_id': wireCmd.cmdId,
          'ok': false,
          'at': SkydiveProtocol.nowSeconds(),
          'error': 'bad_command',
        });
        continue;
      }

      if (verdict.kind == SkydiveSafetyVerdictKind.confirm) {
        final approvalKey =
            '${parsed.verb}|${(targetLabel ?? wireCmd.line).trim().toLowerCase()}';
        final alreadyApproved = _approvedTaskSignatures.contains(approvalKey) ||
            (!state.settings.confirmEveryAction &&
                _approvedTaskSignatures.contains('__task_approved__'));
        if (!alreadyApproved) {
          final approved = await _awaitLocalConfirm(
            cmdId: wireCmd.cmdId,
            summary: targetLabel != null && targetLabel.isNotEmpty
                ? '${parsed.verb} "$targetLabel"'
                : wireCmd.line,
            risk: verdict.risk,
            reason: verdict.reason,
          );
          if (!approved) {
            results.add(<String, dynamic>{
              'cmd_id': wireCmd.cmdId,
              'ok': false,
              'at': SkydiveProtocol.nowSeconds(),
              'error': 'element_disabled',
            });
            continue;
          }
          _approvedTaskSignatures.add(approvalKey);
          if (!state.settings.confirmEveryAction) {
            _approvedTaskSignatures.add('__task_approved__');
          }
        }
      }

      // 4. Dry-run: report planned command without touching real input.
      if (mode == SkydiveMode.dryRun) {
        _recordStepTrace(
          SkydiveStepTrace(
            command: wireCmd.line,
            ok: true,
            note: 'Dry-run preview',
            timestampMs: DateTime.now().millisecondsSinceEpoch,
          ),
        );
        results.add(<String, dynamic>{
          'cmd_id': wireCmd.cmdId,
          'ok': true,
          'at': SkydiveProtocol.nowSeconds(),
          'observed': <String, dynamic>{
            'via': 'dry-run',
            'planned': <String>[wireCmd.line],
          },
        });
        continue;
      }

      // 5. Real Drive execution (in-app VoidChat fast-path OR system-wide Android Accessibility).
      final execRes = await _dispatchDriveAction(parsed, bridge);
      final ok = execRes['ok'] == true;
      _recordStepTrace(
        SkydiveStepTrace(
          command: wireCmd.line,
          ok: ok,
          note: ok
              ? (execRes['launched'] != null
                  ? 'Opened ${execRes['launched']}'
                  : 'Done')
              : (execRes['detail'] ?? execRes['error'] ?? 'Action failed')
                  .toString(),
          timestampMs: DateTime.now().millisecondsSinceEpoch,
        ),
      );
      results.add(<String, dynamic>{
        'cmd_id': wireCmd.cmdId,
        'ok': ok,
        'at': SkydiveProtocol.nowSeconds(),
        if (!ok) 'error': (execRes['error'] as String?) ?? 'bad_command',
        if (ok)
          'observed': <String, dynamic>{
            'via': (execRes['via'] as String?) ?? 'hid-events',
          },
      });
    }

    // After executing commands in Drive mode, capture a fresh frame so the next
    // Brain/VLM turn sees the updated screen!
    if (mode == SkydiveMode.drive && state.isConnected) {
      await Future<void>.delayed(const Duration(milliseconds: 450));
      await captureAndSendFrame();
    }

    await _transport?.sendCommandResults(results);
  }

  Future<Map<String, dynamic>> _dispatchDriveAction(
    ParsedSkydiveCommand parsed,
    SkydiveNativeBridge bridge,
  ) async {
    // Clean in-app VoidChat navigation (works on both Android & iOS!).
    if (parsed.verb == 'open' && parsed.app != null) {
      final target = parsed.app!.trim().toLowerCase();
      final inAppRoute = switch (target) {
        'chats' || 'voidchat chats' || 'messages' => '/chats',
        'feed' || 'stories' => '/feed',
        'camera' => '/camera',
        'profile' => '/profile',
        'calls' || 'call history' => '/calls/history',
        'new chat' => '/new-chat',
        _ => null,
      };
      if (inAppRoute != null &&
          (!state.nativeStatus.accessibilityConnected ||
              _lastFrontmostPackage == state.nativeStatus.packageName ||
              target.startsWith('voidchat') ||
              target == 'chats' ||
              target == 'feed' ||
              target == 'profile' ||
              target == 'call history' ||
              target == 'new chat')) {
        try {
          ref.read(routerProvider).go(inAppRoute);
          return <String, dynamic>{
            'ok': true,
            'via': 'ax-press',
            'launched': 'VoidChat ($target)',
          };
        } catch (_) {}
      }
    }

    // System-wide Android Accessibility execution!
    final payload = <String, dynamic>{
      'action': parsed.verb,
      'frameWidth': _lastFrameW,
      'frameHeight': _lastFrameH,
      if (parsed.elementN != null) 'element': parsed.elementN,
      if (parsed.x != null) 'x': parsed.x,
      if (parsed.y != null) 'y': parsed.y,
      if (parsed.x2 != null) 'x2': parsed.x2,
      if (parsed.y2 != null) 'y2': parsed.y2,
      if (parsed.dx != null) 'dx': parsed.dx,
      if (parsed.dy != null) 'dy': parsed.dy,
      if (parsed.text != null) 'text': parsed.text,
      if (parsed.verb == 'open_url' && parsed.text != null) 'url': parsed.text,
      if (parsed.verb == 'type' && parsed.submit) 'submit': true,
      if (parsed.key != null) 'key': parsed.key,
      if (parsed.app != null) 'app': parsed.app,
    };
    return bridge.executeNativeAction(payload);
  }

  Future<bool> _awaitLocalConfirm({
    required String cmdId,
    required String summary,
    required double risk,
    required String reason,
  }) async {
    const timeoutSeconds = 15;
    final confirmId = 'local_${++_entrySeq}';
    _localConfirmCompleter = Completer<bool>();
    _startConfirmPrompt(
      confirmId: confirmId,
      cmdId: cmdId,
      summary: summary,
      countdownSeconds: timeoutSeconds,
      isLocalClientGate: true,
      risk: risk,
      reason: reason,
    );
    final approved = await _localConfirmCompleter!.future.timeout(
      const Duration(seconds: timeoutSeconds),
      onTimeout: () => false,
    );
    _localConfirmCompleter = null;
    if (ref.mounted && state.pendingConfirm?.confirmId == confirmId) {
      state = state.copyWith(clearConfirm: true);
    }
    await ref.read(skydiveNativeBridgeProvider).hideConfirmOverlay();
    return approved;
  }

  void _startConfirmPrompt({
    required String confirmId,
    required String summary,
    required int countdownSeconds,
    required bool isLocalClientGate,
    String? cmdId,
    double? risk,
    String? reason,
  }) {
    _confirmTicker?.cancel();
    state = state.copyWith(
      brainLabel: 'Waiting for you',
      pendingConfirm: SkydivePendingConfirm(
        confirmId: confirmId,
        cmdId: cmdId,
        summary: summary,
        remainingSeconds: countdownSeconds,
        totalSeconds: countdownSeconds,
        isLocalClientGate: isLocalClientGate,
        risk: risk,
        reason: reason,
      ),
    );

    if (state.nativeStatus.accessibilityConnected && !_studioForeground) {
      unawaited(
        ref.read(skydiveNativeBridgeProvider).showConfirmOverlay(
              confirmId: confirmId,
              summary: summary,
            ),
      );
    }

    _confirmTicker = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (!ref.mounted) {
        timer.cancel();
        return;
      }
      final current = state.pendingConfirm;
      if (current == null || current.confirmId != confirmId) {
        timer.cancel();
        return;
      }
      final next = current.remainingSeconds - 1;
      if (next <= 0) {
        timer.cancel();
        unawaited(replyToConfirm(false));
      } else {
        state = state.copyWith(
          pendingConfirm: current.copyWith(remainingSeconds: next),
        );
      }
    });
  }

  void _handleInkDraw(SkydiveInkDrawEvent ev) {
    final shape = ev.shape.toLowerCase();
    if (shape == 'clear') {
      clearInAppMarks();
      return;
    }
    final p = ev.params;
    final mark = SkydiveInAppMark(
      id: 'ink_${++_entrySeq}',
      shape: shape,
      x: (p['x'] as num?)?.toDouble() ?? (p['x1'] as num?)?.toDouble() ?? 40,
      y: (p['y'] as num?)?.toDouble() ?? (p['y1'] as num?)?.toDouble() ?? 120,
      w: (p['w'] as num?)?.toDouble() ?? 120,
      h: (p['h'] as num?)?.toDouble() ?? 48,
      x2: (p['x2'] as num?)?.toDouble() ?? 160,
      y2: (p['y2'] as num?)?.toDouble() ?? 160,
      r: (p['r'] as num?)?.toDouble() ?? 28,
      label: p['text'] as String? ?? p['label'] as String?,
      colorHex: ev.color,
      frameWidth: _lastFrameW,
      frameHeight: _lastFrameH,
    );
    _addOverlayMark(mark, ttlMs: ev.ttlMs ?? 5000);
  }

  void _handleDrawCommand(ParsedSkydiveCommand parsed) {
    if (parsed.verb == 'clear') {
      clearInAppMarks();
      return;
    }
    if (parsed.verb == 'erase' && parsed.markId != null) {
      state = state.copyWith(
        inAppMarks: state.inAppMarks
            .where((m) => m.id != parsed.markId)
            .toList(growable: false),
      );
      unawaited(
        ref.read(skydiveNativeBridgeProvider).drawOverlayMark(<String, dynamic>{
          'shape': 'erase',
          'id': parsed.markId,
        }),
      );
      return;
    }
    if (parsed.verb == 'answer' &&
        parsed.text != null &&
        parsed.text!.isNotEmpty) {
      state = state.copyWith(latestAnswer: parsed.text!);
      _appendTimeline(
        SkydiveTimelineEntry(
          id: 'ans_${++_entrySeq}',
          kind: 'say',
          title: parsed.text!,
          detail: 'Answer card',
          timestampMs: DateTime.now().millisecondsSinceEpoch,
        ),
      );
      return;
    }

    // Resolve #N element coordinates when present.
    final el = parsed.elementN != null
        ? state.lastElements.where((e) => e.n == parsed.elementN).firstOrNull
        : null;
    final x = parsed.x ?? el?.x.toDouble() ?? 80;
    final y = parsed.y ?? el?.y.toDouble() ?? 180;
    final w = parsed.w ?? el?.w.toDouble() ?? 160;
    final h = parsed.h ?? el?.h.toDouble() ?? 64;

    final mark = SkydiveInAppMark(
      id: parsed.markId ?? 'm_${++_entrySeq}',
      shape: parsed.verb == 'point' ? 'circle' : parsed.verb,
      x: x,
      y: y,
      w: w,
      h: h,
      x2: parsed.x2 ?? (x + w),
      y2: parsed.y2 ?? (y + h),
      r: parsed.r ?? 26,
      label: parsed.text,
      step: parsed.step,
      colorHex: parsed.color,
      frameWidth: _lastFrameW,
      frameHeight: _lastFrameH,
    );
    _addOverlayMark(mark, ttlMs: parsed.keep ? 0 : 6000);
  }

  void _addOverlayMark(SkydiveInAppMark mark, {int ttlMs = 5000}) {
    final next = <SkydiveInAppMark>[
      ...state.inAppMarks.where((m) => m.id != mark.id),
      mark,
    ];
    while (next.length > 24) {
      next.removeAt(0);
    }
    state = state.copyWith(inAppMarks: next);

    if (state.nativeStatus.accessibilityConnected) {
      unawaited(
        ref.read(skydiveNativeBridgeProvider).drawOverlayMark(<String, dynamic>{
          'id': mark.id,
          'shape': mark.shape,
          'x': mark.x,
          'y': mark.y,
          'w': mark.w,
          'h': mark.h,
          'x2': mark.x2,
          'y2': mark.y2,
          'r': mark.r,
          'label': mark.label,
          'step': mark.step,
          'color': mark.colorHex,
          'ttlMs': ttlMs,
          'frameWidth': mark.frameWidth,
          'frameHeight': mark.frameHeight,
        }),
      );
    }
  }

  void _upsertAssistantMessage({String? text, SkydiveStepTrace? step}) {
    final activeId = _activeAssistantEntryId;
    if (activeId != null) {
      final idx = state.timeline.indexWhere((e) => e.id == activeId);
      if (idx >= 0) {
        final current = state.timeline[idx];
        final nextSteps = step != null
            ? <SkydiveStepTrace>[...current.steps, step]
            : current.steps;
        final nextTitle = text ?? current.title;
        final next = List<SkydiveTimelineEntry>.of(state.timeline);
        next[idx] = current.copyWith(title: nextTitle, steps: nextSteps);
        state = state.copyWith(timeline: next);
        return;
      }
    }

    final id = 'say_${++_entrySeq}';
    _activeAssistantEntryId = id;
    _appendTimeline(
      SkydiveTimelineEntry(
        id: id,
        kind: 'say',
        title: text ?? '',
        timestampMs: DateTime.now().millisecondsSinceEpoch,
        steps: step != null ? <SkydiveStepTrace>[step] : const <SkydiveStepTrace>[],
      ),
    );
  }

  void _recordStepTrace(SkydiveStepTrace step) {
    _upsertAssistantMessage(step: step);
  }

  void _appendTimeline(SkydiveTimelineEntry entry) {
    final next = <SkydiveTimelineEntry>[...state.timeline, entry];
    if (next.length > 80) {
      next.removeRange(0, next.length - 80);
    }
    state = state.copyWith(timeline: next);
  }

  String? _currentVoidChatRoute() {
    try {
      return ref
          .read(routerProvider)
          .routerDelegate
          .currentConfiguration
          .uri
          .path;
    } catch (_) {
      return null;
    }
  }
}
