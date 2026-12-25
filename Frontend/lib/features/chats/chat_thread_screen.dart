import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:geolocator/geolocator.dart';
import 'package:go_router/go_router.dart';
import 'package:image_picker/image_picker.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:record/record.dart';

import '../../app/providers.dart';
import '../../app/theme/void_colors.dart';
import '../../app/theme/void_components.dart';
import '../../app/theme/void_typography.dart';
import '../../core/calls/group_call_service.dart';
import '../../core/calls/webrtc_call_service.dart';
import '../../core/db/app_database.dart';
import '../../core/network/api_client.dart';
import '../../core/network/ws_client.dart';
import '../../core/permissions/permission_service.dart';
import 'chat_models.dart';
import 'chat_repository.dart';
import 'widgets/attachment_sheets.dart';
import 'widgets/call_event_bubble.dart';
import 'widgets/encrypted_image_bubble.dart';
import 'widgets/rich_message_bubbles.dart';
import 'widgets/void_active_badge.dart';
import 'widgets/void_typing_indicator.dart';
import 'widgets/voice_note_bubble.dart';

const List<String> _kQuickReactions = <String>[
  '👍',
  '❤️',
  '😂',
  '😮',
  '😢',
  '🙏',
  '🔥',
];

const List<String> _kExpandedReactions = <String>[
  '👍', '👎', '❤️', '🖤', '🔥', '😂', '😭', '😮',
  '😢', '😡', '🙏', '👏', '🎉', '💯', '🤝', '🫡',
  '⚡', '✨', '👀', '🤔', '😎', '🤯', '✅', '🚀',
];

/// Sleek floating reply/edit capsule sitting tightly above the composer pill.
class VoidComposerContextCapsule extends StatelessWidget {
  const VoidComposerContextCapsule({
    super.key,
    required this.isEditing,
    required this.senderLabel,
    required this.previewText,
    required this.onDismiss,
    this.kind = 'text',
  });

  final bool isEditing;
  final String senderLabel;
  final String previewText;
  final String kind;
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) {
    final c = VoidColors.of(context);
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final surface = isDark ? const Color(0xFF141414) : const Color(0xFFF2F2F2);

    final IconData? kindIcon = switch (kind) {
      'media' => Icons.photo_outlined,
      'video' => Icons.videocam_outlined,
      'file' => Icons.insert_drive_file_outlined,
      'location' => Icons.location_on_outlined,
      'gif' => Icons.gif_box_outlined,
      'voice' => Icons.mic_none_rounded,
      _ => null,
    };

    return Container(
      margin: const EdgeInsets.fromLTRB(12, 6, 12, 4),
      padding: const EdgeInsets.fromLTRB(10, 8, 8, 8),
      decoration: BoxDecoration(
        color: surface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: c.border, width: 1),
      ),
      child: Row(
        children: [
          Container(
            width: 3,
            height: 30,
            decoration: BoxDecoration(
              color: c.inkPrimary,
              borderRadius: VoidRadii.pillAll,
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  children: [
                    if (isEditing) ...[
                      Icon(
                        Icons.edit_outlined,
                        size: 12,
                        color: c.inkPrimary,
                      ),
                      const SizedBox(width: 4),
                    ],
                    Expanded(
                      child: Text(
                        senderLabel,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: VoidTypography.micro.copyWith(
                          color: c.inkPrimary,
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 1),
                Row(
                  children: [
                    if (kindIcon != null) ...[
                      Icon(kindIcon, size: 13, color: c.inkSecondary),
                      const SizedBox(width: 4),
                    ],
                    Expanded(
                      child: Text(
                        previewText,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: VoidTypography.micro.copyWith(
                          color: c.inkSecondary,
                          fontSize: 12,
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(width: 6),
          InkWell(
            borderRadius: VoidRadii.pillAll,
            onTap: onDismiss,
            child: Container(
              width: 24,
              height: 24,
              decoration: BoxDecoration(
                color: c.surface3,
                shape: BoxShape.circle,
              ),
              alignment: Alignment.center,
              child: Icon(
                Icons.close_rounded,
                size: 14,
                color: c.inkSecondary,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class ChatThreadScreen extends ConsumerStatefulWidget {
  const ChatThreadScreen({
    super.key,
    required this.conversationId,
  });

  final String conversationId;

  @override
  ConsumerState<ChatThreadScreen> createState() => _ChatThreadScreenState();
}

class _ChatThreadScreenState extends ConsumerState<ChatThreadScreen> {
  final _textController = TextEditingController();
  final _composerFocusNode = FocusNode();
  final _scrollController = ScrollController();
  final _picker = ImagePicker();
  final _recorder = AudioRecorder();

  final Set<String> _selectedMessageIds = <String>{};
  final Map<String, GlobalKey> _messageKeys = <String, GlobalKey>{};

  late final WsClient _ws;
  late final ActiveConversationNotifier _activeConvNotifier;

  Timer? _typingStopTimer;
  Timer? _recordDurationTimer;
  bool _isTypingSent = false;
  bool _sending = false;
  bool _uploadingMedia = false;
  bool _isRecording = false;
  bool _loadingOlder = false;
  String? _nextCursor;
  String? _recordingPath;
  DateTime? _recordStartedAt;
  Duration _recordDuration = Duration.zero;
  LocalMessage? _replyTarget;
  LocalMessage? _editingTarget;
  LocalConversation? _conversation;
  GroupCallBannerInfo? _fetchedActiveCall;
  String? _lastMarkedReadId;
  String? _highlightedMessageId;

  bool get _isSelecting => _selectedMessageIds.isNotEmpty;

  @override
  void initState() {
    super.initState();
    _ws = ref.read(wsClientProvider);
    _activeConvNotifier = ref.read(activeConversationProvider.notifier);
    _scrollController.addListener(_onScroll);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _activeConvNotifier.setActive(widget.conversationId);
      unawaited(_bootstrap());
    });
  }

  @override
  void dispose() {
    _typingStopTimer?.cancel();
    _recordDurationTimer?.cancel();
    if (_isTypingSent) {
      _ws.sendTypingStop(widget.conversationId);
    }
    final convId = widget.conversationId;
    final activeNotifier = _activeConvNotifier;
    Future.microtask(() {
      if (activeNotifier.activeId == convId) {
        activeNotifier.setActive(null);
      }
    });
    _textController.dispose();
    _composerFocusNode.dispose();
    _scrollController.dispose();
    unawaited(_recorder.dispose());
    super.dispose();
  }

  Future<void> _bootstrap() async {
    final db = ref.read(databaseProvider);
    final repo = ref.read(chatRepositoryProvider);
    final conv = await db.getConversationById(widget.conversationId);
    if (mounted) setState(() => _conversation = conv);

    try {
      final cursor = await repo.syncMessages(widget.conversationId);
      if (mounted) setState(() => _nextCursor = cursor);
    } catch (_) {
      // Offline-first: cached messages remain readable.
    }

    if (mounted) {
      final refreshedConv = await db.getConversationById(widget.conversationId);
      setState(() => _conversation = refreshedConv);
      await repo.markConversationRead(widget.conversationId);

      if (refreshedConv?.type == 'group') {
        unawaited(_fetchActiveGroupCall(refreshedConv?.title ?? 'Group'));
      }
    }
  }

  Future<void> _fetchActiveGroupCall(String groupTitle) async {
    try {
      final res = await ref.read(apiClientProvider).get<Map<String, dynamic>>(
            '/api/chat/conversations/${widget.conversationId}/details',
          );
      final rawActive = res.data?['activeCall'];
      if (!mounted) return;
      if (rawActive is Map<String, dynamic> && rawActive['callId'] is String) {
        final mediaRaw = (rawActive['mediaType'] as String?) ?? 'audio';
        setState(() {
          _fetchedActiveCall = GroupCallBannerInfo(
            callId: rawActive['callId'] as String,
            conversationId: widget.conversationId,
            groupTitle: groupTitle,
            mediaType: mediaRaw == 'video'
                ? CallMediaType.video
                : CallMediaType.audio,
            participantCount:
                (rawActive['participantCount'] as num?)?.toInt() ?? 1,
          );
        });
      } else {
        setState(() => _fetchedActiveCall = null);
      }
    } catch (_) {
      // Best-effort offline-first lookup; live WS ring/participants still update.
    }
  }

  void _onScroll() {
    if (!_scrollController.hasClients || _loadingOlder || _nextCursor == null) {
      return;
    }
    final pos = _scrollController.position;
    if (pos.pixels >= pos.maxScrollExtent - 240) {
      unawaited(_loadOlder());
    }
  }

  Future<void> _loadOlder() async {
    final cursor = _nextCursor;
    if (cursor == null || _loadingOlder) return;
    setState(() => _loadingOlder = true);
    try {
      final next = await ref
          .read(chatRepositoryProvider)
          .syncMessages(widget.conversationId, before: cursor);
      if (mounted) {
        setState(() {
          _nextCursor = next;
          _loadingOlder = false;
        });
      }
    } catch (_) {
      if (mounted) setState(() => _loadingOlder = false);
    }
  }

  void _onComposerChanged(String value) {
    final hasText = value.trim().isNotEmpty;

    if (hasText && !_isTypingSent && _editingTarget == null) {
      _isTypingSent = true;
      _ws.sendTypingStart(widget.conversationId);
    }

    _typingStopTimer?.cancel();
    if (hasText && _editingTarget == null) {
      _typingStopTimer = Timer(const Duration(seconds: 3), () {
        if (!_isTypingSent) return;
        _isTypingSent = false;
        _ws.sendTypingStop(widget.conversationId);
      });
    } else if (_isTypingSent) {
      _isTypingSent = false;
      _ws.sendTypingStop(widget.conversationId);
    }

    setState(() {});
  }

  void _beginReply(LocalMessage msg) {
    setState(() {
      _editingTarget = null;
      _replyTarget = msg;
    });
    _composerFocusNode.requestFocus();
  }

  void _beginEdit(LocalMessage msg) {
    final text = msg.plaintext ?? '';
    _textController.text = text;
    _textController.selection = TextSelection.collapsed(offset: text.length);
    setState(() {
      _replyTarget = null;
      _editingTarget = msg;
    });
    _composerFocusNode.requestFocus();
  }

  void _clearComposerMode() {
    setState(() {
      if (_editingTarget != null) {
        _textController.clear();
      }
      _replyTarget = null;
      _editingTarget = null;
    });
  }

  void _toggleSelection(String messageId) {
    HapticFeedback.selectionClick();
    setState(() {
      if (_selectedMessageIds.contains(messageId)) {
        _selectedMessageIds.remove(messageId);
      } else {
        _selectedMessageIds.add(messageId);
      }
    });
  }

  void _clearSelection() {
    if (_selectedMessageIds.isEmpty) return;
    setState(() => _selectedMessageIds.clear());
  }

  void _selectAll(List<LocalMessage> messages) {
    HapticFeedback.selectionClick();
    setState(() {
      if (_selectedMessageIds.length == messages.length) {
        _selectedMessageIds.clear();
      } else {
        _selectedMessageIds
          ..clear()
          ..addAll(messages.map((m) => m.id));
      }
    });
  }

  Future<void> _copySelected(List<LocalMessage> messages) async {
    final ordered = messages
        .where(
          (m) =>
              _selectedMessageIds.contains(m.id) &&
              m.deletedAt == null &&
              inferEffectiveMessageKind(m.kind, m.plaintext) == 'text' &&
              (m.plaintext?.isNotEmpty ?? false),
        )
        .toList()
      ..sort((a, b) => a.createdAt.compareTo(b.createdAt));

    if (ordered.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('No text messages selected')),
      );
      return;
    }

    final joined = ordered.map((m) => m.plaintext!).join('\n');
    await Clipboard.setData(ClipboardData(text: joined));
    HapticFeedback.lightImpact();
    _clearSelection();
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            ordered.length == 1
                ? 'Copied to clipboard'
                : 'Copied ${ordered.length} messages',
          ),
        ),
      );
    }
  }

  Future<void> _confirmDeleteSelected(
    List<LocalMessage> messages,
    String? selfId,
  ) async {
    final selected = messages
        .where((m) => _selectedMessageIds.contains(m.id))
        .toList(growable: false);
    if (selected.isEmpty) return;

    final canDeleteEveryone = selfId != null &&
        selected.every((m) => m.senderId == selfId && m.deletedAt == null);

    final choice = await showModalBottomSheet<String>(
      context: context,
      builder: (ctx) => SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            VoidSheetHeader(
              title: selected.length == 1
                  ? 'Delete message?'
                  : 'Delete ${selected.length} messages?',
            ),
            _ActionRow(
              icon: Icons.delete_outline_rounded,
              label: 'Delete for me',
              onTap: () => Navigator.of(ctx).pop('me'),
            ),
            if (canDeleteEveryone)
              _ActionRow(
                icon: Icons.delete_forever_outlined,
                label: 'Delete for everyone',
                destructive: true,
                onTap: () => Navigator.of(ctx).pop('everyone'),
              ),
            const SizedBox(height: VoidSpacing.xs),
          ],
        ),
      ),
    );
    if (choice == null || !mounted) return;

    final ids = selected.map((m) => m.id).toList(growable: false);
    _clearSelection();

    try {
      await ref.read(chatRepositoryProvider).deleteMessagesBatch(
            ids,
            conversationId: widget.conversationId,
            forEveryone: choice == 'everyone',
          );
    } catch (err) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              ApiClient.extractErrorMessage(
                err,
                fallback: 'Could not delete selected messages.',
              ),
            ),
          ),
        );
      }
    }
  }

  void _scrollToMessage(String messageId) {
    final key = _messageKeys[messageId];
    final ctx = key?.currentContext;
    if (ctx != null) {
      unawaited(
        Scrollable.ensureVisible(
          ctx,
          alignment: 0.5,
          duration: const Duration(milliseconds: 280),
          curve: Curves.easeOutCubic,
        ),
      );
      setState(() => _highlightedMessageId = messageId);
      Timer(const Duration(milliseconds: 900), () {
        if (mounted && _highlightedMessageId == messageId) {
          setState(() => _highlightedMessageId = null);
        }
      });
    }
  }

  void _dismissComposerKeyboard({bool onlyIfFocused = false}) {
    if (onlyIfFocused) {
      if (!mounted || !_composerFocusNode.hasFocus) return;
      if (ModalRoute.of(context)?.isCurrent == false) return;
    }
    _composerFocusNode.unfocus();
    if (!onlyIfFocused) {
      FocusManager.instance.primaryFocus?.unfocus();
    }
  }

  Future<void> _submitComposer() async {
    final text = _textController.text.trim();
    if (text.isEmpty || _sending) return;

    final editTarget = _editingTarget;
    final replyId = _replyTarget?.id;
    _textController.value = const TextEditingValue(
      text: '',
      selection: TextSelection.collapsed(offset: 0),
    );
    _typingStopTimer?.cancel();
    if (_isTypingSent) {
      _isTypingSent = false;
      _ws.sendTypingStop(widget.conversationId);
    }
    setState(() {
      _replyTarget = null;
      _editingTarget = null;
      _sending = true;
    });

    try {
      if (editTarget != null) {
        await ref.read(chatRepositoryProvider).editMessage(
              messageId: editTarget.id,
              conversationId: widget.conversationId,
              newText: text,
            );
      } else {
        await ref.read(chatRepositoryProvider).sendTextMessage(
              conversationId: widget.conversationId,
              text: text,
              replyToId: replyId,
            );
      }
    } catch (err) {
      if (mounted && editTarget != null) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              ApiClient.extractErrorMessage(err, fallback: 'Could not edit message.'),
            ),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  Future<void> _runAttachmentSend(
    Future<void> Function(String? replyId) action, {
    required String fallbackError,
  }) async {
    if (_uploadingMedia) return;
    final replyId = _replyTarget?.id;
    setState(() {
      _uploadingMedia = true;
      _replyTarget = null;
      _editingTarget = null;
    });
    try {
      await action(replyId);
    } catch (err) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              ApiClient.extractErrorMessage(err, fallback: fallbackError),
            ),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _uploadingMedia = false);
    }
  }

  Future<void> _openAttachmentSheet() async {
    if (_uploadingMedia) return;
    _dismissComposerKeyboard();
    final kind = await showVoidAttachmentSheet(context);
    if (kind == null || !mounted) return;

    switch (kind) {
      case VoidAttachmentKind.camera:
        final allowed = await VoidPermissionService.ensureCamera(context);
        if (!allowed || !mounted) return;
        final picked = await _picker.pickImage(source: ImageSource.camera);
        if (picked == null || !mounted) return;
        await _runAttachmentSend(
          (replyId) => ref.read(chatRepositoryProvider).sendImageMessage(
                conversationId: widget.conversationId,
                sourceFilePath: picked.path,
                replyToId: replyId,
              ),
          fallbackError: 'Image upload failed.',
        );
      case VoidAttachmentKind.gallery:
        await _pickGalleryChoiceAndSend();
      case VoidAttachmentKind.files:
        final picked = await showVoidFilesPickerSheet(context);
        if (picked == null || !mounted) return;
        if (picked.isImage) {
          await _runAttachmentSend(
            (replyId) => ref.read(chatRepositoryProvider).sendImageMessage(
                  conversationId: widget.conversationId,
                  sourceFilePath: picked.path,
                  replyToId: replyId,
                ),
            fallbackError: 'Image upload failed.',
          );
        } else if (picked.isVideo) {
          await _runAttachmentSend(
            (replyId) => ref.read(chatRepositoryProvider).sendVideoMessage(
                  conversationId: widget.conversationId,
                  videoFilePath: picked.path,
                  fileName: picked.fileName,
                  replyToId: replyId,
                ),
            fallbackError: 'Video upload failed.',
          );
        } else {
          await _runAttachmentSend(
            (replyId) => ref.read(chatRepositoryProvider).sendFileMessage(
                  conversationId: widget.conversationId,
                  filePath: picked.path,
                  fileName: picked.fileName,
                  replyToId: replyId,
                ),
            fallbackError: 'File upload failed.',
          );
        }
      case VoidAttachmentKind.location:
        await _pickAndSendLocation();
    }
  }

  Future<void> _pickGalleryChoiceAndSend() async {
    final allowed = await VoidPermissionService.ensureGallery(context);
    if (!allowed || !mounted) return;

    final choice = await showModalBottomSheet<String>(
      context: context,
      builder: (ctx) => SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const VoidSheetHeader(title: 'Send from gallery'),
            _ActionRow(
              icon: Icons.photo_outlined,
              label: 'Photo',
              onTap: () => Navigator.of(ctx).pop('photo'),
            ),
            _ActionRow(
              icon: Icons.videocam_outlined,
              label: 'Video',
              onTap: () => Navigator.of(ctx).pop('video'),
            ),
            const SizedBox(height: VoidSpacing.xs),
          ],
        ),
      ),
    );
    if (choice == null || !mounted) return;

    if (choice == 'video') {
      final picked = await _picker.pickVideo(source: ImageSource.gallery);
      if (picked == null || !mounted) return;
      await _runAttachmentSend(
        (replyId) => ref.read(chatRepositoryProvider).sendVideoMessage(
              conversationId: widget.conversationId,
              videoFilePath: picked.path,
              fileName: picked.name,
              replyToId: replyId,
            ),
        fallbackError: 'Video upload failed.',
      );
    } else {
      final picked = await _picker.pickImage(source: ImageSource.gallery);
      if (picked == null || !mounted) return;
      await _runAttachmentSend(
        (replyId) => ref.read(chatRepositoryProvider).sendImageMessage(
              conversationId: widget.conversationId,
              sourceFilePath: picked.path,
              replyToId: replyId,
            ),
        fallbackError: 'Image upload failed.',
      );
    }
  }

  Future<void> _pickAndSendLocation() async {
    final allowed = await VoidPermissionService.ensureLocation(context);
    if (!allowed || !mounted) return;

    final serviceEnabled = await Geolocator.isLocationServiceEnabled();
    if (!serviceEnabled) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Enable device location services first.')),
        );
      }
      return;
    }

    await _runAttachmentSend(
      (replyId) async {
        final pos = await Geolocator.getCurrentPosition(
          locationSettings: const LocationSettings(
            accuracy: LocationAccuracy.high,
            timeLimit: Duration(seconds: 12),
          ),
        );
        await ref.read(chatRepositoryProvider).sendLocationMessage(
              conversationId: widget.conversationId,
              lat: pos.latitude,
              lng: pos.longitude,
              label: 'Current location',
              replyToId: replyId,
            );
      },
      fallbackError: 'Could not read current location.',
    );
  }

  Future<void> _openGifSheet() async {
    if (_uploadingMedia) return;
    _dismissComposerKeyboard();
    final gif = await showVoidGifSheet(context);
    if (gif == null || !mounted) return;
    final replyId = _replyTarget?.id;
    setState(() {
      _replyTarget = null;
      _editingTarget = null;
    });
    try {
      await ref.read(chatRepositoryProvider).sendGifMessage(
            conversationId: widget.conversationId,
            gifUrl: gif.url.isNotEmpty ? gif.url : gif.previewUrl,
            previewUrl: gif.previewUrl.isNotEmpty ? gif.previewUrl : gif.url,
            title: gif.title,
            width: gif.width,
            height: gif.height,
            replyToId: replyId,
          );
    } catch (err) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              ApiClient.extractErrorMessage(err, fallback: 'GIF send failed.'),
            ),
          ),
        );
      }
    }
  }

  Future<void> _startRecording() async {
    if (_isRecording || _uploadingMedia) return;
    _dismissComposerKeyboard();
    final allowed = await VoidPermissionService.ensureMicrophone(context);
    if (!allowed || !mounted) return;

    try {
      final dir = await getTemporaryDirectory();
      final useOpus = await _recorder.isEncoderSupported(AudioEncoder.opus);
      final ext = useOpus ? 'ogg' : 'm4a';
      final path = p.join(
        dir.path,
        'void_voice_${DateTime.now().millisecondsSinceEpoch}.$ext',
      );
      final config = RecordConfig(
        encoder: useOpus ? AudioEncoder.opus : AudioEncoder.aacLc,
        bitRate: 32000,
        sampleRate: 16000,
      );

      await _recorder.start(config, path: path);
      HapticFeedback.mediumImpact();

      if (!mounted) {
        await _recorder.stop();
        return;
      }

      setState(() {
        _isRecording = true;
        _recordingPath = path;
        _recordStartedAt = DateTime.now();
        _recordDuration = Duration.zero;
      });

      _recordDurationTimer?.cancel();
      _recordDurationTimer = Timer.periodic(const Duration(seconds: 1), (_) {
        if (!mounted) return;
        setState(() {
          _recordDuration += const Duration(seconds: 1);
        });
      });
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Could not start voice recording.')),
        );
      }
    }
  }

  Future<void> _stopAndSendRecording({bool cancel = false}) async {
    if (!_isRecording) return;
    _recordDurationTimer?.cancel();
    final startedAt = _recordStartedAt;
    final elapsedMs = startedAt != null
        ? DateTime.now().difference(startedAt).inMilliseconds
        : _recordDuration.inMilliseconds;
    String? stoppedPath;
    try {
      stoppedPath = await _recorder.stop();
    } catch (_) {
      stoppedPath = null;
    }
    final targetPath = stoppedPath ?? _recordingPath;

    if (mounted) {
      setState(() {
        _isRecording = false;
        _recordingPath = null;
        _recordStartedAt = null;
        _recordDuration = Duration.zero;
      });
    }

    if (targetPath == null) return;
    final file = File(targetPath);
    final exists = await file.exists();
    final length = exists ? await file.length() : 0;

    if (cancel || elapsedMs < 400 || length == 0) {
      try {
        if (exists) await file.delete();
      } catch (_) {}
      return;
    }

    final replyId = _replyTarget?.id;
    setState(() {
      _uploadingMedia = true;
      _replyTarget = null;
      _editingTarget = null;
    });

    try {
      await ref.read(chatRepositoryProvider).sendVoiceMessage(
            conversationId: widget.conversationId,
            audioFilePath: targetPath,
            durationMs: elapsedMs,
            replyToId: replyId,
          );
    } catch (err) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              ApiClient.extractErrorMessage(err, fallback: 'Voice note failed.'),
            ),
          ),
        );
      }
    } finally {
      try {
        if (await file.exists()) await file.delete();
      } catch (_) {}
      if (mounted) setState(() => _uploadingMedia = false);
    }
  }

  void _showExpandedReactions(LocalMessage msg) {
    final c = VoidColors.of(context);
    showModalBottomSheet<void>(
      context: context,
      builder: (ctx) => SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const VoidSheetHeader(title: 'Add reaction'),
            Padding(
              padding: const EdgeInsets.all(VoidSpacing.lg),
              child: GridView.builder(
                shrinkWrap: true,
                physics: const NeverScrollableScrollPhysics(),
                itemCount: _kExpandedReactions.length,
                gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: 6,
                  mainAxisSpacing: VoidSpacing.sm,
                  crossAxisSpacing: VoidSpacing.sm,
                ),
                itemBuilder: (_, index) {
                  final emoji = _kExpandedReactions[index];
                  return InkWell(
                    borderRadius: VoidRadii.mdAll,
                    onTap: () {
                      Navigator.of(ctx).pop();
                      HapticFeedback.selectionClick();
                      unawaited(
                        ref.read(chatRepositoryProvider).toggleReaction(
                              messageId: msg.id,
                              emoji: emoji,
                            ),
                      );
                    },
                    child: Container(
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        color: c.surface2,
                        borderRadius: VoidRadii.mdAll,
                        border: Border.all(color: c.border),
                      ),
                      child: Text(emoji, style: const TextStyle(fontSize: 22)),
                    ),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }

  void _showMessageActions(LocalMessage msg, String? selfId) {
    final c = VoidColors.of(context);
    final isDeleted = msg.deletedAt != null;
    final effectiveKind = inferEffectiveMessageKind(msg.kind, msg.plaintext);
    final isCall = !isDeleted && effectiveKind == 'call';
    final isOwn = selfId != null && msg.senderId == selfId;
    final isText = !isDeleted &&
        effectiveKind == 'text' &&
        (msg.plaintext?.isNotEmpty ?? false);

    HapticFeedback.mediumImpact();
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const SizedBox(height: VoidSpacing.sm),
            Container(
              width: 36,
              height: 4,
              decoration: BoxDecoration(
                color: c.borderStrong,
                borderRadius: VoidRadii.pillAll,
              ),
            ),
            if (!isDeleted && !isCall && !msg.id.startsWith('temp:')) ...[
              Padding(
                padding: const EdgeInsets.fromLTRB(
                  VoidSpacing.md,
                  VoidSpacing.md,
                  VoidSpacing.md,
                  VoidSpacing.md,
                ),
                child: SizedBox(
                  height: 42,
                  child: ListView(
                    scrollDirection: Axis.horizontal,
                    children: [
                      for (final emoji in _kQuickReactions)
                        Padding(
                          padding: const EdgeInsets.only(right: VoidSpacing.xs + 2),
                          child: InkWell(
                            borderRadius: VoidRadii.pillAll,
                            onTap: () {
                              Navigator.of(ctx).pop();
                              HapticFeedback.selectionClick();
                              unawaited(
                                ref.read(chatRepositoryProvider).toggleReaction(
                                      messageId: msg.id,
                                      emoji: emoji,
                                    ),
                              );
                            },
                            child: Container(
                              width: 40,
                              height: 40,
                              alignment: Alignment.center,
                              decoration: BoxDecoration(
                                color: c.surface2,
                                shape: BoxShape.circle,
                                border: Border.all(color: c.border),
                              ),
                              child: Text(
                                emoji,
                                style: const TextStyle(fontSize: 19),
                              ),
                            ),
                          ),
                        ),
                      InkWell(
                        borderRadius: VoidRadii.pillAll,
                        onTap: () {
                          Navigator.of(ctx).pop();
                          _showExpandedReactions(msg);
                        },
                        child: Container(
                          width: 40,
                          height: 40,
                          alignment: Alignment.center,
                          decoration: BoxDecoration(
                            color: c.surface2,
                            shape: BoxShape.circle,
                            border: Border.all(color: c.borderStrong),
                          ),
                          child: Icon(
                            Icons.add_rounded,
                            size: 19,
                            color: c.inkPrimary,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              const VoidDivider(),
            ] else
              const SizedBox(height: VoidSpacing.sm),
            if (!isDeleted && !isCall)
              _ActionRow(
                icon: Icons.reply_rounded,
                label: 'Reply',
                onTap: () {
                  Navigator.of(ctx).pop();
                  _beginReply(msg);
                },
              ),
            _ActionRow(
              icon: Icons.check_circle_outline_rounded,
              label: 'Select',
              onTap: () {
                Navigator.of(ctx).pop();
                _toggleSelection(msg.id);
              },
            ),
            if (isText)
              _ActionRow(
                icon: Icons.copy_rounded,
                label: 'Copy',
                onTap: () async {
                  Navigator.of(ctx).pop();
                  await Clipboard.setData(ClipboardData(text: msg.plaintext!));
                  if (mounted) {
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(content: Text('Copied to clipboard')),
                    );
                  }
                },
              ),
            if (isOwn && isText)
              _ActionRow(
                icon: Icons.edit_outlined,
                label: 'Edit',
                onTap: () {
                  Navigator.of(ctx).pop();
                  _beginEdit(msg);
                },
              ),
            _ActionRow(
              icon: Icons.delete_outline_rounded,
              label: 'Delete for me',
              onTap: () async {
                Navigator.of(ctx).pop();
                await ref
                    .read(chatRepositoryProvider)
                    .deleteMessageForMe(msg.id);
              },
            ),
            if (isOwn && !isDeleted)
              _ActionRow(
                icon: Icons.delete_forever_outlined,
                label: 'Delete for everyone',
                destructive: true,
                onTap: () async {
                  Navigator.of(ctx).pop();
                  try {
                    await ref
                        .read(chatRepositoryProvider)
                        .deleteMessageForEveryone(
                          messageId: msg.id,
                          conversationId: widget.conversationId,
                        );
                  } catch (err) {
                    if (mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(
                          content: Text(
                            ApiClient.extractErrorMessage(
                              err,
                              fallback: 'Could not delete message.',
                            ),
                          ),
                        ),
                      );
                    }
                  }
                },
              ),
            const SizedBox(height: VoidSpacing.xs),
          ],
        ),
      ),
    );
  }

  String _cleanReplyPreview(LocalMessage msg) {
    if (msg.deletedAt != null) return 'Message deleted';
    final effectiveKind = inferEffectiveMessageKind(msg.kind, msg.plaintext);
    return switch (effectiveKind) {
      'media' => () {
          final meta = EncryptedMediaPayloadMeta.tryParse(msg.plaintext);
          final cap = meta?.caption?.trim();
          return (cap != null && cap.isNotEmpty) ? cap : 'Photo';
        }(),
      'voice' => () {
          final meta = EncryptedMediaPayloadMeta.tryParse(msg.plaintext);
          if (meta?.durationMs != null && meta!.durationMs! > 0) {
            return 'Voice message · ${ChatTimeFormat.formatDuration(Duration(milliseconds: meta.durationMs!))}';
          }
          return 'Voice message';
        }(),
      'file' => () {
          final meta = RichPayloadMeta.tryParse(msg.plaintext);
          final name = meta?.fileName?.trim();
          return (name != null && name.isNotEmpty) ? name : 'File';
        }(),
      'video' => () {
          final meta = RichPayloadMeta.tryParse(msg.plaintext);
          if (meta?.durationMs != null && meta!.durationMs! > 0) {
            return 'Video · ${ChatTimeFormat.formatDuration(Duration(milliseconds: meta.durationMs!))}';
          }
          return 'Video';
        }(),
      'location' => () {
          final meta = RichPayloadMeta.tryParse(msg.plaintext);
          final label = meta?.label?.trim();
          return (label != null && label.isNotEmpty) ? label : 'Location';
        }(),
      'gif' => 'GIF',
      'call' => CallEventMeta.tryParse(msg.plaintext)?.titleFor(
            ref.read(authStateProvider).session?.userId,
          ) ??
          'Call',
      'snap' => 'Snap',
      _ => (msg.plaintext != null && msg.plaintext!.isNotEmpty)
          ? msg.plaintext!
          : 'Message unavailable',
    };
  }

  String _senderNameFor(LocalMessage msg, String? selfId, LocalConversation? conv) {
    if (selfId != null && msg.senderId == selfId) return 'You';
    if (conv?.type == 'dm') {
      return conv?.peerDisplayName ?? conv?.peerUsername ?? 'Contact';
    }
    return 'Member';
  }

  @override
  Widget build(BuildContext context) {
    final c = VoidColors.of(context);
    final session = ref.watch(authStateProvider).session;
    final selfId = session?.userId;
    final authHeaders = ref.watch(authHeadersProvider).asData?.value;
    final messagesAsync = ref.watch(messagesStreamProvider(widget.conversationId));
    final typingUsers =
        ref.watch(typingUsersProvider)[widget.conversationId] ?? const <String>{};
    final convStream = ref.watch(conversationsStreamProvider).asData?.value;
    LocalConversation? conv = _conversation;
    if (convStream != null) {
      for (final item in convStream) {
        if (item.id == widget.conversationId) {
          conv = item;
          break;
        }
      }
    }

    final messagesList = messagesAsync.asData?.value ?? const <LocalMessage>[];
    final isGroup = conv?.type == 'group';
    final title = isGroup
        ? (conv?.title ?? 'Group')
        : (conv?.peerDisplayName ?? conv?.peerUsername ?? 'Chat');
    final avatarUrl = isGroup ? conv?.avatarUrl : conv?.peerAvatarUrl;
    final isTyping = typingUsers.isNotEmpty;
    final groupCallState = ref.watch(groupCallControllerProvider);
    final activeGroupCall = isGroup
        ? (groupCallState.activeCallsByConversation[widget.conversationId] ??
            _fetchedActiveCall)
        : null;

    final String subtitle;
    if (isTyping) {
      subtitle = 'Typing';
    } else if (isGroup) {
      subtitle = 'End-to-end encrypted group';
    } else {
      subtitle = formatLastActive(
        conv?.lastSeenAt,
        isActive: conv?.isOnline ?? false,
      );
    }

    return PopScope(
      canPop: !_isSelecting,
      onPopInvokedWithResult: (didPop, _) {
        _composerFocusNode.unfocus();
        FocusManager.instance.primaryFocus?.unfocus();
        SystemChannels.textInput.invokeMethod<void>('TextInput.hide').catchError(
          (_) {},
        );
        if (!didPop && _isSelecting) {
          _clearSelection();
        }
      },
      child: Scaffold(
        appBar: _isSelecting
            ? AppBar(
                leading: VoidIconButton(
                  icon: Icons.close_rounded,
                  tooltip: 'Cancel selection',
                  onPressed: _clearSelection,
                ),
                title: Text(
                  '${_selectedMessageIds.length} selected',
                  style: VoidTypography.title.copyWith(color: c.inkPrimary),
                ),
                actions: [
                  VoidIconButton(
                    icon: Icons.select_all_rounded,
                    tooltip: 'Select all',
                    onPressed: () => _selectAll(messagesList),
                  ),
                  VoidIconButton(
                    icon: Icons.copy_rounded,
                    tooltip: 'Copy selected',
                    onPressed: () => unawaited(_copySelected(messagesList)),
                  ),
                  VoidIconButton(
                    icon: Icons.delete_outline_rounded,
                    tooltip: 'Delete selected',
                    color: c.destructive,
                    onPressed: () =>
                        unawaited(_confirmDeleteSelected(messagesList, selfId)),
                  ),
                  const SizedBox(width: VoidSpacing.xs),
                ],
              )
            : AppBar(
                titleSpacing: 0,
                leading: VoidIconButton(
                  icon: Icons.arrow_back_rounded,
                  onPressed: () => context.pop(),
                ),
                title: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () {
                    if (isGroup) {
                      context.push('/group/${widget.conversationId}');
                    } else if (conv?.peerUserId != null) {
                      context.push('/user/${conv!.peerUserId}');
                    }
                  },
                  child: Row(
                    children: [
                      VoidAvatarWithPresence(
                        displayName: title,
                        imageUrl: avatarUrl,
                        httpHeaders: authHeaders,
                        size: 36,
                        isActive: !isGroup && (conv?.isOnline ?? false),
                        showPresence: !isGroup,
                        isGroup: isGroup,
                      ),
                      const SizedBox(width: VoidSpacing.md),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: VoidTypography.body.copyWith(
                                color: c.inkPrimary,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            Text(
                              subtitle,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: VoidTypography.micro.copyWith(
                                color: isTyping
                                    ? c.online
                                    : (conv?.isOnline == true && !isGroup
                                        ? c.inkSecondary
                                        : c.inkMuted),
                                fontFeatures: const <FontFeature>[
                                  FontFeature.tabularFigures(),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
                actions: [
                  if (isGroup) ...[
                    VoidIconButton(
                      icon: Icons.call_outlined,
                      tooltip: 'Group voice call',
                      size: 36,
                      iconSize: 19,
                      onPressed: () async {
                        final ok =
                            await VoidPermissionService.ensureMicrophone(context);
                        if (!ok || !mounted) return;
                        await ref
                            .read(groupCallControllerProvider.notifier)
                            .startGroupCall(
                              conversationId: widget.conversationId,
                              groupTitle: title,
                              mediaType: CallMediaType.audio,
                            );
                      },
                    ),
                    VoidIconButton(
                      icon: Icons.videocam_outlined,
                      tooltip: 'Group video call',
                      size: 36,
                      iconSize: 20,
                      onPressed: () async {
                        final ok =
                            await VoidPermissionService.ensureCameraAndMic(context);
                        if (!ok || !mounted) return;
                        await ref
                            .read(groupCallControllerProvider.notifier)
                            .startGroupCall(
                              conversationId: widget.conversationId,
                              groupTitle: title,
                              mediaType: CallMediaType.video,
                            );
                      },
                    ),
                  ],
                  if (!isGroup && conv?.peerUserId != null) ...[
                    VoidIconButton(
                      icon: Icons.call_outlined,
                      tooltip: 'Voice call',
                      size: 36,
                      iconSize: 19,
                      onPressed: () async {
                        final ok =
                            await VoidPermissionService.ensureMicrophone(context);
                        if (!ok || !mounted || conv?.peerUserId == null) return;
                        await ref
                            .read(callControllerProvider.notifier)
                            .startCall(
                              peer: CallPeer(
                                id: conv!.peerUserId!,
                                username: conv.peerUsername ?? '',
                                displayName:
                                    conv.peerDisplayName ?? conv.peerUsername ?? '',
                                avatarUrl: conv.peerAvatarUrl,
                              ),
                              mediaType: CallMediaType.audio,
                              conversationId: widget.conversationId,
                            );
                      },
                    ),
                    VoidIconButton(
                      icon: Icons.videocam_outlined,
                      tooltip: 'Video call',
                      size: 36,
                      iconSize: 20,
                      onPressed: () async {
                        final ok =
                            await VoidPermissionService.ensureCameraAndMic(context);
                        if (!ok || !mounted || conv?.peerUserId == null) return;
                        await ref
                            .read(callControllerProvider.notifier)
                            .startCall(
                              peer: CallPeer(
                                id: conv!.peerUserId!,
                                username: conv.peerUsername ?? '',
                                displayName:
                                    conv.peerDisplayName ?? conv.peerUsername ?? '',
                                avatarUrl: conv.peerAvatarUrl,
                              ),
                              mediaType: CallMediaType.video,
                              conversationId: widget.conversationId,
                            );
                      },
                    ),
                  ],
                  const SizedBox(width: VoidSpacing.xs),
                ],
              ),
        body: Column(
          children: [
            if (activeGroupCall != null && !groupCallState.isActive)
              Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(
                  horizontal: VoidSpacing.lg,
                  vertical: VoidSpacing.sm,
                ),
                decoration: BoxDecoration(
                  color: c.surface1,
                  border: Border(bottom: BorderSide(color: c.border)),
                ),
                child: Row(
                  children: [
                    const VoidActiveBadge(size: 11),
                    const SizedBox(width: VoidSpacing.sm),
                    Expanded(
                      child: Text(
                        '${activeGroupCall.mediaType == CallMediaType.video ? 'Video' : 'Voice'} call active · ${activeGroupCall.participantCount} joined',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: VoidTypography.micro.copyWith(
                          color: c.inkPrimary,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    const SizedBox(width: VoidSpacing.sm),
                    VoidButton(
                      label: 'Join',
                      compact: true,
                      expanded: false,
                      onPressed: () async {
                        final bool ok;
                        if (activeGroupCall.mediaType == CallMediaType.video) {
                          ok = await VoidPermissionService.ensureCameraAndMic(
                            context,
                          );
                        } else {
                          ok = await VoidPermissionService.ensureMicrophone(
                            context,
                          );
                        }
                        if (!ok || !mounted) return;
                        setState(() => _fetchedActiveCall = null);
                        await ref
                            .read(groupCallControllerProvider.notifier)
                            .joinGroupCall(
                              callId: activeGroupCall.callId,
                              conversationId: activeGroupCall.conversationId,
                              groupTitle: title,
                              mediaType: activeGroupCall.mediaType,
                            );
                      },
                    ),
                  ],
                ),
              ),
            Expanded(
              child: messagesAsync.when(
                loading: () => Center(
                  child: SizedBox(
                    width: 22,
                    height: 22,
                    child: CircularProgressIndicator(
                      strokeWidth: 1.8,
                      valueColor: AlwaysStoppedAnimation<Color>(c.inkSecondary),
                    ),
                  ),
                ),
                error: (_, _) => Center(
                  child: Text(
                    'Unable to load messages',
                    style: VoidTypography.meta.copyWith(color: c.inkSecondary),
                  ),
                ),
                data: (messages) {
                  if (messages.isEmpty && !isTyping) {
                    return Center(
                      child: Padding(
                        padding: const EdgeInsets.all(VoidSpacing.xxl),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              Icons.lock_outline_rounded,
                              size: 22,
                              color: c.inkMuted,
                            ),
                            const SizedBox(height: VoidSpacing.sm),
                            Text(
                              'Messages are end-to-end encrypted.',
                              style: VoidTypography.meta.copyWith(
                                color: c.inkSecondary,
                              ),
                              textAlign: TextAlign.center,
                            ),
                            const SizedBox(height: VoidSpacing.xs),
                            Text(
                              'Only members of this chat can read them.',
                              style: VoidTypography.micro.copyWith(
                                color: c.inkMuted,
                              ),
                              textAlign: TextAlign.center,
                            ),
                          ],
                        ),
                      ),
                    );
                  }

                  if (messages.isNotEmpty) {
                    final latest = messages.first;
                    if (latest.senderId != selfId &&
                        latest.id != _lastMarkedReadId &&
                        !latest.id.startsWith('temp:')) {
                      _lastMarkedReadId = latest.id;
                      WidgetsBinding.instance.addPostFrameCallback((_) {
                        if (!mounted) return;
                        unawaited(
                          ref.read(chatRepositoryProvider).markConversationRead(
                                widget.conversationId,
                                latestMessageId: latest.id,
                              ),
                        );
                      });
                    }
                  }

                  final byId = <String, LocalMessage>{
                    for (final m in messages) m.id: m,
                  };
                  final typingOffset = isTyping ? 1 : 0;

                  return ListView.builder(
                    controller: _scrollController,
                    reverse: true,
                    padding: const EdgeInsets.fromLTRB(
                      VoidSpacing.md,
                      VoidSpacing.md,
                      VoidSpacing.md,
                      VoidSpacing.sm,
                    ),
                    itemCount: typingOffset + messages.length + (_loadingOlder ? 1 : 0),
                    itemBuilder: (context, rawIndex) {
                      if (isTyping && rawIndex == 0) {
                        return const VoidTypingIndicator();
                      }

                      final index = rawIndex - typingOffset;
                      if (index == messages.length) {
                        return Padding(
                          padding: const EdgeInsets.symmetric(vertical: VoidSpacing.md),
                          child: Center(
                            child: SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(
                                strokeWidth: 1.6,
                                valueColor:
                                    AlwaysStoppedAnimation<Color>(c.inkMuted),
                              ),
                            ),
                          ),
                        );
                      }

                      final msg = messages[index];
                      final msgKey = _messageKeys.putIfAbsent(
                        msg.id,
                        () => GlobalKey(),
                      );
                      final older =
                          index + 1 < messages.length ? messages[index + 1] : null;
                      final newer = index - 1 >= 0 ? messages[index - 1] : null;

                      final showDayHeader = older == null ||
                          !ChatTimeFormat.isSameDay(older.createdAt, msg.createdAt);
                      final sameSenderAsOlder = older != null &&
                          !showDayHeader &&
                          older.senderId == msg.senderId &&
                          (msg.createdAt - older.createdAt) < 180000;
                      final sameSenderAsNewer = newer != null &&
                          ChatTimeFormat.isSameDay(newer.createdAt, msg.createdAt) &&
                          newer.senderId == msg.senderId &&
                          (newer.createdAt - msg.createdAt) < 180000;

                      final isOutgoing = msg.senderId == selfId;
                      final isSelected = _selectedMessageIds.contains(msg.id);
                      final isHighlighted = _highlightedMessageId == msg.id;
                      final replyMsg =
                          msg.replyToId != null ? byId[msg.replyToId!] : null;

                      final isCallMsg = msg.deletedAt == null &&
                          inferEffectiveMessageKind(msg.kind, msg.plaintext) ==
                              'call';
                      final callMeta = isCallMsg
                          ? CallEventMeta.tryParse(msg.plaintext)
                          : null;

                      return Column(
                        key: msgKey,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (showDayHeader)
                            Padding(
                              padding: const EdgeInsets.symmetric(
                                vertical: VoidSpacing.md,
                              ),
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: VoidSpacing.md,
                                  vertical: VoidSpacing.xs,
                                ),
                                decoration: BoxDecoration(
                                  color: c.surface1,
                                  borderRadius: VoidRadii.pillAll,
                                  border: Border.all(color: c.border),
                                ),
                                child: Text(
                                  ChatTimeFormat.daySeparator(msg.createdAt),
                                  style: VoidTypography.micro.copyWith(
                                    color: c.inkSecondary,
                                  ),
                                ),
                              ),
                            ),
                          AnimatedContainer(
                            duration: const Duration(milliseconds: 180),
                            margin: EdgeInsets.only(
                              top: sameSenderAsOlder ? 2 : VoidSpacing.sm,
                              bottom: sameSenderAsNewer ? 2 : 0,
                            ),
                            padding: _isSelecting
                                ? const EdgeInsets.symmetric(
                                    horizontal: 6,
                                    vertical: 3,
                                  )
                                : EdgeInsets.zero,
                            decoration: BoxDecoration(
                              color: isSelected
                                  ? c.inkPrimary.withValues(alpha: 0.09)
                                  : (isHighlighted
                                      ? c.inkPrimary.withValues(alpha: 0.12)
                                      : Colors.transparent),
                              borderRadius: BorderRadius.circular(14),
                            ),
                            child: callMeta != null
                                ? InkWell(
                                    borderRadius: BorderRadius.circular(16),
                                    onTap: _isSelecting
                                        ? () => _toggleSelection(msg.id)
                                        : null,
                                    child: Row(
                                      children: [
                                        if (_isSelecting)
                                          Padding(
                                            padding:
                                                const EdgeInsets.only(right: 8),
                                            child: Icon(
                                              isSelected
                                                  ? Icons.check_circle_rounded
                                                  : Icons
                                                      .radio_button_unchecked_rounded,
                                              size: 20,
                                              color: isSelected
                                                  ? c.inkPrimary
                                                  : c.inkMuted,
                                            ),
                                          ),
                                        Expanded(
                                          child: CallEventBubble(
                                            meta: callMeta,
                                            selfId: selfId,
                                            createdAtMs: msg.createdAt,
                                            onLongPress: _isSelecting
                                                ? () => _toggleSelection(msg.id)
                                                : () => _showMessageActions(
                                                      msg,
                                                      selfId,
                                                    ),
                                            onCallback: (!isGroup &&
                                                    conv?.peerUserId != null)
                                                ? () async {
                                                    final bool ok;
                                                    if (callMeta.isVideo) {
                                                      ok =
                                                          await VoidPermissionService
                                                              .ensureCameraAndMic(
                                                        context,
                                                      );
                                                    } else {
                                                      ok =
                                                          await VoidPermissionService
                                                              .ensureMicrophone(
                                                        context,
                                                      );
                                                    }
                                                    if (!ok ||
                                                        !mounted ||
                                                        conv?.peerUserId ==
                                                            null) {
                                                      return;
                                                    }
                                                    await ref
                                                        .read(
                                                          callControllerProvider
                                                              .notifier,
                                                        )
                                                        .startCall(
                                                          peer: CallPeer(
                                                            id: conv!
                                                                .peerUserId!,
                                                            username: conv
                                                                    .peerUsername ??
                                                                '',
                                                            displayName: conv
                                                                    .peerDisplayName ??
                                                                conv
                                                                    .peerUsername ??
                                                                '',
                                                            avatarUrl: conv
                                                                .peerAvatarUrl,
                                                          ),
                                                          mediaType:
                                                              callMeta.isVideo
                                                                  ? CallMediaType
                                                                      .video
                                                                  : CallMediaType
                                                                      .audio,
                                                          conversationId: widget
                                                              .conversationId,
                                                        );
                                                  }
                                                : null,
                                          ),
                                        ),
                                      ],
                                    ),
                                  )
                                : _SwipeToReplyBubble(
                              enabled: !_isSelecting &&
                                  msg.deletedAt == null &&
                                  !isCallMsg,
                              onReply: () => _beginReply(msg),
                              child: InkWell(
                                borderRadius: BorderRadius.circular(14),
                                onTap: _isSelecting
                                    ? () => _toggleSelection(msg.id)
                                    : null,
                                child: Row(
                                  crossAxisAlignment: CrossAxisAlignment.center,
                                  children: [
                                    if (_isSelecting) ...[
                                      Padding(
                                        padding: const EdgeInsets.only(right: 8),
                                        child: Icon(
                                          isSelected
                                              ? Icons.check_circle_rounded
                                              : Icons.radio_button_unchecked_rounded,
                                          size: 20,
                                          color: isSelected
                                              ? c.inkPrimary
                                              : c.inkMuted,
                                        ),
                                      ),
                                    ],
                                    Expanded(
                                      child: _MessageBubble(
                                        message: msg,
                                        replyMessage: replyMsg,
                                        replySenderLabel: replyMsg != null
                                            ? _senderNameFor(replyMsg, selfId, conv)
                                            : null,
                                        replyPreviewText: replyMsg != null
                                            ? _cleanReplyPreview(replyMsg)
                                            : null,
                                        onTapReplyQuote: replyMsg != null
                                            ? () => _scrollToMessage(replyMsg.id)
                                            : null,
                                        isOutgoing: isOutgoing,
                                        tightTop: sameSenderAsOlder,
                                        tightBottom: sameSenderAsNewer,
                                        selfId: selfId,
                                        senderDisplayName: isOutgoing
                                            ? (session?.displayName ?? 'You')
                                            : (isGroup
                                                ? 'Member'
                                                : (conv?.peerDisplayName ??
                                                    conv?.peerUsername ??
                                                    'User')),
                                        senderAvatarUrl: isOutgoing
                                            ? session?.avatarUrl
                                            : (isGroup
                                                ? null
                                                : conv?.peerAvatarUrl),
                                        httpHeaders: authHeaders,
                                        onTap: _isSelecting
                                            ? () => _toggleSelection(msg.id)
                                            : null,
                                        onLongPress: _isSelecting
                                            ? () => _toggleSelection(msg.id)
                                            : () => _showMessageActions(msg, selfId),
                                        onToggleReaction: (emoji) => unawaited(
                                          ref
                                              .read(chatRepositoryProvider)
                                              .toggleReaction(
                                                messageId: msg.id,
                                                emoji: emoji,
                                              ),
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ],
                      );
                    },
                  );
                },
              ),
            ),
            if (_uploadingMedia)
              Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(
                  horizontal: VoidSpacing.lg,
                  vertical: VoidSpacing.xs + 2,
                ),
                decoration: BoxDecoration(
                  color: c.surface1,
                  border: Border(top: BorderSide(color: c.border)),
                ),
                child: Row(
                  children: [
                    SizedBox(
                      width: 12,
                      height: 12,
                      child: CircularProgressIndicator(
                        strokeWidth: 1.5,
                        valueColor: AlwaysStoppedAnimation<Color>(c.inkSecondary),
                      ),
                    ),
                    const SizedBox(width: VoidSpacing.sm),
                    Text(
                      'Encrypting & uploading media...',
                      style: VoidTypography.micro.copyWith(color: c.inkSecondary),
                    ),
                  ],
                ),
              ),
            _buildComposer(c, selfId, conv),
          ],
        ),
      ),
    );
  }

  Widget _buildComposer(
    VoidColors c,
    String? selfId,
    LocalConversation? conv,
  ) {
    final hasText = _textController.text.trim().isNotEmpty;
    final isEditing = _editingTarget != null;
    final showCapsule = _replyTarget != null || _editingTarget != null;

    return TextFieldTapRegion(
      key: const ValueKey<String>('chat_composer_region'),
      child: Container(
        decoration: BoxDecoration(
          color: c.canvas,
          border: Border(top: BorderSide(color: c.border)),
        ),
        child: SafeArea(
          top: false,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (showCapsule)
                VoidComposerContextCapsule(
                  key: const ValueKey<String>('chat_composer_capsule'),
                  isEditing: isEditing,
                  senderLabel: isEditing
                      ? 'Editing message'
                      : _senderNameFor(_replyTarget!, selfId, conv),
                  previewText: isEditing
                      ? (_editingTarget!.plaintext ?? '')
                      : _cleanReplyPreview(_replyTarget!),
                  kind: isEditing ? 'text' : _replyTarget!.kind,
                  onDismiss: _clearComposerMode,
                ),
              Padding(
                key: const ValueKey<String>('chat_composer_bar'),
                padding: const EdgeInsets.fromLTRB(
                  VoidSpacing.sm,
                  VoidSpacing.xs + 2,
                  VoidSpacing.sm,
                  VoidSpacing.sm,
                ),
                child: _isRecording
                    ? Row(
                        children: [
                          VoidIconButton(
                            icon: Icons.delete_outline_rounded,
                            color: c.destructive,
                            tooltip: 'Cancel recording',
                            onPressed: () =>
                                unawaited(_stopAndSendRecording(cancel: true)),
                          ),
                          const SizedBox(width: VoidSpacing.xs),
                          Container(
                            width: 8,
                            height: 8,
                            decoration: BoxDecoration(
                              color: c.destructive,
                              shape: BoxShape.circle,
                            ),
                          ),
                          const SizedBox(width: VoidSpacing.sm),
                          Text(
                            'Recording  ${ChatTimeFormat.formatDuration(_recordDuration)}',
                            style:
                                VoidTypography.meta.copyWith(color: c.inkPrimary),
                          ),
                          const Spacer(),
                          VoidIconButton(
                            icon: Icons.arrow_upward_rounded,
                            backgroundColor: c.accent,
                            color: c.accentInk,
                            tooltip: 'Send voice note',
                            onPressed: () => unawaited(_stopAndSendRecording()),
                          ),
                        ],
                      )
                    : Row(
                        crossAxisAlignment: CrossAxisAlignment.center,
                        children: [
                          if (!isEditing) ...[
                            Material(
                              color: c.surface2,
                              shape: CircleBorder(
                                side: BorderSide(color: c.borderStrong, width: 1),
                              ),
                              clipBehavior: Clip.antiAlias,
                              child: InkWell(
                                canRequestFocus: false,
                                onTap: _uploadingMedia
                                    ? null
                                    : _openAttachmentSheet,
                                child: SizedBox(
                                  width: 38,
                                  height: 38,
                                  child: Tooltip(
                                    message: 'Attach',
                                    child: Icon(
                                      Icons.add_rounded,
                                      size: 20,
                                      color: _uploadingMedia
                                          ? c.inkMuted
                                          : c.inkPrimary,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                            const SizedBox(width: VoidSpacing.xs + 2),
                          ],
                          Expanded(
                            key: const ValueKey<String>('chat_composer_input'),
                            child: TextField(
                              key: const ValueKey<String>(
                                'chat_composer_text_field',
                              ),
                              controller: _textController,
                              focusNode: _composerFocusNode,
                              minLines: 1,
                              maxLines: 5,
                              textCapitalization: TextCapitalization.sentences,
                              onChanged: _onComposerChanged,
                              onTapOutside: (_) =>
                                  _dismissComposerKeyboard(onlyIfFocused: true),
                              cursorColor: c.inkPrimary,
                              style: VoidTypography.body
                                  .copyWith(color: c.inkPrimary),
                              decoration: InputDecoration(
                                hintText: isEditing ? 'Edit message' : 'Message',
                                isDense: true,
                                filled: true,
                                fillColor: c.surface2,
                                contentPadding: const EdgeInsets.symmetric(
                                  horizontal: VoidSpacing.lg,
                                  vertical: 11,
                                ),
                                suffixIcon: isEditing
                                    ? null
                                    : Padding(
                                        padding:
                                            const EdgeInsets.only(right: 6),
                                        child: GestureDetector(
                                          onTap: _uploadingMedia
                                              ? null
                                              : () => unawaited(_openGifSheet()),
                                          child: Container(
                                            padding: const EdgeInsets.symmetric(
                                              horizontal: 7,
                                              vertical: 3,
                                            ),
                                            decoration: BoxDecoration(
                                              color: c.surface1,
                                              borderRadius:
                                                  BorderRadius.circular(6),
                                              border: Border.all(
                                                color: c.borderStrong,
                                              ),
                                            ),
                                            child: Text(
                                              'GIF',
                                              style:
                                                  VoidTypography.micro.copyWith(
                                                color: c.inkPrimary,
                                                fontSize: 9,
                                                fontWeight: FontWeight.w700,
                                                letterSpacing: 0.5,
                                              ),
                                            ),
                                          ),
                                        ),
                                      ),
                                suffixIconConstraints: const BoxConstraints(
                                  minWidth: 0,
                                  minHeight: 0,
                                ),
                                border: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(22),
                                  borderSide: BorderSide(color: c.border),
                                ),
                                enabledBorder: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(22),
                                  borderSide: BorderSide(color: c.border),
                                ),
                                focusedBorder: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(22),
                                  borderSide: BorderSide(color: c.borderStrong),
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(width: VoidSpacing.xs),
                          if (hasText)
                            VoidIconButton(
                              icon: isEditing
                                  ? Icons.check_rounded
                                  : Icons.arrow_upward_rounded,
                              backgroundColor: c.accent,
                              color: c.accentInk,
                              tooltip: isEditing ? 'Save edit' : 'Send',
                              canRequestFocus: false,
                              onPressed: _sending ? null : _submitComposer,
                            )
                          else
                            GestureDetector(
                              onLongPressStart: (_) =>
                                  unawaited(_startRecording()),
                              onLongPressEnd: (_) =>
                                  unawaited(_stopAndSendRecording()),
                              child: VoidIconButton(
                                icon: Icons.mic_none_rounded,
                                tooltip: 'Tap or hold to record voice note',
                                canRequestFocus: false,
                                onPressed: () => unawaited(_startRecording()),
                              ),
                            ),
                        ],
                      ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ActionRow extends StatelessWidget {
  const _ActionRow({
    required this.icon,
    required this.label,
    required this.onTap,
    this.destructive = false,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final bool destructive;

  @override
  Widget build(BuildContext context) {
    final c = VoidColors.of(context);
    final fg = destructive ? c.destructive : c.inkPrimary;
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: VoidSpacing.lg,
          vertical: 13,
        ),
        child: Row(
          children: [
            Icon(icon, size: 20, color: fg),
            const SizedBox(width: VoidSpacing.lg),
            Text(
              label,
              style: VoidTypography.body.copyWith(
                color: fg,
                fontWeight: FontWeight.w500,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Smooth horizontal swipe right-to-left gesture to trigger reply.
class _SwipeToReplyBubble extends StatefulWidget {
  const _SwipeToReplyBubble({
    required this.enabled,
    required this.onReply,
    required this.child,
  });

  final bool enabled;
  final VoidCallback onReply;
  final Widget child;

  @override
  State<_SwipeToReplyBubble> createState() => _SwipeToReplyBubbleState();
}

class _SwipeToReplyBubbleState extends State<_SwipeToReplyBubble>
    with SingleTickerProviderStateMixin {
  static const double _maxDrag = 68.0;
  static const double _triggerThreshold = 48.0;

  late final AnimationController _resetController = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 220),
  );
  Animation<double>? _resetAnimation;
  double _dragDx = 0.0;
  bool _triggeredHaptic = false;

  @override
  void initState() {
    super.initState();
    _resetController.addListener(() {
      if (_resetAnimation != null) {
        setState(() => _dragDx = _resetAnimation!.value);
      }
    });
  }

  @override
  void dispose() {
    _resetController.dispose();
    super.dispose();
  }

  void _onDragUpdate(DragUpdateDetails details) {
    if (!widget.enabled) return;
    _resetController.stop();
    final next = (_dragDx + details.delta.dx).clamp(-_maxDrag, 0.0);
    if (next <= -_triggerThreshold && !_triggeredHaptic) {
      _triggeredHaptic = true;
      HapticFeedback.lightImpact();
    } else if (next > -_triggerThreshold && _triggeredHaptic) {
      _triggeredHaptic = false;
    }
    setState(() => _dragDx = next);
  }

  void _onDragEnd(DragEndDetails details) {
    if (!widget.enabled) return;
    if (_dragDx <= -_triggerThreshold) {
      widget.onReply();
    }
    _triggeredHaptic = false;
    _resetAnimation = Tween<double>(begin: _dragDx, end: 0.0).animate(
      CurvedAnimation(parent: _resetController, curve: Curves.easeOutCubic),
    );
    _resetController.forward(from: 0.0);
  }

  @override
  Widget build(BuildContext context) {
    final c = VoidColors.of(context);
    final progress = (-_dragDx / _triggerThreshold).clamp(0.0, 1.0);

    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      onHorizontalDragUpdate: widget.enabled ? _onDragUpdate : null,
      onHorizontalDragEnd: widget.enabled ? _onDragEnd : null,
      onHorizontalDragCancel: widget.enabled
          ? () => _onDragEnd(DragEndDetails())
          : null,
      child: Stack(
        alignment: Alignment.centerRight,
        children: [
          if (_dragDx < -2)
            Positioned(
              right: 8,
              child: Opacity(
                opacity: progress,
                child: Transform.scale(
                  scale: 0.75 + (0.25 * progress),
                  child: Container(
                    width: 30,
                    height: 30,
                    decoration: BoxDecoration(
                      color: c.surface2,
                      shape: BoxShape.circle,
                      border: Border.all(
                        color: progress >= 1.0 ? c.inkPrimary : c.borderStrong,
                      ),
                    ),
                    alignment: Alignment.center,
                    child: Icon(
                      Icons.reply_rounded,
                      size: 16,
                      color: c.inkPrimary,
                    ),
                  ),
                ),
              ),
            ),
          Transform.translate(
            offset: Offset(_dragDx, 0),
            child: widget.child,
          ),
        ],
      ),
    );
  }
}

class _MessageBubble extends StatelessWidget {
  const _MessageBubble({
    required this.message,
    required this.replyMessage,
    required this.replySenderLabel,
    required this.replyPreviewText,
    required this.onTapReplyQuote,
    required this.isOutgoing,
    required this.tightTop,
    required this.tightBottom,
    required this.selfId,
    required this.senderDisplayName,
    required this.onLongPress,
    required this.onToggleReaction,
    this.senderAvatarUrl,
    this.httpHeaders,
    this.onTap,
  });

  final LocalMessage message;
  final LocalMessage? replyMessage;
  final String? replySenderLabel;
  final String? replyPreviewText;
  final VoidCallback? onTapReplyQuote;
  final bool isOutgoing;
  final bool tightTop;
  final bool tightBottom;
  final String? selfId;
  final String senderDisplayName;
  final String? senderAvatarUrl;
  final Map<String, String>? httpHeaders;
  final VoidCallback? onTap;
  final VoidCallback onLongPress;
  final ValueChanged<String> onToggleReaction;

  @override
  Widget build(BuildContext context) {
    final c = VoidColors.of(context);
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final isDeleted = message.deletedAt != null;

    final Color bg;
    final Color fg;
    final Color metaFg;
    final Border? border;

    if (isDeleted) {
      bg = c.surface1;
      fg = c.inkMuted;
      metaFg = c.inkMuted;
      border = Border.all(color: c.border, width: 1);
    } else if (isOutgoing) {
      bg = isDark ? const Color(0xFFF0F0F0) : const Color(0xFF111111);
      fg = isDark ? const Color(0xFF0A0A0A) : const Color(0xFFFFFFFF);
      metaFg = isDark ? const Color(0xFF5C5C5C) : const Color(0xFFB3B3B3);
      border = null;
    } else {
      bg = isDark ? const Color(0xFF141414) : const Color(0xFFF2F2F2);
      fg = isDark ? const Color(0xFFF5F5F5) : const Color(0xFF0A0A0A);
      metaFg = isDark ? const Color(0xFF8E8E93) : const Color(0xFF636366);
      border = Border.all(
        color: isDark ? const Color(0xFF242424) : const Color(0xFFE4E4E4),
        width: 1,
      );
    }

    final reactions = isDeleted
        ? const <String, List<String>>{}
        : ReactionsCodec.decode(message.reactionsJson);

    final radius = BorderRadius.only(
      topLeft: Radius.circular(!isOutgoing && tightTop ? 5 : 18),
      bottomLeft: Radius.circular(
        !isOutgoing && tightBottom ? 5 : (isOutgoing ? 18 : 5),
      ),
      topRight: Radius.circular(isOutgoing && tightTop ? 5 : 18),
      bottomRight: Radius.circular(
        isOutgoing && tightBottom ? 5 : (isOutgoing ? 5 : 18),
      ),
    );

    final effectiveKind = isDeleted
        ? message.kind
        : inferEffectiveMessageKind(message.kind, message.plaintext);
    final isMedia = !isDeleted && effectiveKind == 'media';
    final isVoice = !isDeleted && effectiveKind == 'voice';
    final isFile = !isDeleted && effectiveKind == 'file';
    final isVideo = !isDeleted && effectiveKind == 'video';
    final isLocation = !isDeleted && effectiveKind == 'location';
    final isGif = !isDeleted && effectiveKind == 'gif';
    final isVisual = isMedia || isVideo || isGif;
    final isRichBlock = isVisual || isVoice || isFile || isLocation;
    final padH = isVisual ? 6.0 : (isLocation ? 8.0 : (isFile ? 10.0 : 12.0));
    final padTop = isVisual ? 6.0 : 8.0;
    final padBottom = isVisual ? 6.0 : 7.0;

    return Align(
      alignment: isOutgoing ? Alignment.centerRight : Alignment.centerLeft,
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: MediaQuery.of(context).size.width * 0.78,
        ),
        child: Column(
          crossAxisAlignment:
              isOutgoing ? CrossAxisAlignment.end : CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            GestureDetector(
              onTap: onTap,
              onLongPress: onLongPress,
              child: Container(
                padding: EdgeInsets.fromLTRB(padH, padTop, padH, padBottom),
                decoration: BoxDecoration(
                  color: bg,
                  borderRadius: radius,
                  border: border,
                ),
                child: (!isDeleted && replyMessage != null)
                    ? IntrinsicWidth(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            GestureDetector(
                              onTap: onTapReplyQuote,
                              child: Container(
                                margin: const EdgeInsets.only(bottom: 6),
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 8,
                                  vertical: 6,
                                ),
                                decoration: BoxDecoration(
                                  color: fg.withValues(alpha: 0.08),
                                  borderRadius: BorderRadius.circular(10),
                                ),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Container(
                                      width: 2.5,
                                      height: 26,
                                      decoration: BoxDecoration(
                                        color: fg.withValues(alpha: 0.55),
                                        borderRadius: VoidRadii.pillAll,
                                      ),
                                    ),
                                    const SizedBox(width: 8),
                                    Flexible(
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          Text(
                                            replySenderLabel ?? 'Reply',
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style:
                                                VoidTypography.micro.copyWith(
                                              color:
                                                  fg.withValues(alpha: 0.85),
                                              fontSize: 11,
                                              fontWeight: FontWeight.w600,
                                            ),
                                          ),
                                          Text(
                                            replyPreviewText ?? '',
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style:
                                                VoidTypography.micro.copyWith(
                                              color: metaFg,
                                              fontSize: 11,
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                            if (isMedia)
                              EncryptedImageBubble(
                                message: message,
                                isOutgoing: isOutgoing,
                              )
                            else if (isVoice)
                              VoiceNoteBubble(
                                message: message,
                                isOutgoing: isOutgoing,
                              )
                            else if (isFile)
                              FileMessageBubble(
                                message: message,
                                isOutgoing: isOutgoing,
                              )
                            else if (isVideo)
                              VideoMessageBubble(
                                message: message,
                                isOutgoing: isOutgoing,
                              )
                            else if (isLocation)
                              LocationMessageBubble(
                                message: message,
                                isOutgoing: isOutgoing,
                                senderDisplayName: senderDisplayName,
                                senderAvatarUrl: senderAvatarUrl,
                                httpHeaders: httpHeaders,
                              )
                            else if (isGif)
                              GifMessageBubble(message: message)
                            else
                              Align(
                                alignment: Alignment.centerLeft,
                                child: Text(
                                  message.plaintext ??
                                      'Encrypted on another device',
                                  style: VoidTypography.body.copyWith(
                                    color: message.plaintext == null
                                        ? metaFg
                                        : fg,
                                    fontStyle: message.plaintext == null
                                        ? FontStyle.italic
                                        : FontStyle.normal,
                                  ),
                                ),
                              ),
                            const SizedBox(height: 3),
                            Align(
                              alignment: Alignment.centerRight,
                              child: _BubbleMeta(
                                message: message,
                                isOutgoing: isOutgoing,
                                metaFg: metaFg,
                              ),
                            ),
                          ],
                        ),
                      )
                    : Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (isDeleted)
                            Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                  Icons.block_rounded,
                                  size: 13,
                                  color: c.inkMuted,
                                ),
                                const SizedBox(width: 5),
                                Text(
                                  'Message deleted',
                                  style: VoidTypography.meta.copyWith(
                                    color: c.inkMuted,
                                    fontStyle: FontStyle.italic,
                                  ),
                                ),
                              ],
                            )
                          else if (isMedia)
                            EncryptedImageBubble(
                              message: message,
                              isOutgoing: isOutgoing,
                            )
                          else if (isVoice)
                            VoiceNoteBubble(
                              message: message,
                              isOutgoing: isOutgoing,
                            )
                          else if (isFile)
                            FileMessageBubble(
                              message: message,
                              isOutgoing: isOutgoing,
                            )
                          else if (isVideo)
                            VideoMessageBubble(
                              message: message,
                              isOutgoing: isOutgoing,
                            )
                          else if (isLocation)
                            LocationMessageBubble(
                              message: message,
                              isOutgoing: isOutgoing,
                              senderDisplayName: senderDisplayName,
                              senderAvatarUrl: senderAvatarUrl,
                              httpHeaders: httpHeaders,
                            )
                          else if (isGif)
                            GifMessageBubble(message: message)
                          else
                            Align(
                              alignment: Alignment.centerLeft,
                              widthFactor: 1,
                              child: Wrap(
                                alignment: WrapAlignment.end,
                                crossAxisAlignment: WrapCrossAlignment.end,
                                spacing: 8,
                                runSpacing: 2,
                                children: [
                                  Text(
                                    message.plaintext ??
                                        'Encrypted on another device',
                                    style: VoidTypography.body.copyWith(
                                      color: message.plaintext == null
                                          ? metaFg
                                          : fg,
                                      fontStyle: message.plaintext == null
                                          ? FontStyle.italic
                                          : FontStyle.normal,
                                    ),
                                  ),
                                  _BubbleMeta(
                                    message: message,
                                    isOutgoing: isOutgoing,
                                    metaFg: metaFg,
                                  ),
                                ],
                              ),
                            ),
                          if (isDeleted || isRichBlock) ...[
                            const SizedBox(height: 3),
                            Align(
                              alignment: Alignment.centerRight,
                              widthFactor: 1,
                              child: _BubbleMeta(
                                message: message,
                                isOutgoing: isOutgoing,
                                metaFg: metaFg,
                              ),
                            ),
                          ],
                        ],
                      ),
              ),
            ),
            if (reactions.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 3),
                child: Wrap(
                  spacing: 4,
                  children: reactions.entries.map((entry) {
                    final mine = selfId != null && entry.value.contains(selfId);
                    return GestureDetector(
                      onTap: () => onToggleReaction(entry.key),
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: mine ? c.surface3 : c.surface1,
                          borderRadius: VoidRadii.pillAll,
                          border: Border.all(
                            color: mine ? c.borderStrong : c.border,
                          ),
                        ),
                        child: Text(
                          entry.value.length > 1
                              ? '${entry.key} ${entry.value.length}'
                              : entry.key,
                          style: VoidTypography.micro.copyWith(
                            color: c.inkPrimary,
                            fontSize: 11,
                          ),
                        ),
                      ),
                    );
                  }).toList(growable: false),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _BubbleMeta extends StatelessWidget {
  const _BubbleMeta({
    required this.message,
    required this.isOutgoing,
    required this.metaFg,
  });

  final LocalMessage message;
  final bool isOutgoing;
  final Color metaFg;

  @override
  Widget build(BuildContext context) {
    final c = VoidColors.of(context);
    final isDeleted = message.deletedAt != null;
    final isEdited = !isDeleted && message.editedAt != null;

    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (isEdited) ...[
          Text(
            'edited',
            style: VoidTypography.micro.copyWith(
              color: metaFg,
              fontSize: 10,
              fontStyle: FontStyle.italic,
            ),
          ),
          const SizedBox(width: 4),
        ],
        Text(
          ChatTimeFormat.bubbleTimestamp(message.createdAt),
          style: VoidTypography.micro.copyWith(
            color: metaFg,
            fontSize: 10,
          ),
        ),
        if (isOutgoing && !isDeleted) ...[
          const SizedBox(width: 3),
          _ReceiptGlyph(
            status: message.status,
            color: message.status == 'failed' ? c.destructive : metaFg,
          ),
        ],
      ],
    );
  }
}

class _ReceiptGlyph extends StatelessWidget {
  const _ReceiptGlyph({
    required this.status,
    required this.color,
  });

  final String status;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final icon = switch (status) {
      'sending' => Icons.schedule_rounded,
      'failed' => Icons.error_outline_rounded,
      'sent' => Icons.check_rounded,
      'delivered' => Icons.done_all_rounded,
      'read' || 'opened' || 'screenshotted' => Icons.done_all_rounded,
      _ => Icons.check_rounded,
    };

    final resolvedColor =
        status == 'read' || status == 'opened' ? VoidColors.of(context).online : color;

    return Icon(icon, size: 13, color: resolvedColor);
  }
}
