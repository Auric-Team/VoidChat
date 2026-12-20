import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:image_picker/image_picker.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:record/record.dart';

import '../../app/providers.dart';
import '../../app/theme/void_colors.dart';
import '../../app/theme/void_components.dart';
import '../../app/theme/void_typography.dart';
import '../../core/db/app_database.dart';
import '../../core/network/api_client.dart';
import '../../core/network/ws_client.dart';
import 'chat_models.dart';
import 'chat_repository.dart';
import 'widgets/encrypted_image_bubble.dart';
import 'widgets/voice_note_bubble.dart';

const List<String> _kQuickReactions = <String>['👍', '❤️', '😂', '😮', '😢', '🙏'];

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
  final _scrollController = ScrollController();
  final _picker = ImagePicker();
  final _recorder = AudioRecorder();

  Timer? _typingStopTimer;
  Timer? _recordDurationTimer;
  bool _isTypingSent = false;
  bool _sending = false;
  bool _uploadingMedia = false;
  bool _isRecording = false;
  bool _loadingOlder = false;
  String? _nextCursor;
  late final WsClient _ws;
  late final ActiveConversationNotifier _activeConvNotifier;

  String? _recordingPath;
  Duration _recordDuration = Duration.zero;
  LocalMessage? _replyTarget;
  LocalConversation? _conversation;
  String? _lastMarkedReadId;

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
    final ws = ref.read(wsClientProvider);
    final hasText = value.trim().isNotEmpty;

    if (hasText && !_isTypingSent) {
      _isTypingSent = true;
      ws.sendTypingStart(widget.conversationId);
    }

    _typingStopTimer?.cancel();
    if (hasText) {
      _typingStopTimer = Timer(const Duration(seconds: 3), () {
        if (!_isTypingSent) return;
        _isTypingSent = false;
        ws.sendTypingStop(widget.conversationId);
      });
    } else if (_isTypingSent) {
      _isTypingSent = false;
      ws.sendTypingStop(widget.conversationId);
    }

    setState(() {});
  }

  Future<void> _sendText() async {
    final text = _textController.text.trim();
    if (text.isEmpty || _sending) return;

    final replyId = _replyTarget?.id;
    _textController.clear();
    _typingStopTimer?.cancel();
    if (_isTypingSent) {
      _isTypingSent = false;
      ref.read(wsClientProvider).sendTypingStop(widget.conversationId);
    }
    setState(() {
      _replyTarget = null;
      _sending = true;
    });

    try {
      await ref.read(chatRepositoryProvider).sendTextMessage(
            conversationId: widget.conversationId,
            text: text,
            replyToId: replyId,
          );
    } catch (err) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              ApiClient.extractErrorMessage(err, fallback: 'Failed to send message.'),
            ),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  Future<void> _pickAndSendImage() async {
    if (_uploadingMedia) return;
    final picked = await _picker.pickImage(source: ImageSource.gallery);
    if (picked == null || !mounted) return;

    final replyId = _replyTarget?.id;
    setState(() {
      _uploadingMedia = true;
      _replyTarget = null;
    });

    try {
      await ref.read(chatRepositoryProvider).sendImageMessage(
            conversationId: widget.conversationId,
            sourceFilePath: picked.path,
            replyToId: replyId,
          );
    } catch (err) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              ApiClient.extractErrorMessage(err, fallback: 'Image upload failed.'),
            ),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _uploadingMedia = false);
    }
  }

  Future<void> _startRecording() async {
    if (_isRecording || _uploadingMedia) return;
    final allowed = await _recorder.hasPermission();
    if (!allowed) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Microphone permission required.')),
        );
      }
      return;
    }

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

    setState(() {
      _isRecording = true;
      _recordingPath = path;
      _recordDuration = Duration.zero;
    });

    _recordDurationTimer?.cancel();
    _recordDurationTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      setState(() {
        _recordDuration += const Duration(seconds: 1);
      });
    });
  }

  Future<void> _stopAndSendRecording({bool cancel = false}) async {
    if (!_isRecording) return;
    _recordDurationTimer?.cancel();
    final elapsedMs = _recordDuration.inMilliseconds;
    final stoppedPath = await _recorder.stop();
    final targetPath = stoppedPath ?? _recordingPath;

    if (mounted) {
      setState(() {
        _isRecording = false;
        _recordingPath = null;
        _recordDuration = Duration.zero;
      });
    }

    if (targetPath == null) return;
    if (cancel || elapsedMs < 400) {
      try {
        final f = File(targetPath);
        if (await f.exists()) await f.delete();
      } catch (_) {}
      return;
    }

    final replyId = _replyTarget?.id;
    setState(() {
      _uploadingMedia = true;
      _replyTarget = null;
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
        final f = File(targetPath);
        if (await f.exists()) await f.delete();
      } catch (_) {}
      if (mounted) setState(() => _uploadingMedia = false);
    }
  }

  void _showMessageActions(LocalMessage msg, String? selfId) {
    final c = VoidColors.of(context);
    final isText = msg.kind == 'text' && (msg.plaintext?.isNotEmpty ?? false);

    showModalBottomSheet<void>(
      context: context,
      builder: (ctx) => SafeArea(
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
            Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: VoidSpacing.lg,
                vertical: VoidSpacing.lg,
              ),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: _kQuickReactions.map((emoji) {
                  return InkWell(
                    borderRadius: VoidRadii.pillAll,
                    onTap: () {
                      Navigator.of(ctx).pop();
                      unawaited(
                        ref.read(chatRepositoryProvider).toggleReaction(
                              messageId: msg.id,
                              emoji: emoji,
                            ),
                      );
                    },
                    child: Container(
                      width: 44,
                      height: 44,
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        color: c.surface2,
                        shape: BoxShape.circle,
                        border: Border.all(color: c.border),
                      ),
                      child: Text(emoji, style: const TextStyle(fontSize: 20)),
                    ),
                  );
                }).toList(growable: false),
              ),
            ),
            const VoidDivider(),
            ListTile(
              leading: const Icon(Icons.reply_rounded, size: 20),
              title: const Text('Reply'),
              onTap: () {
                Navigator.of(ctx).pop();
                setState(() => _replyTarget = msg);
              },
            ),
            if (isText)
              ListTile(
                leading: const Icon(Icons.copy_rounded, size: 20),
                title: const Text('Copy text'),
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
            const SizedBox(height: VoidSpacing.sm),
          ],
        ),
      ),
    );
  }

  void _showSafetyNumberSheet(LocalConversation conv) async {
    final selfPub = await ref.read(e2eeServiceProvider).getIdentityPublicKey();
    final peerPub = conv.peerIdentityPubKey;
    if (!mounted || peerPub == null || peerPub.isEmpty) return;

    final fingerprint = await ref
        .read(e2eeServiceProvider)
        .computeSafetyFingerprint(selfPub, peerPub);
    if (!mounted) return;

    final c = VoidColors.of(context);
    showModalBottomSheet<void>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const VoidSheetHeader(
              title: 'Verify encryption',
              subtitle: 'Compare this safety number with your contact',
            ),
            Padding(
              padding: const EdgeInsets.all(VoidSpacing.xl),
              child: Container(
                padding: const EdgeInsets.all(VoidSpacing.lg),
                decoration: BoxDecoration(
                  color: c.surface2,
                  borderRadius: VoidRadii.mdAll,
                  border: Border.all(color: c.borderStrong),
                ),
                child: Text(
                  fingerprint,
                  textAlign: TextAlign.center,
                  style: VoidTypography.mono.copyWith(
                    color: c.inkPrimary,
                    fontSize: 15,
                    height: 1.7,
                  ),
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(
                VoidSpacing.xl,
                0,
                VoidSpacing.xl,
                VoidSpacing.xl,
              ),
              child: VoidButton(
                label: 'Copy safety number',
                variant: VoidButtonVariant.secondary,
                icon: Icons.copy_rounded,
                onPressed: () async {
                  await Clipboard.setData(ClipboardData(text: fingerprint));
                  if (ctx.mounted) Navigator.of(ctx).pop();
                },
              ),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = VoidColors.of(context);
    final selfId = ref.watch(authStateProvider).session?.userId;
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

    final isGroup = conv?.type == 'group';
    final title = isGroup
        ? (conv?.title ?? 'Group')
        : (conv?.peerDisplayName ?? conv?.peerUsername ?? 'Chat');
    final avatarUrl = isGroup ? conv?.avatarUrl : conv?.peerAvatarUrl;
    final isTyping = typingUsers.isNotEmpty;

    final String subtitle;
    if (isTyping) {
      subtitle = 'Typing...';
    } else if (isGroup) {
      subtitle = 'End-to-end encrypted group';
    } else if (conv?.isOnline == true) {
      subtitle = 'Online · Encrypted';
    } else {
      subtitle = 'End-to-end encrypted';
    }

    return Scaffold(
      appBar: AppBar(
        titleSpacing: 0,
        leading: VoidIconButton(
          icon: Icons.arrow_back_rounded,
          onPressed: () => context.pop(),
        ),
        title: Row(
          children: [
            VoidAvatar(
              displayName: title,
              imageUrl: avatarUrl,
              size: 36,
              isOnline: !isGroup && (conv?.isOnline ?? false),
              showOnlineIndicator: !isGroup,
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
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
        actions: [
          if (!isGroup && conv?.peerIdentityPubKey != null)
            VoidIconButton(
              icon: Icons.verified_user_outlined,
              tooltip: 'Verify safety number',
              iconSize: 19,
              onPressed: () => _showSafetyNumberSheet(conv!),
            ),
          const SizedBox(width: VoidSpacing.xs),
        ],
      ),
      body: Column(
        children: [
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
                if (messages.isEmpty) {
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

                // Mark newest incoming message read once per message ID.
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

                final byId = <String, LocalMessage>{
                  for (final m in messages) m.id: m,
                };

                return ListView.builder(
                  controller: _scrollController,
                  reverse: true,
                  padding: const EdgeInsets.symmetric(
                    horizontal: VoidSpacing.md,
                    vertical: VoidSpacing.md,
                  ),
                  itemCount: messages.length + (_loadingOlder ? 1 : 0),
                  itemBuilder: (context, index) {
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
                    final replyMsg =
                        msg.replyToId != null ? byId[msg.replyToId!] : null;

                    return Column(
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
                        Padding(
                          padding: EdgeInsets.only(
                            top: sameSenderAsOlder ? 2 : VoidSpacing.sm,
                            bottom: sameSenderAsNewer ? 2 : 0,
                          ),
                          child: _MessageBubble(
                            message: msg,
                            replyMessage: replyMsg,
                            isOutgoing: isOutgoing,
                            tightTop: sameSenderAsOlder,
                            tightBottom: sameSenderAsNewer,
                            selfId: selfId,
                            onLongPress: () => _showMessageActions(msg, selfId),
                            onToggleReaction: (emoji) => unawaited(
                              ref.read(chatRepositoryProvider).toggleReaction(
                                    messageId: msg.id,
                                    emoji: emoji,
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
          if (_replyTarget != null)
            Container(
              padding: const EdgeInsets.fromLTRB(
                VoidSpacing.lg,
                VoidSpacing.sm,
                VoidSpacing.sm,
                VoidSpacing.sm,
              ),
              decoration: BoxDecoration(
                color: c.surface1,
                border: Border(top: BorderSide(color: c.border)),
              ),
              child: Row(
                children: [
                  Container(
                    width: 2,
                    height: 28,
                    color: c.inkPrimary,
                  ),
                  const SizedBox(width: VoidSpacing.md),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          _replyTarget!.senderId == selfId
                              ? 'Replying to yourself'
                              : 'Replying to message',
                          style: VoidTypography.micro.copyWith(
                            color: c.inkPrimary,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        Text(
                          formatMessagePreview(
                            kind: _replyTarget!.kind,
                            plaintext: _replyTarget!.plaintext,
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: VoidTypography.micro.copyWith(
                            color: c.inkSecondary,
                          ),
                        ),
                      ],
                    ),
                  ),
                  VoidIconButton(
                    icon: Icons.close_rounded,
                    size: 32,
                    iconSize: 16,
                    onPressed: () => setState(() => _replyTarget = null),
                  ),
                ],
              ),
            ),
          _buildComposer(c),
        ],
      ),
    );
  }

  Widget _buildComposer(VoidColors c) {
    final hasText = _textController.text.trim().isNotEmpty;

    return SafeArea(
      top: false,
      child: Container(
        padding: const EdgeInsets.fromLTRB(
          VoidSpacing.sm,
          VoidSpacing.sm,
          VoidSpacing.sm,
          VoidSpacing.sm,
        ),
        decoration: BoxDecoration(
          color: c.canvas,
          border: Border(top: BorderSide(color: c.border)),
        ),
        child: _isRecording
            ? Row(
                children: [
                  VoidIconButton(
                    icon: Icons.delete_outline_rounded,
                    color: c.destructive,
                    onPressed: () => _stopAndSendRecording(cancel: true),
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
                    style: VoidTypography.meta.copyWith(color: c.inkPrimary),
                  ),
                  const Spacer(),
                  VoidIconButton(
                    icon: Icons.arrow_upward_rounded,
                    backgroundColor: c.accent,
                    color: c.accentInk,
                    onPressed: _stopAndSendRecording,
                  ),
                ],
              )
            : Row(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  VoidIconButton(
                    icon: Icons.add_photo_alternate_outlined,
                    tooltip: 'Send photo',
                    onPressed: _uploadingMedia ? null : _pickAndSendImage,
                  ),
                  const SizedBox(width: VoidSpacing.xs),
                  Expanded(
                    child: TextField(
                      controller: _textController,
                      minLines: 1,
                      maxLines: 5,
                      textCapitalization: TextCapitalization.sentences,
                      onChanged: _onComposerChanged,
                      cursorColor: c.inkPrimary,
                      style: VoidTypography.body.copyWith(color: c.inkPrimary),
                      decoration: InputDecoration(
                        hintText: 'Message',
                        isDense: true,
                        filled: true,
                        fillColor: c.surface2,
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: VoidSpacing.md,
                          vertical: 10,
                        ),
                        border: OutlineInputBorder(
                          borderRadius: VoidRadii.lgAll,
                          borderSide: BorderSide(color: c.border),
                        ),
                        enabledBorder: OutlineInputBorder(
                          borderRadius: VoidRadii.lgAll,
                          borderSide: BorderSide(color: c.border),
                        ),
                        focusedBorder: OutlineInputBorder(
                          borderRadius: VoidRadii.lgAll,
                          borderSide: BorderSide(color: c.borderStrong),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: VoidSpacing.xs),
                  if (hasText)
                    VoidIconButton(
                      icon: Icons.arrow_upward_rounded,
                      backgroundColor: c.accent,
                      color: c.accentInk,
                      tooltip: 'Send',
                      onPressed: _sending ? null : _sendText,
                    )
                  else
                    GestureDetector(
                      onLongPressStart: (_) => unawaited(_startRecording()),
                      onLongPressEnd: (_) => unawaited(_stopAndSendRecording()),
                      child: VoidIconButton(
                        icon: Icons.mic_none_rounded,
                        tooltip: 'Hold to record voice note',
                        onPressed: () {
                          ScaffoldMessenger.of(context).showSnackBar(
                            const SnackBar(
                              content: Text('Hold microphone to record a voice note'),
                              duration: Duration(seconds: 2),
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
}

class _MessageBubble extends StatelessWidget {
  const _MessageBubble({
    required this.message,
    required this.replyMessage,
    required this.isOutgoing,
    required this.tightTop,
    required this.tightBottom,
    required this.selfId,
    required this.onLongPress,
    required this.onToggleReaction,
  });

  final LocalMessage message;
  final LocalMessage? replyMessage;
  final bool isOutgoing;
  final bool tightTop;
  final bool tightBottom;
  final String? selfId;
  final VoidCallback onLongPress;
  final ValueChanged<String> onToggleReaction;

  @override
  Widget build(BuildContext context) {
    final c = VoidColors.of(context);
    final bg = isOutgoing ? c.bubbleOutgoing : c.bubbleIncoming;
    final fg = isOutgoing ? c.bubbleOutgoingInk : c.bubbleIncomingInk;
    final metaFg = isOutgoing ? c.bubbleOutgoingMeta : c.bubbleIncomingMeta;
    final reactions = ReactionsCodec.decode(message.reactionsJson);

    final radius = BorderRadius.only(
      topLeft: Radius.circular(
        !isOutgoing && tightTop ? VoidRadii.bubbleTight : VoidRadii.bubble,
      ),
      bottomLeft: Radius.circular(
        !isOutgoing && tightBottom ? VoidRadii.bubbleTight : VoidRadii.bubble,
      ),
      topRight: Radius.circular(
        isOutgoing && tightTop ? VoidRadii.bubbleTight : VoidRadii.bubble,
      ),
      bottomRight: Radius.circular(
        isOutgoing && tightBottom ? VoidRadii.bubbleTight : VoidRadii.bubble,
      ),
    );

    final isMedia = message.kind == 'media';
    final isVoice = message.kind == 'voice';
    final pad = isMedia ? 6.0 : 12.0;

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
              onLongPress: onLongPress,
              child: Container(
                padding: EdgeInsets.fromLTRB(pad, isMedia ? 6 : 9, pad, isMedia ? 6 : 8),
                decoration: BoxDecoration(
                  color: bg,
                  borderRadius: radius,
                  border: isOutgoing ? null : Border.all(color: c.border, width: 1),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (replyMessage != null)
                      Container(
                        width: double.infinity,
                        margin: const EdgeInsets.only(bottom: 6),
                        padding: const EdgeInsets.symmetric(
                          horizontal: VoidSpacing.sm,
                          vertical: 4,
                        ),
                        decoration: BoxDecoration(
                          color: fg.withValues(alpha: 0.08),
                          borderRadius: VoidRadii.smAll,
                          border: Border(
                            left: BorderSide(
                              color: fg.withValues(alpha: 0.45),
                              width: 2,
                            ),
                          ),
                        ),
                        child: Text(
                          formatMessagePreview(
                            kind: replyMessage!.kind,
                            plaintext: replyMessage!.plaintext,
                          ),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: VoidTypography.micro.copyWith(color: metaFg),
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
                    else
                      Align(
                        alignment: Alignment.centerLeft,
                        widthFactor: 1,
                        child: Text(
                          message.plaintext ?? 'Encrypted on another device',
                          style: VoidTypography.body.copyWith(
                            color: message.plaintext == null ? metaFg : fg,
                            fontStyle: message.plaintext == null
                                ? FontStyle.italic
                                : FontStyle.normal,
                          ),
                        ),
                      ),
                    const SizedBox(height: 3),
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          ChatTimeFormat.bubbleTimestamp(message.createdAt),
                          style: VoidTypography.micro.copyWith(
                            color: metaFg,
                            fontSize: 10,
                          ),
                        ),
                        if (isOutgoing) ...[
                          const SizedBox(width: 4),
                          _ReceiptGlyph(
                            status: message.status,
                            color: message.status == 'failed'
                                ? c.destructive
                                : metaFg,
                          ),
                        ],
                      ],
                    ),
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
