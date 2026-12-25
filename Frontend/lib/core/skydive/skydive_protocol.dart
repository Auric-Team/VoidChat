import 'dart:convert';
import 'dart:typed_data';

/// Strict Open Skydive client-brain wire protocol v1 codec matching
/// `protocol/openskydive-protocol.v1.json`.
///
/// Key protocol invariants enforced here:
/// - JSON envelopes omit `null` optional keys (`additionalProperties: false`).
/// - Binary media frames use 13-byte big-endian `>BdI` header:
///   `kind: uint8`, `ts: float64` (Unix epoch SECONDS), `seq: uint32`.
/// - `platform` enum is strictly `"macos" | "windows" | "linux"`.
abstract final class SkydiveProtocol {
  static const int mediaHeaderBytes = 13;
  static const int mediaKindScreenFrame = 1; // JPEG, client -> brain
  static const int mediaKindAudioIn = 2; // PCM16 24kHz mono LE, client -> brain
  static const int mediaKindVoiceOut = 3; // PCM16 24kHz mono LE, brain -> client

  static const int audioSampleRateHz = 24000;

  static double nowSeconds() =>
      DateTime.now().microsecondsSinceEpoch / 1000000.0;

  /// Encodes a binary media frame with 13-byte big-endian `>BdI` header.
  static Uint8List encodeMediaFrame({
    required int kind,
    required double tsSeconds,
    required int seq,
    required Uint8List payload,
  }) {
    final out = Uint8List(mediaHeaderBytes + payload.length);
    final header = ByteData.sublistView(out, 0, mediaHeaderBytes);
    header.setUint8(0, kind & 0xFF);
    header.setFloat64(1, tsSeconds, Endian.big);
    header.setUint32(9, seq & 0xFFFFFFFF, Endian.big);
    out.setRange(mediaHeaderBytes, out.length, payload);
    return out;
  }

  /// Decodes a 13-byte big-endian `>BdI` media frame. Returns null if malformed.
  static SkydiveMediaFrame? decodeMediaFrame(Uint8List raw) {
    if (raw.length < mediaHeaderBytes) return null;
    final header = ByteData.sublistView(raw, 0, mediaHeaderBytes);
    final kind = header.getUint8(0);
    final ts = header.getFloat64(1, Endian.big);
    final seq = header.getUint32(9, Endian.big);
    if (!ts.isFinite || ts < 0) return null;
    return SkydiveMediaFrame(
      kind: kind,
      tsSeconds: ts,
      seq: seq,
      payload: Uint8List.sublistView(raw, mediaHeaderBytes),
    );
  }

  /// Encodes a client -> brain JSON envelope, stripping null optional keys.
  static String encodeEnvelope({
    required String type,
    required Map<String, dynamic> data,
    String? id,
    String? session,
    double? tsSeconds,
  }) {
    final env = <String, dynamic>{
      'type': type,
      'data': _stripNulls(data),
    };
    if (id != null && id.isNotEmpty) env['id'] = id;
    if (session != null && session.isNotEmpty) env['session'] = session;
    if (tsSeconds != null) env['ts'] = tsSeconds;
    return jsonEncode(env);
  }

  static Map<String, dynamic> _stripNulls(Map<String, dynamic> map) {
    final out = <String, dynamic>{};
    for (final entry in map.entries) {
      final v = entry.value;
      if (v == null) continue;
      if (v is Map<String, dynamic>) {
        out[entry.key] = _stripNulls(v);
      } else if (v is List) {
        out[entry.key] = v
            .where((item) => item != null)
            .map((item) => item is Map<String, dynamic> ? _stripNulls(item) : item)
            .toList(growable: false);
      } else {
        out[entry.key] = v;
      }
    }
    return out;
  }

  /// Wraps raw 24 kHz mono PCM16 LE samples in a standard RIFF WAV container
  /// (used for Gemini inline audio / OpenAI Whisper transcription in Engine 2).
  static Uint8List wrapPcm16AsWav(
    Uint8List pcmBytes, {
    int sampleRate = audioSampleRateHz,
    int channels = 1,
  }) {
    const bitsPerSample = 16;
    final byteRate = sampleRate * channels * (bitsPerSample ~/ 8);
    final blockAlign = channels * (bitsPerSample ~/ 8);
    final dataSize = pcmBytes.length;
    final totalSize = 36 + dataSize;
    final out = Uint8List(44 + dataSize);
    final bd = ByteData.sublistView(out);

    out.setRange(0, 4, ascii.encode('RIFF'));
    bd.setUint32(4, totalSize, Endian.little);
    out.setRange(8, 12, ascii.encode('WAVE'));
    out.setRange(12, 16, ascii.encode('fmt '));
    bd.setUint32(16, 16, Endian.little); // PCM fmt chunk size
    bd.setUint16(20, 1, Endian.little); // PCM format
    bd.setUint16(22, channels, Endian.little);
    bd.setUint32(24, sampleRate, Endian.little);
    bd.setUint32(28, byteRate, Endian.little);
    bd.setUint16(32, blockAlign, Endian.little);
    bd.setUint16(34, bitsPerSample, Endian.little);
    out.setRange(36, 40, ascii.encode('data'));
    bd.setUint32(40, dataSize, Endian.little);
    out.setRange(44, out.length, pcmBytes);
    return out;
  }
}

class SkydiveMediaFrame {
  const SkydiveMediaFrame({
    required this.kind,
    required this.tsSeconds,
    required this.seq,
    required this.payload,
  });

  final int kind;
  final double tsSeconds;
  final int seq;
  final Uint8List payload;
}

enum SkydiveMode {
  dryRun('dry-run', 'Dry-Run'),
  guide('guide', 'Guide'),
  drive('drive', 'Drive');

  const SkydiveMode(this.wireValue, this.label);
  final String wireValue;
  final String label;

  static SkydiveMode fromWire(String? raw) {
    return switch (raw) {
      'guide' => SkydiveMode.guide,
      'drive' => SkydiveMode.drive,
      _ => SkydiveMode.dryRun,
    };
  }
}

enum SkydiveEngineKind {
  openSkydiveBrain('brain', 'Open Skydive Brain'),
  standaloneByok('byok', 'Direct Model (BYOK)'),
  demoDryRun('demo', 'Built-in Dry-Run');

  const SkydiveEngineKind(this.id, this.label);
  final String id;
  final String label;

  static SkydiveEngineKind fromId(String? raw) {
    return switch (raw) {
      'brain' => SkydiveEngineKind.openSkydiveBrain,
      'byok' => SkydiveEngineKind.standaloneByok,
      _ => SkydiveEngineKind.demoDryRun,
    };
  }
}

enum SkydiveByokProvider {
  gemini('gemini', 'Google Gemini', 'gemini-2.5-flash'),
  openai('openai', 'OpenAI', 'gpt-4o'),
  anthropic('anthropic', 'Anthropic Claude', 'claude-sonnet-4-20250514'),
  openrouter('openrouter', 'OpenRouter', 'google/gemini-2.5-flash'),
  custom('custom', 'Custom OpenAI-Compatible', 'gpt-4o-mini');

  const SkydiveByokProvider(this.id, this.label, this.defaultModel);
  final String id;
  final String label;
  final String defaultModel;

  bool get supportsNativeVoice =>
      this == SkydiveByokProvider.gemini || this == SkydiveByokProvider.openai;

  static SkydiveByokProvider fromId(String? raw) {
    return SkydiveByokProvider.values.firstWhere(
      (p) => p.id == raw,
      orElse: () => SkydiveByokProvider.gemini,
    );
  }
}

/// Parsed Brain -> Client event matching `openskydive-protocol.v1.json`.
sealed class SkydiveInboundEvent {
  const SkydiveInboundEvent();

  static SkydiveInboundEvent? tryParseJson(String raw) {
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) return null;
      final type = decoded['type'] as String?;
      final data = (decoded['data'] as Map<String, dynamic>?) ??
          const <String, dynamic>{};
      return switch (type) {
        'session.created' => SkydiveSessionCreatedEvent(
            sessionId: (data['session'] as String?) ?? '',
            brain: (data['brain'] as String?) ?? 'openskydive',
            provider: data['provider'] as String?,
            decider: data['decider'] as String?,
            voiceLocal: data['voice_local'] as bool? ?? false,
          ),
        'computer.label.updated' => SkydiveLabelUpdatedEvent(
            label: (data['label'] as String?) ?? 'Idle',
            detail: data['detail'] as String?,
          ),
        'computer.commands' => SkydiveCommandsEvent(
            turn: data['turn'] as String?,
            frameSeq: (data['frame_seq'] as num?)?.toInt(),
            commands: ((data['cmds'] as List<dynamic>?) ?? const <dynamic>[])
                .whereType<Map<String, dynamic>>()
                .map(SkydiveWireCommand.fromJson)
                .toList(growable: false),
          ),
        'computer.safety.started' => SkydiveSafetyEvent(
            started: true,
            cmdId: (data['cmd_id'] as String?) ?? '',
            risk: (data['risk'] as num?)?.toDouble(),
            outcome: data['outcome'] as String?,
            reason: data['reason'] as String?,
          ),
        'computer.safety.finished' => SkydiveSafetyEvent(
            started: false,
            cmdId: (data['cmd_id'] as String?) ?? '',
            risk: (data['risk'] as num?)?.toDouble(),
            outcome: data['outcome'] as String?,
            reason: data['reason'] as String?,
          ),
        'confirm.request' => SkydiveConfirmRequestEvent(
            confirmId: (data['confirm_id'] as String?) ?? '',
            cmdId: data['cmd_id'] as String?,
            summary: (data['summary'] as String?) ?? 'Confirm action',
            countdownSeconds: (data['countdown_s'] as num?)?.toDouble() ?? 30,
          ),
        'ink.draw' => SkydiveInkDrawEvent(
            shape: (data['shape'] as String?) ?? 'rect',
            params: (data['params'] as Map<String, dynamic>?) ??
                const <String, dynamic>{},
            color: data['color'] as String?,
            ttlMs: (data['ttl_ms'] as num?)?.toInt(),
          ),
        'say' => SkydiveSayEvent(text: (data['text'] as String?) ?? ''),
        'task.updated' => SkydiveTaskUpdatedEvent(
            taskId: '${data['task_id'] ?? ''}',
            state: (data['state'] as String?) ?? 'active',
            title: (data['title'] as String?) ?? '',
            notes: _parseNotes(data['notes']),
            origin: (data['origin'] as String?) ?? 'user',
          ),
        'clock.report' => SkydiveClockReportEvent(
            cmdId: (data['cmd_id'] as String?) ?? '',
            obsMs: (data['obs'] as num?)?.toDouble(),
            netMs: (data['net'] as num?)?.toDouble(),
            infMs: (data['inf'] as num?)?.toDouble(),
            lineMs: (data['line'] as num?)?.toDouble(),
            dispMs: (data['disp'] as num?)?.toDouble(),
            appMs: (data['app'] as num?)?.toDouble(),
            fbMs: (data['fb'] as num?)?.toDouble(),
          ),
        'error' => SkydiveErrorEvent(
            code: (data['code'] as String?) ?? 'error',
            message: (data['message'] as String?) ?? 'Unknown Skydive error',
          ),
        'live.state' => SkydiveLiveStateEvent(
            on: data['on'] as bool? ?? false,
            provider: data['provider'] as String?,
            fps: (data['fps'] as num?)?.toDouble(),
            audioRate: (data['audio_rate'] as num?)?.toInt(),
            error: data['error'] as String?,
          ),
        'live.transcript' => SkydiveLiveTranscriptEvent(
            role: (data['role'] as String?) ?? 'agent',
            text: (data['text'] as String?) ?? '',
            isFinal: data['final'] as bool? ?? false,
          ),
        'live.activity' => SkydiveLiveActivityEvent(
            who: (data['who'] as String?) ?? 'agent',
            active: data['active'] as bool? ?? false,
            interrupted: data['interrupted'] as bool? ?? false,
          ),
        'live.interrupted' => const SkydiveLiveInterruptedEvent(),
        'ax.query' => SkydiveAxQueryEvent(
            queryId: (data['query_id'] as String?) ?? '',
            app: data['app'] as String?,
          ),
        _ => null,
      };
    } catch (_) {
      return null;
    }
  }

  static List<String> _parseNotes(dynamic raw) {
    if (raw is String && raw.isNotEmpty) return <String>[raw];
    if (raw is List) {
      return raw.map((e) => '$e').where((s) => s.isNotEmpty).toList();
    }
    return const <String>[];
  }
}

class SkydiveSessionCreatedEvent extends SkydiveInboundEvent {
  const SkydiveSessionCreatedEvent({
    required this.sessionId,
    required this.brain,
    this.provider,
    this.decider,
    this.voiceLocal = false,
  });

  final String sessionId;
  final String brain;
  final String? provider;
  final String? decider;
  final bool voiceLocal;
}

class SkydiveLabelUpdatedEvent extends SkydiveInboundEvent {
  const SkydiveLabelUpdatedEvent({required this.label, this.detail});
  final String label;
  final String? detail;
}

class SkydiveWireCommand {
  const SkydiveWireCommand({
    required this.cmdId,
    required this.line,
    this.seq,
    this.frameSeq,
    this.mode,
    this.targetX,
    this.targetY,
    this.elementTable,
    this.elementN,
  });

  final String cmdId;
  final String line;
  final int? seq;
  final int? frameSeq;
  final String? mode;
  final double? targetX;
  final double? targetY;
  final String? elementTable;
  final int? elementN;

  factory SkydiveWireCommand.fromJson(Map<String, dynamic> json) {
    final target = json['target'] as Map<String, dynamic>?;
    final element = json['element'] as Map<String, dynamic>?;
    return SkydiveWireCommand(
      cmdId: (json['cmd_id'] as String?) ?? '',
      line: (json['line'] as String?) ?? '',
      seq: (json['seq'] as num?)?.toInt(),
      frameSeq: (json['frame_seq'] as num?)?.toInt(),
      mode: json['mode'] as String?,
      targetX: (target?['x'] as num?)?.toDouble(),
      targetY: (target?['y'] as num?)?.toDouble(),
      elementTable: element?['table'] as String?,
      elementN: (element?['n'] as num?)?.toInt(),
    );
  }
}

class SkydiveCommandsEvent extends SkydiveInboundEvent {
  const SkydiveCommandsEvent({
    required this.commands,
    this.turn,
    this.frameSeq,
  });

  final List<SkydiveWireCommand> commands;
  final String? turn;
  final int? frameSeq;
}

class SkydiveSafetyEvent extends SkydiveInboundEvent {
  const SkydiveSafetyEvent({
    required this.started,
    required this.cmdId,
    this.risk,
    this.outcome,
    this.reason,
  });

  final bool started;
  final String cmdId;
  final double? risk;
  final String? outcome;
  final String? reason;
}

class SkydiveConfirmRequestEvent extends SkydiveInboundEvent {
  const SkydiveConfirmRequestEvent({
    required this.confirmId,
    required this.summary,
    required this.countdownSeconds,
    this.cmdId,
  });

  final String confirmId;
  final String? cmdId;
  final String summary;
  final double countdownSeconds;
}

class SkydiveInkDrawEvent extends SkydiveInboundEvent {
  const SkydiveInkDrawEvent({
    required this.shape,
    required this.params,
    this.color,
    this.ttlMs,
  });

  final String shape;
  final Map<String, dynamic> params;
  final String? color;
  final int? ttlMs;
}

class SkydiveSayEvent extends SkydiveInboundEvent {
  const SkydiveSayEvent({required this.text});
  final String text;
}

class SkydiveTaskUpdatedEvent extends SkydiveInboundEvent {
  const SkydiveTaskUpdatedEvent({
    required this.taskId,
    required this.state,
    required this.title,
    this.notes = const <String>[],
    this.origin = 'user',
  });

  final String taskId;
  final String state;
  final String title;
  final List<String> notes;
  final String origin;
}

class SkydiveClockReportEvent extends SkydiveInboundEvent {
  const SkydiveClockReportEvent({
    required this.cmdId,
    this.obsMs,
    this.netMs,
    this.infMs,
    this.lineMs,
    this.dispMs,
    this.appMs,
    this.fbMs,
  });

  final String cmdId;
  final double? obsMs;
  final double? netMs;
  final double? infMs;
  final double? lineMs;
  final double? dispMs;
  final double? appMs;
  final double? fbMs;
}

class SkydiveErrorEvent extends SkydiveInboundEvent {
  const SkydiveErrorEvent({required this.code, required this.message});
  final String code;
  final String message;
}

class SkydiveLiveStateEvent extends SkydiveInboundEvent {
  const SkydiveLiveStateEvent({
    required this.on,
    this.provider,
    this.fps,
    this.audioRate,
    this.error,
  });

  final bool on;
  final String? provider;
  final double? fps;
  final int? audioRate;
  final String? error;
}

class SkydiveLiveTranscriptEvent extends SkydiveInboundEvent {
  const SkydiveLiveTranscriptEvent({
    required this.role,
    required this.text,
    this.isFinal = false,
  });

  final String role;
  final String text;
  final bool isFinal;
}

class SkydiveLiveActivityEvent extends SkydiveInboundEvent {
  const SkydiveLiveActivityEvent({
    required this.who,
    required this.active,
    this.interrupted = false,
  });

  final String who;
  final bool active;
  final bool interrupted;
}

class SkydiveLiveInterruptedEvent extends SkydiveInboundEvent {
  const SkydiveLiveInterruptedEvent();
}

class SkydiveAxQueryEvent extends SkydiveInboundEvent {
  const SkydiveAxQueryEvent({required this.queryId, this.app});
  final String queryId;
  final String? app;
}

class SkydiveVoiceOutEvent extends SkydiveInboundEvent {
  const SkydiveVoiceOutEvent({required this.pcmBytes, required this.seq});
  final Uint8List pcmBytes;
  final int seq;
}

/// Structured command parsed from an Open Skydive command line.
class ParsedSkydiveCommand {
  const ParsedSkydiveCommand({
    required this.verb,
    required this.rawLine,
    this.elementN,
    this.x,
    this.y,
    this.x2,
    this.y2,
    this.w,
    this.h,
    this.r,
    this.dx,
    this.dy,
    this.text,
    this.key,
    this.app,
    this.durationMs,
    this.markId,
    this.color,
    this.step,
    this.keep = false,
    this.submit = false,
  });

  final String verb;
  final String rawLine;
  final int? elementN;
  final double? x;
  final double? y;
  final double? x2;
  final double? y2;
  final double? w;
  final double? h;
  final double? r;
  final double? dx;
  final double? dy;
  final String? text;
  final String? key;
  final String? app;
  final int? durationMs;
  final String? markId;
  final String? color;
  final int? step;
  final bool keep;
  final bool submit;

  bool get isDrawVerb => const <String>{
        'box',
        'highlight',
        'rect',
        'circle',
        'ellipse',
        'line',
        'arrow',
        'step',
        'label',
        'card',
        'text',
        'answer',
        'erase',
        'clear',
        'point',
      }.contains(verb);

  bool get isMutatingAction => const <String>{
        'click',
        'tap',
        'double',
        'long_press',
        'long_click',
        'drag',
        'swipe',
        'scroll',
        'type',
        'press',
        'open',
        'open_app',
        'open_url',
        'close_app',
        'back',
        'home',
        'recents',
      }.contains(verb);

  static ParsedSkydiveCommand parse(String rawLine, {int? fallbackElementN}) {
    final trimmed = rawLine.trim();
    if (trimmed.isEmpty) {
      return ParsedSkydiveCommand(verb: 'noop', rawLine: rawLine);
    }

    final tokens = _tokenize(trimmed);
    if (tokens.isEmpty) {
      return ParsedSkydiveCommand(verb: 'noop', rawLine: rawLine);
    }

    final verb = tokens.first.toLowerCase();
    final rest = tokens.sublist(1);

    String? markId;
    String? color;
    var keep = false;
    var submit = false;
    int? elemN = fallbackElementN;
    final positional = <String>[];
    final quoted = <String>[];

    for (final tok in rest) {
      if (tok.startsWith('"') && tok.endsWith('"') && tok.length >= 2) {
        quoted.add(_unescape(tok.substring(1, tok.length - 1)));
      } else if (tok.startsWith('@') && tok.length > 1) {
        markId = tok.substring(1);
      } else if (tok.startsWith('color=')) {
        color = tok.substring(6);
      } else if (tok == 'keep') {
        keep = true;
      } else if (tok == 'submit' && verb == 'type') {
        submit = true;
      } else if (tok.startsWith('#')) {
        final parsed = int.tryParse(tok.substring(1));
        if (parsed != null && parsed >= 1) {
          elemN = parsed;
        } else {
          positional.add(tok);
        }
      } else if (tok.startsWith('width=') ||
          tok.startsWith('speed=') ||
          tok.startsWith('icon=') ||
          tok == 'straight') {
        // Known optional draw modifier; ignore safely.
      } else {
        positional.add(tok);
      }
    }

    double? numAt(int idx) =>
        idx < positional.length ? double.tryParse(positional[idx]) : null;
    final labelText = quoted.isNotEmpty
        ? quoted.join(' ')
        : (positional.isNotEmpty ? positional.join(' ') : null);

    return switch (verb) {
      'click' ||
      'tap' ||
      'double' ||
      'long_press' ||
      'long_click' ||
      'move' ||
      'point' =>
        ParsedSkydiveCommand(
          verb: verb == 'tap'
              ? 'click'
              : (verb == 'long_click' ? 'long_press' : verb),
          rawLine: trimmed,
          elementN: elemN,
          x: numAt(0),
          y: numAt(1),
          text: (elemN == null && numAt(0) == null)
              ? (quoted.isNotEmpty
                  ? quoted.first
                  : (positional.isNotEmpty ? positional.join(' ') : null))
              : null,
        ),
      'drag' || 'swipe' => ParsedSkydiveCommand(
          verb: 'drag',
          rawLine: trimmed,
          x: numAt(0),
          y: numAt(1),
          x2: numAt(2),
          y2: numAt(3),
        ),
      'scroll' => _parseScroll(trimmed, positional),
      'type' => ParsedSkydiveCommand(
          verb: 'type',
          rawLine: trimmed,
          elementN: elemN,
          text: quoted.isNotEmpty ? quoted.first : positional.join(' '),
          submit: submit,
        ),
      'press' => ParsedSkydiveCommand(
          verb: 'press',
          rawLine: trimmed,
          elementN: elemN,
          key: positional.isNotEmpty ? positional.join('+') : null,
        ),
      'back' ||
      'home' ||
      'recents' ||
      'close_app' ||
      'enter' ||
      'return' ||
      'search' ||
      'go' ||
      'submit' =>
        ParsedSkydiveCommand(
          verb: 'press',
          rawLine: trimmed,
          key: verb,
        ),
      'open' || 'open_app' => ParsedSkydiveCommand(
          verb: 'open',
          rawLine: trimmed,
          app: quoted.isNotEmpty ? quoted.first : positional.join(' '),
        ),
      'open_url' => ParsedSkydiveCommand(
          verb: 'open_url',
          rawLine: trimmed,
          text: quoted.isNotEmpty ? quoted.first : positional.join(' '),
        ),
      'wait' => ParsedSkydiveCommand(
          verb: 'wait',
          rawLine: trimmed,
          durationMs: ((numAt(0) ?? 1.0) <= 30
                  ? ((numAt(0) ?? 1.0) * 1000).round()
                  : (numAt(0) ?? 1000).round())
              .clamp(100, 10000),
        ),
      'say' || 'done' || 'finish' || 'answer' => ParsedSkydiveCommand(
          verb: verb == 'finish' ? 'done' : verb,
          rawLine: trimmed,
          elementN: elemN,
          x: numAt(0),
          y: numAt(1),
          text: quoted.isNotEmpty ? quoted.first : positional.join(' '),
          markId: markId,
          color: color,
          keep: keep,
        ),
      'box' || 'highlight' || 'rect' || 'ellipse' => ParsedSkydiveCommand(
          verb: verb == 'highlight' ? 'box' : verb,
          rawLine: trimmed,
          elementN: elemN,
          x: numAt(0),
          y: numAt(1),
          w: numAt(2),
          h: numAt(3),
          text: quoted.isNotEmpty ? quoted.first : null,
          markId: markId,
          color: color,
          keep: keep,
        ),
      'circle' => ParsedSkydiveCommand(
          verb: 'circle',
          rawLine: trimmed,
          elementN: elemN,
          x: numAt(0),
          y: numAt(1),
          r: numAt(2),
          text: quoted.isNotEmpty ? quoted.first : null,
          markId: markId,
          color: color,
          keep: keep,
        ),
      'line' || 'arrow' => ParsedSkydiveCommand(
          verb: verb,
          rawLine: trimmed,
          elementN: elemN,
          x: numAt(0),
          y: numAt(1),
          x2: numAt(2),
          y2: numAt(3),
          text: quoted.isNotEmpty ? quoted.first : null,
          markId: markId,
          color: color,
          keep: keep,
        ),
      'step' => ParsedSkydiveCommand(
          verb: 'step',
          rawLine: trimmed,
          step: numAt(0)?.round() ?? 1,
          elementN: elemN,
          x: numAt(1),
          y: numAt(2),
          text: quoted.isNotEmpty ? quoted.first : null,
          markId: markId,
          color: color,
          keep: keep,
        ),
      'label' || 'card' || 'text' => ParsedSkydiveCommand(
          verb: verb,
          rawLine: trimmed,
          elementN: elemN,
          x: numAt(0),
          y: numAt(1),
          text: quoted.isNotEmpty ? quoted.first : labelText,
          markId: markId,
          color: color,
          keep: keep,
        ),
      'erase' || 'clear' => ParsedSkydiveCommand(
          verb: verb,
          rawLine: trimmed,
          markId: markId,
        ),
      _ => ParsedSkydiveCommand(
          verb: verb,
          rawLine: trimmed,
          text: labelText,
        ),
    };
  }

  static ParsedSkydiveCommand _parseScroll(
    String raw,
    List<String> positional,
  ) {
    if (positional.isEmpty) {
      return ParsedSkydiveCommand(verb: 'scroll', rawLine: raw, dx: 0, dy: 400);
    }
    final first = positional.first.toLowerCase();
    final anchorX = positional.length >= 3 ? double.tryParse(positional[1]) : null;
    final anchorY = positional.length >= 3 ? double.tryParse(positional[2]) : null;
    if (first == 'down') {
      return ParsedSkydiveCommand(
        verb: 'scroll',
        rawLine: raw,
        x: anchorX,
        y: anchorY,
        dx: 0,
        dy: 420,
      );
    }
    if (first == 'up') {
      return ParsedSkydiveCommand(
        verb: 'scroll',
        rawLine: raw,
        x: anchorX,
        y: anchorY,
        dx: 0,
        dy: -420,
      );
    }
    if (first == 'left') {
      return ParsedSkydiveCommand(
        verb: 'scroll',
        rawLine: raw,
        x: anchorX,
        y: anchorY,
        dx: -360,
        dy: 0,
      );
    }
    if (first == 'right') {
      return ParsedSkydiveCommand(
        verb: 'scroll',
        rawLine: raw,
        x: anchorX,
        y: anchorY,
        dx: 360,
        dy: 0,
      );
    }
    // Open Skydive syntax can be `scroll dx dy` or `scroll x y dx dy`.
    if (positional.length >= 4) {
      return ParsedSkydiveCommand(
        verb: 'scroll',
        rawLine: raw,
        x: double.tryParse(positional[0]),
        y: double.tryParse(positional[1]),
        dx: double.tryParse(positional[2]) ?? 0,
        dy: double.tryParse(positional[3]) ?? 400,
      );
    }
    if (positional.length >= 2) {
      return ParsedSkydiveCommand(
        verb: 'scroll',
        rawLine: raw,
        dx: double.tryParse(positional[0]) ?? 0,
        dy: double.tryParse(positional[1]) ?? 400,
      );
    }
    return ParsedSkydiveCommand(
      verb: 'scroll',
      rawLine: raw,
      dx: 0,
      dy: double.tryParse(positional[0]) ?? 400,
    );
  }

  static List<String> _tokenize(String input) {
    final result = <String>[];
    final buf = StringBuffer();
    var inQuotes = false;
    var escaped = false;

    for (var i = 0; i < input.length; i++) {
      final ch = input[i];
      if (escaped) {
        buf.write(ch);
        escaped = false;
        continue;
      }
      if (ch == r'\' && inQuotes) {
        buf.write(ch);
        escaped = true;
        continue;
      }
      if (ch == '"') {
        inQuotes = !inQuotes;
        buf.write(ch);
        continue;
      }
      if (!inQuotes && (ch == ' ' || ch == '\t')) {
        if (buf.isNotEmpty) {
          result.add(buf.toString());
          buf.clear();
        }
        continue;
      }
      buf.write(ch);
    }
    if (buf.isNotEmpty) {
      result.add(buf.toString());
    }
    return result;
  }

  static String _unescape(String s) {
    return s
        .replaceAll(r'\n', '\n')
        .replaceAll(r'\"', '"')
        .replaceAll(r'\\', r'\');
  }
}
