import 'dart:async';
import 'dart:io';

import 'package:camera/camera.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:image_picker/image_picker.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../../app/providers.dart';
import '../../app/router.dart';
import '../../app/theme/void_colors.dart';
import '../../app/theme/void_components.dart';
import '../../app/theme/void_typography.dart';
import '../../core/media/media_compressor.dart';
import '../../core/db/app_database.dart';
import '../../core/network/api_client.dart';
import '../../core/permissions/permission_service.dart';
import '../chats/chat_repository.dart';
import '../stories_feed/stories_feed_repository.dart';

const List<double> _kIdentityMatrix = <double>[
  1, 0, 0, 0, 0,
  0, 1, 0, 0, 0,
  0, 0, 1, 0, 0,
  0, 0, 0, 1, 0,
];

const List<String> _kFilterCategories = <String>[
  'All',
  'Monochrome',
  'Film',
  'Cinema',
  'Portrait',
  'Editorial',
  'Vintage',
  'Mood',
  'Vibrant',
  'Night',
  'Minimal',
];

Color parseFilterSwatchColor(String hex) {
  final clean = hex.trim().replaceFirst('#', '');
  if (clean.length == 6) {
    final value = int.tryParse('FF$clean', radix: 16);
    if (value != null) return Color(value);
  } else if (clean.length == 8) {
    final value = int.tryParse(clean, radix: 16);
    if (value != null) return Color(value);
  }
  return const Color(0xFF2B2B2B);
}

IconData mapFilterIcon(String key) {
  return switch (key) {
    'contrast' => Icons.contrast_rounded,
    'film' => Icons.camera_roll_outlined,
    'movie' => Icons.movie_filter_outlined,
    'face' => Icons.face_retouching_natural_rounded,
    'auto_awesome' => Icons.auto_awesome_rounded,
    'wb_sunny' => Icons.wb_sunny_outlined,
    'nights_stay' => Icons.nights_stay_outlined,
    'palette' => Icons.palette_outlined,
    'blur_on' => Icons.blur_on_rounded,
    'grain' => Icons.grain_rounded,
    'flare' => Icons.flare_rounded,
    'landscape' => Icons.landscape_outlined,
    'filter_vintage' => Icons.filter_vintage_outlined,
    'camera' => Icons.camera_outlined,
    'tonality' => Icons.tonality_rounded,
    'invert_colors' => Icons.invert_colors_rounded,
    _ => Icons.contrast_rounded,
  };
}

@immutable
class ServerFilterItem {
  const ServerFilterItem({
    required this.id,
    required this.name,
    required this.category,
    required this.description,
    required this.isDefault,
    required this.installed,
    required this.matrix,
    this.icon = 'contrast',
    this.swatchHex = '#2B2B2B',
  });

  final String id;
  final String name;
  final String category;
  final String description;
  final bool isDefault;
  final bool installed;
  final List<double> matrix;
  final String icon;
  final String swatchHex;

  Color get swatchColor => parseFilterSwatchColor(swatchHex);
  IconData get iconData => mapFilterIcon(icon);

  ServerFilterItem copyWith({bool? installed}) {
    return ServerFilterItem(
      id: id,
      name: name,
      category: category,
      description: description,
      isDefault: isDefault,
      installed: installed ?? this.installed,
      matrix: matrix,
      icon: icon,
      swatchHex: swatchHex,
    );
  }

  factory ServerFilterItem.fromJson(Map<String, dynamic> json) {
    final rawMatrix = json['matrix'] as List<dynamic>? ?? const <dynamic>[];
    final matrix = rawMatrix.length == 20
        ? rawMatrix.map((v) => (v as num).toDouble()).toList(growable: false)
        : _kIdentityMatrix;
    return ServerFilterItem(
      id: json['id'] as String,
      name: (json['name'] as String?) ?? '',
      category: (json['category'] as String?) ?? 'Monochrome',
      description: (json['description'] as String?) ?? '',
      isDefault: json['isDefault'] as bool? ?? false,
      installed: json['installed'] as bool? ?? false,
      matrix: matrix,
      icon: (json['icon'] as String?) ?? 'contrast',
      swatchHex: (json['swatchHex'] as String?) ?? '#2B2B2B',
    );
  }
}

/// Pro hardware-inspired OLED monochrome capture studio with 50 server-synced
/// 4×5 ColorMatrix filters, snap-to-center carousel, Save, Story, Feed & Send.
class CameraTabScreen extends ConsumerStatefulWidget {
  const CameraTabScreen({super.key});

  @override
  ConsumerState<CameraTabScreen> createState() => _CameraTabScreenState();
}

class _CameraTabScreenState extends ConsumerState<CameraTabScreen>
    with WidgetsBindingObserver {
  final _picker = ImagePicker();
  final _captionController = TextEditingController();
  late final PageController _filterPageController;

  List<CameraDescription> _cameras = const <CameraDescription>[];
  CameraController? _controller;
  int _selectedCameraIndex = 0;
  FlashMode _flashMode = FlashMode.off;

  bool _isCameraTabActive = false;
  bool _initializing = false;
  bool _permissionDenied = false;
  bool _capturing = false;
  bool _isVideoMode = false;
  bool _isRecordingVideo = false;
  bool _showGrid = false;
  int _timerSeconds = 0; // 0 | 3 | 10
  int _countdown = 0;
  Timer? _countdownTimer;

  bool _submitting = false;
  String? _capturedPath;
  bool _capturedIsVideo = false;
  String? _cameraError;

  List<ServerFilterItem> _allFilters = const <ServerFilterItem>[];
  String? _selectedFilterId; // null = Original

  ServerFilterItem? get _activeFilter {
    if (_selectedFilterId == null) return null;
    for (final f in _allFilters) {
      if (f.id == _selectedFilterId) return f;
    }
    return null;
  }

  @override
  void initState() {
    super.initState();
    _filterPageController = PageController(viewportFraction: 0.22);
    WidgetsBinding.instance.addObserver(this);
    _isCameraTabActive = ref.read(activeTabIndexProvider) == 2;
    unawaited(_loadFilters());
    if (_isCameraTabActive) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _isCameraTabActive) unawaited(_initCamera());
      });
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _countdownTimer?.cancel();
    _filterPageController.dispose();
    _captionController.dispose();
    unawaited(_controller?.dispose());
    super.dispose();
  }

  Future<void> _loadFilters() async {
    try {
      final res =
          await ref.read(apiClientProvider).get<Map<String, dynamic>>('/api/filters');
      final raw = res.data?['filters'] as List<dynamic>? ?? const <dynamic>[];
      final items = raw
          .whereType<Map<String, dynamic>>()
          .map(ServerFilterItem.fromJson)
          .toList(growable: false);
      if (mounted) setState(() => _allFilters = items);
    } catch (_) {
      // Keep studio usable offline with Original filter.
    }
  }

  Future<void> _releaseCamera() async {
    _countdownTimer?.cancel();
    final controller = _controller;
    _controller = null;
    if (controller != null) {
      await controller.dispose();
    }
    if (mounted) setState(() => _countdown = 0);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final controller = _controller;
    if (state == AppLifecycleState.inactive) {
      if (controller != null && controller.value.isInitialized) {
        unawaited(_releaseCamera());
      }
    } else if (state == AppLifecycleState.resumed &&
        _isCameraTabActive &&
        _capturedPath == null &&
        _controller == null) {
      unawaited(_initCamera());
    }
  }

  Future<void> _initCamera() async {
    if (_initializing) return;
    setState(() {
      _initializing = true;
      _cameraError = null;
      _permissionDenied = false;
    });

    final bool granted;
    if (_isVideoMode) {
      granted = await VoidPermissionService.ensureCameraAndMic(context);
    } else {
      granted = await VoidPermissionService.ensureCamera(context);
    }
    if (!mounted || !_isCameraTabActive) {
      if (mounted) setState(() => _initializing = false);
      return;
    }
    if (!granted) {
      setState(() {
        _initializing = false;
        _permissionDenied = true;
      });
      return;
    }

    try {
      if (_cameras.isEmpty) {
        _cameras = await availableCameras();
      }
      if (_cameras.isEmpty) {
        setState(() {
          _initializing = false;
          _cameraError = 'No camera detected on this device.';
        });
        return;
      }

      final old = _controller;
      _controller = null;
      await old?.dispose();

      final camera = _cameras[_selectedCameraIndex % _cameras.length];
      final next = CameraController(
        camera,
        ResolutionPreset.high,
        enableAudio: _isVideoMode,
      );
      await next.initialize();
      if (!mounted || !_isCameraTabActive) {
        await next.dispose();
        if (mounted) setState(() => _initializing = false);
        return;
      }
      await next.setFlashMode(_flashMode);

      if (!mounted || !_isCameraTabActive) {
        await next.dispose();
        if (mounted) setState(() => _initializing = false);
        return;
      }
      setState(() {
        _controller = next;
        _initializing = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _initializing = false;
        _cameraError = 'Unable to open camera preview.';
      });
    }
  }

  Future<void> _flipCamera() async {
    if (_cameras.length < 2 || _isRecordingVideo) return;
    HapticFeedback.selectionClick();
    _selectedCameraIndex = (_selectedCameraIndex + 1) % _cameras.length;
    await _initCamera();
  }

  Future<void> _cycleFlash() async {
    final controller = _controller;
    if (controller == null || !controller.value.isInitialized) return;
    final next = switch (_flashMode) {
      FlashMode.off => FlashMode.auto,
      FlashMode.auto => FlashMode.torch,
      _ => FlashMode.off,
    };
    try {
      await controller.setFlashMode(next);
      if (mounted) setState(() => _flashMode = next);
    } catch (_) {}
  }

  void _cycleTimer() {
    HapticFeedback.selectionClick();
    setState(() {
      _timerSeconds = switch (_timerSeconds) {
        0 => 3,
        3 => 10,
        _ => 0,
      };
    });
  }

  void _syncFilterCarouselPosition() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_filterPageController.hasClients) return;
      final installed =
          _allFilters.where((f) => f.installed).toList(growable: false);
      var targetIndex = 0;
      if (_selectedFilterId != null) {
        final idx = installed.indexWhere((f) => f.id == _selectedFilterId);
        targetIndex = idx >= 0 ? idx + 1 : 0;
      }
      final current = _filterPageController.page?.round() ?? 0;
      if (current != targetIndex) {
        _filterPageController.jumpToPage(targetIndex);
      }
    });
  }

  Future<void> _switchMode(bool video) async {
    if (_isVideoMode == video || _isRecordingVideo) return;
    HapticFeedback.selectionClick();
    setState(() => _isVideoMode = video);
    if (!video) _syncFilterCarouselPosition();
    await _initCamera();
  }

  void _onShutterPressed() {
    if (_isVideoMode) {
      if (_isRecordingVideo) {
        unawaited(_stopVideoCapture());
      } else {
        unawaited(_startVideoCapture());
      }
      return;
    }

    if (_capturing || _countdown > 0) return;
    if (_timerSeconds == 0) {
      unawaited(_capturePhoto());
      return;
    }

    setState(() => _countdown = _timerSeconds);
    _countdownTimer?.cancel();
    _countdownTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (!mounted) {
        timer.cancel();
        return;
      }
      if (_countdown <= 1) {
        timer.cancel();
        setState(() => _countdown = 0);
        unawaited(_capturePhoto());
      } else {
        HapticFeedback.selectionClick();
        setState(() => _countdown--);
      }
    });
  }

  Future<void> _capturePhoto() async {
    final controller = _controller;
    if (controller == null || !controller.value.isInitialized || _capturing) {
      return;
    }
    setState(() => _capturing = true);
    try {
      HapticFeedback.mediumImpact();
      final shot = await controller.takePicture();
      String finalPath = shot.path;

      // Bake the exact 20-element ColorMatrix filter into the captured JPEG.
      final active = _activeFilter;
      if (active != null && active.matrix.length == 20) {
        final rawBytes = await File(shot.path).readAsBytes();
        final baked = await MediaCompressor.applyColorMatrixToImage(
          rawBytes,
          active.matrix,
          quality: 88,
        );
        final outFile = File(
          '${shot.path}_${active.id}.jpg',
        );
        await outFile.writeAsBytes(baked, flush: true);
        finalPath = outFile.path;
      }

      if (!mounted) return;
      setState(() {
        _capturedPath = finalPath;
        _capturedIsVideo = false;
        _capturing = false;
      });
    } catch (_) {
      if (mounted) {
        setState(() => _capturing = false);
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Capture failed. Try again.')),
        );
      }
    }
  }

  Future<void> _startVideoCapture() async {
    final controller = _controller;
    if (controller == null || !controller.value.isInitialized) return;
    try {
      HapticFeedback.mediumImpact();
      await controller.startVideoRecording();
      if (mounted) setState(() => _isRecordingVideo = true);
    } catch (_) {}
  }

  Future<void> _stopVideoCapture() async {
    final controller = _controller;
    if (controller == null || !_isRecordingVideo) return;
    try {
      HapticFeedback.mediumImpact();
      final shot = await controller.stopVideoRecording();
      if (!mounted) return;
      setState(() {
        _isRecordingVideo = false;
        _capturedPath = shot.path;
        _capturedIsVideo = true;
      });
    } catch (_) {
      if (mounted) setState(() => _isRecordingVideo = false);
    }
  }

  Future<void> _pickFromGallery() async {
    final ok = await VoidPermissionService.ensureGallery(context);
    if (!ok || !mounted) return;
    final picked = await _picker.pickImage(source: ImageSource.gallery);
    if (picked == null || !mounted) return;
    setState(() {
      _capturedPath = picked.path;
      _capturedIsVideo = false;
    });
  }

  void _discardCapture() {
    _captionController.clear();
    setState(() {
      _capturedPath = null;
      _capturedIsVideo = false;
    });
    if (!_isVideoMode) _syncFilterCarouselPosition();
    if (_controller == null && _isCameraTabActive) unawaited(_initCamera());
  }

  Future<void> _postToStory() async {
    final path = _capturedPath;
    if (path == null || _submitting || _capturedIsVideo) return;
    setState(() => _submitting = true);
    try {
      await ref.read(storiesFeedRepositoryProvider).createStory(
            imagePath: path,
            caption: _captionController.text,
          );
      ref.invalidate(storyGroupsProvider);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Posted to your 24h story')),
      );
      _discardCapture();
      context.go('/feed');
    } catch (err) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(ApiClient.extractErrorMessage(err))),
        );
      }
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  Future<void> _postToFeed() async {
    final path = _capturedPath;
    if (path == null || _submitting || _capturedIsVideo) return;
    setState(() => _submitting = true);
    try {
      final post = await ref.read(storiesFeedRepositoryProvider).createPost(
            imagePath: path,
            caption: _captionController.text,
          );
      ref.read(feedPostsProvider.notifier).prependPost(post);
      ref.invalidate(userPostsProvider(post.userId));
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Published to feed')),
      );
      _discardCapture();
      context.go('/feed');
    } catch (err) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(ApiClient.extractErrorMessage(err))),
        );
      }
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  Future<void> _saveLocally() async {
    final path = _capturedPath;
    if (path == null || _submitting) return;
    setState(() => _submitting = true);
    try {
      final docs = await getApplicationDocumentsDirectory();
      final saveDir = Directory(p.join(docs.path, 'voidchat_media'));
      if (!saveDir.existsSync()) await saveDir.create(recursive: true);
      final ext = _capturedIsVideo ? 'mp4' : 'jpg';
      final target = File(
        p.join(saveDir.path, 'capture_${DateTime.now().millisecondsSinceEpoch}.$ext'),
      );
      await File(path).copy(target.path);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Saved to VoidChat gallery')),
        );
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Could not save capture.')),
        );
      }
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  Future<void> _sendCaptureToChat() async {
    final path = _capturedPath;
    if (path == null || _submitting) return;

    final selectedConv = await showModalBottomSheet<LocalConversation>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => Consumer(
        builder: (ctx, sheetRef, _) {
          final c = VoidColors.of(ctx);
          final convsAsync = sheetRef.watch(conversationsStreamProvider);
          final authHeaders = sheetRef.watch(authHeadersProvider).asData?.value;
          return SafeArea(
            top: false,
            child: SizedBox(
              height: MediaQuery.of(ctx).size.height * 0.62,
              child: Column(
                children: [
                  VoidSheetHeader(
                    title: 'Send to chat',
                    subtitle: _capturedIsVideo
                        ? 'Encrypted video message'
                        : 'Encrypted photo message',
                  ),
                  Expanded(
                    child: convsAsync.when(
                      loading: () => const Center(
                        child: CircularProgressIndicator(strokeWidth: 1.8),
                      ),
                      error: (_, _) => Center(
                        child: Text(
                          'Unable to load chats.',
                          style: VoidTypography.meta.copyWith(color: c.inkMuted),
                        ),
                      ),
                      data: (conversations) {
                        final seen = <String>{};
                        final deduped = conversations
                            .where((item) => seen.add(item.id))
                            .toList(growable: false);
                        if (deduped.isEmpty) {
                          return Center(
                            child: Text(
                              'No chats available yet.',
                              style: VoidTypography.meta.copyWith(
                                color: c.inkMuted,
                              ),
                            ),
                          );
                        }
                        return ListView.separated(
                          itemCount: deduped.length,
                          separatorBuilder: (_, _) =>
                              const VoidDivider(indent: 68),
                          itemBuilder: (_, index) {
                            final conv = deduped[index];
                            final isGroup = conv.type == 'group';
                            final name = isGroup
                                ? (conv.title ?? 'Group')
                                : (conv.peerDisplayName ??
                                    conv.peerUsername ??
                                    'Direct message');
                            final avatar =
                                isGroup ? conv.avatarUrl : conv.peerAvatarUrl;
                            return ListTile(
                              leading: VoidAvatar(
                                displayName: name,
                                imageUrl: avatar,
                                httpHeaders: authHeaders,
                                size: 40,
                                isGroup: isGroup,
                                showOnlineIndicator: false,
                              ),
                              title: Text(name),
                              subtitle: Text(
                                isGroup
                                    ? 'Group chat'
                                    : (conv.peerUsername != null
                                        ? '@${conv.peerUsername}'
                                        : 'Direct message'),
                              ),
                              trailing: Icon(
                                Icons.send_rounded,
                                size: 18,
                                color: c.inkPrimary,
                              ),
                              onTap: () => Navigator.of(ctx).pop(conv),
                            );
                          },
                        );
                      },
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
    if (selectedConv == null || !mounted) return;

    setState(() => _submitting = true);
    try {
      final repo = ref.read(chatRepositoryProvider);
      if (_capturedIsVideo) {
        await repo.sendVideoMessage(
          conversationId: selectedConv.id,
          videoFilePath: path,
          fileName: p.basename(path),
        );
      } else {
        await repo.sendImageMessage(
          conversationId: selectedConv.id,
          sourceFilePath: path,
          caption: _captionController.text.trim().isEmpty
              ? null
              : _captionController.text.trim(),
        );
      }
      if (!mounted) return;
      final destName = selectedConv.type == 'group'
          ? (selectedConv.title ?? 'group')
          : (selectedConv.peerDisplayName ?? selectedConv.peerUsername ?? 'chat');
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Sent to $destName')),
      );
      _discardCapture();
      context.push('/chat/${selectedConv.id}');
    } catch (err) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(ApiClient.extractErrorMessage(err))),
        );
      }
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  void _openFilterStore() {
    var activeCategory = 'All';
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheetState) {
          final c = VoidColors.of(ctx);
          final installedCount = _allFilters.where((f) => f.installed).length;
          final visible = activeCategory == 'All'
              ? _allFilters
              : _allFilters
                  .where(
                    (f) =>
                        f.category.toLowerCase() ==
                        activeCategory.toLowerCase(),
                  )
                  .toList(growable: false);

          return SafeArea(
            top: false,
            child: SizedBox(
              height: MediaQuery.of(ctx).size.height * 0.78,
              child: Column(
                children: [
                  VoidSheetHeader(
                    title: 'Filter Studio',
                    subtitle:
                        '${_allFilters.length} curated 4×5 color grades · $installedCount installed',
                  ),
                  SizedBox(
                    height: 38,
                    child: ListView.separated(
                      scrollDirection: Axis.horizontal,
                      padding: const EdgeInsets.symmetric(
                        horizontal: VoidSpacing.lg,
                      ),
                      itemCount: _kFilterCategories.length,
                      separatorBuilder: (_, _) => const SizedBox(width: 6),
                      itemBuilder: (_, idx) {
                        final cat = _kFilterCategories[idx];
                        final selected = activeCategory == cat;
                        return GestureDetector(
                          onTap: () {
                            HapticFeedback.selectionClick();
                            setSheetState(() => activeCategory = cat);
                          },
                          child: Container(
                            padding: const EdgeInsets.symmetric(horizontal: 12),
                            alignment: Alignment.center,
                            decoration: BoxDecoration(
                              color: selected ? c.accent : c.surface2,
                              borderRadius: VoidRadii.pillAll,
                              border: Border.all(
                                color: selected ? c.accent : c.border,
                              ),
                            ),
                            child: Text(
                              cat,
                              style: VoidTypography.micro.copyWith(
                                color:
                                    selected ? c.accentInk : c.inkSecondary,
                                fontWeight: selected
                                    ? FontWeight.w700
                                    : FontWeight.w500,
                                fontSize: 11,
                              ),
                            ),
                          ),
                        );
                      },
                    ),
                  ),
                  const SizedBox(height: VoidSpacing.sm),
                  const VoidDivider(),
                  Expanded(
                    child: visible.isEmpty
                        ? Center(
                            child: Text(
                              _allFilters.isEmpty
                                  ? 'Connect to load server filters.'
                                  : 'No filters in $activeCategory.',
                              style: VoidTypography.meta.copyWith(
                                color: c.inkMuted,
                              ),
                            ),
                          )
                        : ListView.separated(
                            itemCount: visible.length,
                            separatorBuilder: (_, _) =>
                                const VoidDivider(indent: 72),
                            itemBuilder: (_, index) {
                              final f = visible[index];
                              return ListTile(
                                leading: ClipRRect(
                                  borderRadius: BorderRadius.circular(22),
                                  child: ColorFiltered(
                                    colorFilter: ColorFilter.matrix(f.matrix),
                                    child: Container(
                                      width: 44,
                                      height: 44,
                                      decoration: BoxDecoration(
                                        color: f.swatchColor,
                                        shape: BoxShape.circle,
                                        border: Border.all(
                                          color: Colors.white24,
                                        ),
                                      ),
                                      alignment: Alignment.center,
                                      child: Icon(
                                        f.iconData,
                                        color: Colors.white,
                                        size: 20,
                                      ),
                                    ),
                                  ),
                                ),
                                title: Row(
                                  children: [
                                    Flexible(
                                      child: Text(
                                        f.name,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                    ),
                                    const SizedBox(width: 6),
                                    Text(
                                      f.category.toUpperCase(),
                                      style: VoidTypography.micro.copyWith(
                                        color: c.inkMuted,
                                        fontSize: 9,
                                        letterSpacing: 0.6,
                                      ),
                                    ),
                                  ],
                                ),
                                subtitle: Text(
                                  f.description,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                                trailing: f.isDefault
                                    ? Container(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 8,
                                          vertical: 4,
                                        ),
                                        decoration: BoxDecoration(
                                          color: c.surface2,
                                          borderRadius: VoidRadii.pillAll,
                                          border: Border.all(color: c.border),
                                        ),
                                        child: Text(
                                          'DEFAULT',
                                          style: VoidTypography.micro.copyWith(
                                            color: c.inkMuted,
                                            fontSize: 9,
                                            fontWeight: FontWeight.w600,
                                          ),
                                        ),
                                      )
                                    : VoidButton(
                                        label: f.installed ? 'Remove' : 'Install',
                                        variant: f.installed
                                            ? VoidButtonVariant.secondary
                                            : VoidButtonVariant.primary,
                                        compact: true,
                                        expanded: false,
                                        onPressed: () async {
                                          try {
                                            final api = ref.read(apiClientProvider);
                                            if (f.installed) {
                                              await api.delete<Map<String, dynamic>>(
                                                '/api/filters/${f.id}/uninstall',
                                              );
                                            } else {
                                              await api.post<Map<String, dynamic>>(
                                                '/api/filters/${f.id}/install',
                                              );
                                            }
                                            final nextInstalled = !f.installed;
                                            final updated = _allFilters
                                                .map(
                                                  (item) => item.id == f.id
                                                      ? item.copyWith(
                                                          installed: nextInstalled,
                                                        )
                                                      : item,
                                                )
                                                .toList(growable: false);
                                            if (mounted) {
                                              setState(() {
                                                _allFilters = updated;
                                                if (!nextInstalled &&
                                                    _selectedFilterId == f.id) {
                                                  _selectedFilterId = null;
                                                }
                                              });
                                              _syncFilterCarouselPosition();
                                            }
                                            setSheetState(() {});
                                          } catch (_) {}
                                        },
                                      ),
                              );
                            },
                          ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    ref.listen<int>(activeTabIndexProvider, (prev, next) {
      final nowActive = next == 2;
      if (nowActive == _isCameraTabActive) return;
      _isCameraTabActive = nowActive;
      if (nowActive && _capturedPath == null) {
        unawaited(_initCamera());
      } else if (!nowActive) {
        unawaited(_releaseCamera());
      }
    });

    if (_capturedPath != null) {
      return _buildPreview(_capturedPath!);
    }

    final installedFilters =
        _allFilters.where((f) => f.installed).toList(growable: false);
    final flashIcon = switch (_flashMode) {
      FlashMode.auto => Icons.flash_auto_rounded,
      FlashMode.torch => Icons.flash_on_rounded,
      _ => Icons.flash_off_rounded,
    };

    return Scaffold(
      backgroundColor: Colors.black,
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(
            VoidSpacing.md,
            VoidSpacing.sm,
            VoidSpacing.md,
            VoidSpacing.md,
          ),
          child: Column(
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Row(
                    children: [
                      VoidIconButton(
                        icon: flashIcon,
                        bordered: true,
                        size: 38,
                        color: Colors.white,
                        backgroundColor: const Color(0xFF121212),
                        onPressed: _cycleFlash,
                      ),
                      const SizedBox(width: 8),
                      VoidIconButton(
                        icon: _showGrid
                            ? Icons.grid_on_rounded
                            : Icons.grid_off_rounded,
                        bordered: true,
                        size: 38,
                        color: _showGrid ? Colors.white : const Color(0xFF8E8E93),
                        backgroundColor: const Color(0xFF121212),
                        onPressed: () => setState(() => _showGrid = !_showGrid),
                      ),
                    ],
                  ),
                  GestureDetector(
                    onTap: _cycleTimer,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 6,
                      ),
                      decoration: BoxDecoration(
                        color: const Color(0xFF121212),
                        borderRadius: VoidRadii.pillAll,
                        border: Border.all(color: const Color(0xFF262626)),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Icon(
                            Icons.timer_outlined,
                            size: 13,
                            color: Color(0xFFCFCFCF),
                          ),
                          const SizedBox(width: 4),
                          Text(
                            _timerSeconds == 0 ? 'OFF' : '${_timerSeconds}S',
                            style: VoidTypography.micro.copyWith(
                              color: Colors.white,
                              fontSize: 10,
                              letterSpacing: 0.8,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  Row(
                    children: [
                      VoidIconButton(
                        icon: Icons.tune_rounded,
                        bordered: true,
                        size: 38,
                        color: Colors.white,
                        backgroundColor: const Color(0xFF121212),
                        tooltip: 'Filter Store',
                        onPressed: _openFilterStore,
                      ),
                      const SizedBox(width: 8),
                      VoidIconButton(
                        icon: Icons.cameraswitch_outlined,
                        bordered: true,
                        size: 38,
                        color: Colors.white,
                        backgroundColor: const Color(0xFF121212),
                        onPressed: _cameras.length > 1 ? _flipCamera : null,
                      ),
                    ],
                  ),
                ],
              ),
              const SizedBox(height: VoidSpacing.md),
              Expanded(
                child: ClipRRect(
                  borderRadius: VoidRadii.lgAll,
                  child: GestureDetector(
                    onHorizontalDragEnd: _isVideoMode
                        ? null
                        : (details) {
                            final vx = details.primaryVelocity ?? 0;
                            if (vx.abs() < 120) return;
                            final total = installedFilters.length + 1;
                            final current = _filterPageController.hasClients
                                ? (_filterPageController.page?.round() ?? 0)
                                : 0;
                            final target = vx < 0
                                ? (current + 1).clamp(0, total - 1)
                                : (current - 1).clamp(0, total - 1);
                            if (target != current) {
                              unawaited(
                                _filterPageController.animateToPage(
                                  target,
                                  duration: const Duration(milliseconds: 220),
                                  curve: Curves.easeOutCubic,
                                ),
                              );
                            }
                          },
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        Container(
                          color: const Color(0xFF090909),
                          child: _buildCameraSurface(),
                        ),
                        if (_showGrid) const _RuleOfThirdsGrid(),
                        if (_countdown > 0)
                          Center(
                            child: Text(
                              '$_countdown',
                              style: VoidTypography.display.copyWith(
                                color: Colors.white,
                                fontSize: 64,
                              ),
                            ),
                          ),
                        if (_isRecordingVideo)
                          Positioned(
                            top: 12,
                            left: 12,
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 8,
                                vertical: 4,
                              ),
                              decoration: BoxDecoration(
                                color: const Color(0xCC000000),
                                borderRadius: VoidRadii.pillAll,
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Container(
                                    width: 7,
                                    height: 7,
                                    decoration: BoxDecoration(
                                      color: VoidColors.dark.destructive,
                                      shape: BoxShape.circle,
                                    ),
                                  ),
                                  const SizedBox(width: 5),
                                  Text(
                                    'REC',
                                    style: VoidTypography.micro.copyWith(
                                      color: Colors.white,
                                      fontSize: 10,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
              const SizedBox(height: VoidSpacing.sm),
              if (!_isVideoMode) _buildFilterCarousel(installedFilters),
              const SizedBox(height: VoidSpacing.sm),
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  _ModeLabel(
                    label: 'PHOTO',
                    active: !_isVideoMode,
                    onTap: () => unawaited(_switchMode(false)),
                  ),
                  const SizedBox(width: VoidSpacing.xl),
                  _ModeLabel(
                    label: 'VIDEO',
                    active: _isVideoMode,
                    onTap: () => unawaited(_switchMode(true)),
                  ),
                ],
              ),
              const SizedBox(height: VoidSpacing.md),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                children: [
                  VoidIconButton(
                    icon: Icons.photo_library_outlined,
                    bordered: true,
                    size: 46,
                    color: Colors.white,
                    backgroundColor: const Color(0xFF141414),
                    onPressed: _pickFromGallery,
                  ),
                  GestureDetector(
                    onTap: _onShutterPressed,
                    child: Container(
                      width: 72,
                      height: 72,
                      padding: const EdgeInsets.all(4),
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        border: Border.all(color: Colors.white, width: 2.5),
                      ),
                      child: AnimatedContainer(
                        duration: const Duration(milliseconds: 160),
                        margin: _isRecordingVideo
                            ? const EdgeInsets.all(14)
                            : EdgeInsets.zero,
                        decoration: BoxDecoration(
                          color: _isVideoMode
                              ? VoidColors.dark.destructive
                              : (_capturing ? Colors.white54 : Colors.white),
                          borderRadius: BorderRadius.circular(
                            _isRecordingVideo ? 8 : 99,
                          ),
                        ),
                      ),
                    ),
                  ),
                  VoidIconButton(
                    icon: Icons.auto_awesome_outlined,
                    bordered: true,
                    size: 46,
                    color: Colors.white,
                    backgroundColor: const Color(0xFF141414),
                    tooltip: 'Filter Store',
                    onPressed: _openFilterStore,
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildCameraSurface() {
    final controller = _controller;
    if (_permissionDenied || _cameraError != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(VoidSpacing.xxl),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(
                Icons.camera_alt_outlined,
                size: 32,
                color: Color(0xFF8E8E93),
              ),
              const SizedBox(height: VoidSpacing.md),
              Text(
                _permissionDenied ? 'Camera access required' : _cameraError!,
                style: VoidTypography.title.copyWith(
                  color: const Color(0xFFF5F5F5),
                ),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: VoidSpacing.lg),
              VoidButton(
                label: 'Enable camera',
                expanded: false,
                compact: true,
                onPressed: _initCamera,
              ),
            ],
          ),
        ),
      );
    }

    if (_initializing || controller == null || !controller.value.isInitialized) {
      return const Center(
        child: CircularProgressIndicator(
          strokeWidth: 1.8,
          valueColor: AlwaysStoppedAnimation<Color>(Colors.white70),
        ),
      );
    }

    final activeFilter = _activeFilter;
    Widget preview = LayoutBuilder(
      builder: (context, constraints) {
        final aspect = controller.value.aspectRatio;
        return FittedBox(
          fit: BoxFit.cover,
          child: SizedBox(
            width: constraints.maxWidth,
            height: constraints.maxWidth * aspect,
            child: CameraPreview(controller),
          ),
        );
      },
    );

    if (activeFilter != null && !_isVideoMode) {
      preview = ColorFiltered(
        colorFilter: ColorFilter.matrix(activeFilter.matrix),
        child: preview,
      );
    }
    return preview;
  }

  Widget _buildFilterCarousel(List<ServerFilterItem> installedFilters) {
    final total = installedFilters.length + 1; // index 0 = Original
    final active = _activeFilter;
    final activeLabel = active?.name.toUpperCase() ?? 'ORIGINAL';

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          activeLabel,
          style: VoidTypography.micro.copyWith(
            color: const Color(0xFFD1D1D1),
            fontSize: 10,
            fontWeight: FontWeight.w700,
            letterSpacing: 1.4,
          ),
        ),
        const SizedBox(height: 6),
        SizedBox(
          height: 62,
          child: PageView.builder(
            controller: _filterPageController,
            itemCount: total,
            onPageChanged: (index) {
              HapticFeedback.selectionClick();
              setState(() {
                _selectedFilterId =
                    index == 0 ? null : installedFilters[index - 1].id;
              });
            },
            itemBuilder: (_, index) {
              final filter = index == 0 ? null : installedFilters[index - 1];
              final isSelected = index == 0
                  ? _selectedFilterId == null
                  : _selectedFilterId == filter?.id;
              return AnimatedBuilder(
                animation: _filterPageController,
                builder: (_, _) {
                  double page = 0;
                  if (_filterPageController.hasClients &&
                      _filterPageController.position.haveDimensions) {
                    page = _filterPageController.page ?? 0;
                  }
                  final dist = (page - index).abs().clamp(0.0, 2.0);
                  final size = 54.0 - (dist * 8.0).clamp(0.0, 14.0);
                  final opacity = (1.0 - dist * 0.28).clamp(0.42, 1.0);
                  return Center(
                    child: GestureDetector(
                      onTap: () {
                        unawaited(
                          _filterPageController.animateToPage(
                            index,
                            duration: const Duration(milliseconds: 220),
                            curve: Curves.easeOutCubic,
                          ),
                        );
                      },
                      child: Opacity(
                        opacity: opacity,
                        child: Container(
                          width: size,
                          height: size,
                          padding: EdgeInsets.all(isSelected ? 3 : 1.5),
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            border: Border.all(
                              color: isSelected
                                  ? Colors.white
                                  : const Color(0xFF3A3A3A),
                              width: isSelected ? 2 : 1,
                            ),
                          ),
                          child: Container(
                            decoration: BoxDecoration(
                              color: filter?.swatchColor ??
                                  const Color(0xFF1A1A1A),
                              shape: BoxShape.circle,
                            ),
                            alignment: Alignment.center,
                            child: Icon(
                              filter?.iconData ?? Icons.camera_outlined,
                              color: Colors.white,
                              size: isSelected ? 22 : 18,
                            ),
                          ),
                        ),
                      ),
                    ),
                  );
                },
              );
            },
          ),
        ),
      ],
    );
  }

  Widget _buildPreview(String path) {
    return Scaffold(
      backgroundColor: Colors.black,
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(VoidSpacing.lg),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  GestureDetector(
                    onTap: _submitting ? null : _saveLocally,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 8,
                      ),
                      decoration: BoxDecoration(
                        color: const Color(0xFF141414),
                        borderRadius: VoidRadii.pillAll,
                        border: Border.all(color: const Color(0xFF303030)),
                      ),
                      child: const Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.download_rounded,
                            size: 16,
                            color: Colors.white,
                          ),
                          SizedBox(width: 6),
                          Text(
                            'Save',
                            style: TextStyle(
                              color: Colors.white,
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  const Spacer(),
                  if (_submitting) ...[
                    const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(
                        strokeWidth: 1.8,
                        valueColor: AlwaysStoppedAnimation<Color>(Colors.white),
                      ),
                    ),
                    const SizedBox(width: 10),
                  ],
                  VoidIconButton(
                    icon: Icons.close_rounded,
                    bordered: true,
                    color: Colors.white,
                    backgroundColor: const Color(0xFF141414),
                    tooltip: 'Discard',
                    onPressed: _submitting ? null : _discardCapture,
                  ),
                ],
              ),
              const SizedBox(height: VoidSpacing.md),
              Expanded(
                child: ClipRRect(
                  borderRadius: VoidRadii.lgAll,
                  child: _capturedIsVideo
                      ? Container(
                          color: const Color(0xFF0E0E0E),
                          alignment: Alignment.center,
                          child: const Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                Icons.videocam_rounded,
                                size: 42,
                                color: Colors.white70,
                              ),
                              SizedBox(height: 8),
                              Text(
                                'Video recorded',
                                style: TextStyle(color: Colors.white),
                              ),
                            ],
                          ),
                        )
                      : Image.file(
                          File(path),
                          fit: BoxFit.contain,
                        ),
                ),
              ),
              if (!_capturedIsVideo) ...[
                const SizedBox(height: VoidSpacing.md),
                VoidTextField(
                  controller: _captionController,
                  hint: 'Add a caption...',
                  enabled: !_submitting,
                ),
              ],
              const SizedBox(height: VoidSpacing.md),
              Row(
                children: [
                  if (!_capturedIsVideo) ...[
                    Expanded(
                      child: VoidButton(
                        label: 'Story',
                        variant: VoidButtonVariant.secondary,
                        compact: true,
                        onPressed: _submitting ? null : _postToStory,
                      ),
                    ),
                    const SizedBox(width: VoidSpacing.sm),
                    Expanded(
                      child: VoidButton(
                        label: 'Feed',
                        variant: VoidButtonVariant.secondary,
                        compact: true,
                        onPressed: _submitting ? null : _postToFeed,
                      ),
                    ),
                    const SizedBox(width: VoidSpacing.sm),
                  ],
                  Expanded(
                    child: VoidButton(
                      label: 'Send',
                      icon: Icons.send_rounded,
                      variant: VoidButtonVariant.primary,
                      compact: true,
                      onPressed: _submitting ? null : _sendCaptureToChat,
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ModeLabel extends StatelessWidget {
  const _ModeLabel({
    required this.label,
    required this.active,
    required this.onTap,
  });

  final String label;
  final bool active;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Text(
        label,
        style: VoidTypography.micro.copyWith(
          color: active ? Colors.white : const Color(0xFF6E6E73),
          fontWeight: active ? FontWeight.w700 : FontWeight.w500,
          letterSpacing: 1.4,
        ),
      ),
    );
  }
}

class _RuleOfThirdsGrid extends StatelessWidget {
  const _RuleOfThirdsGrid();

  @override
  Widget build(BuildContext context) {
    return IgnorePointer(
      child: CustomPaint(painter: _ThirdsPainter()),
    );
  }
}

class _ThirdsPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final p = Paint()
      ..color = Colors.white.withValues(alpha: 0.22)
      ..strokeWidth = 0.8;
    canvas.drawLine(
      Offset(size.width / 3, 0),
      Offset(size.width / 3, size.height),
      p,
    );
    canvas.drawLine(
      Offset(size.width * 2 / 3, 0),
      Offset(size.width * 2 / 3, size.height),
      p,
    );
    canvas.drawLine(
      Offset(0, size.height / 3),
      Offset(size.width, size.height / 3),
      p,
    );
    canvas.drawLine(
      Offset(0, size.height * 2 / 3),
      Offset(size.width, size.height * 2 / 3),
      p,
    );
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}
