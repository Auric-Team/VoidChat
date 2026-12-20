import 'dart:async';
import 'dart:io';

import 'package:camera/camera.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:image_picker/image_picker.dart';

import '../../app/providers.dart';
import '../../app/router.dart';
import '../../app/theme/void_colors.dart';
import '../../app/theme/void_components.dart';
import '../../app/theme/void_typography.dart';
import '../../core/network/api_client.dart';
import '../../core/permissions/permission_service.dart';
import '../chats/chat_repository.dart';
import '../stories_feed/stories_feed_repository.dart';

class CameraTabScreen extends ConsumerStatefulWidget {
  const CameraTabScreen({super.key});

  @override
  ConsumerState<CameraTabScreen> createState() => _CameraTabScreenState();
}

class _CameraTabScreenState extends ConsumerState<CameraTabScreen>
    with WidgetsBindingObserver {
  final _picker = ImagePicker();
  final _captionController = TextEditingController();

  List<CameraDescription> _cameras = const <CameraDescription>[];
  CameraController? _controller;
  int _selectedCameraIndex = 0;
  FlashMode _flashMode = FlashMode.off;

  bool _initializing = false;
  bool _permissionDenied = false;
  bool _capturing = false;
  bool _submitting = false;
  String? _capturedPath;
  String? _cameraError;

  bool _isCameraTabActive = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _isCameraTabActive = ref.read(activeTabIndexProvider) == 2;
    if (_isCameraTabActive) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _isCameraTabActive) unawaited(_initCamera());
      });
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _captionController.dispose();
    unawaited(_controller?.dispose());
    super.dispose();
  }

  Future<void> _releaseCamera() async {
    final controller = _controller;
    _controller = null;
    if (controller != null) {
      await controller.dispose();
    }
    if (mounted) {
      setState(() {});
    }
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

    final granted = await VoidPermissionService.ensureCamera(context);
    if (!mounted) return;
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
        enableAudio: false,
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
    if (_cameras.length < 2) return;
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
    } catch (_) {
      // Some front lenses do not support flash modes.
    }
  }

  Future<void> _capture() async {
    final controller = _controller;
    if (controller == null || !controller.value.isInitialized || _capturing) {
      return;
    }
    setState(() => _capturing = true);
    try {
      HapticFeedback.mediumImpact();
      final shot = await controller.takePicture();
      if (!mounted) return;
      setState(() {
        _capturedPath = shot.path;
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

  Future<void> _pickFromGallery() async {
    final ok = await VoidPermissionService.ensureGallery(context);
    if (!ok || !mounted) return;
    final picked = await _picker.pickImage(source: ImageSource.gallery);
    if (picked == null || !mounted) return;
    setState(() => _capturedPath = picked.path);
  }

  void _discardCapture() {
    _captionController.clear();
    setState(() => _capturedPath = null);
    if (_controller == null) unawaited(_initCamera());
  }

  Future<void> _postToStory() async {
    final path = _capturedPath;
    if (path == null || _submitting) return;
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
    if (path == null || _submitting) return;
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

  Future<void> _sendToChat() async {
    final path = _capturedPath;
    if (path == null || _submitting) return;
    final authHeaders = ref.read(authHeadersProvider).asData?.value;
    final convs = ref.read(conversationsStreamProvider).asData?.value ??
        const [];

    final chosenConvId = await showModalBottomSheet<String>(
      context: context,
      builder: (ctx) => SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const VoidSheetHeader(title: 'Send to chat'),
            if (convs.isEmpty)
              Padding(
                padding: const EdgeInsets.all(VoidSpacing.xl),
                child: VoidButton(
                  label: 'Start a new chat',
                  variant: VoidButtonVariant.secondary,
                  onPressed: () {
                    Navigator.of(ctx).pop();
                    context.push('/new-chat');
                  },
                ),
              )
            else
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 340),
                child: ListView.separated(
                  shrinkWrap: true,
                  itemCount: convs.length,
                  separatorBuilder: (_, _) => const VoidDivider(indent: 68),
                  itemBuilder: (_, index) {
                    final conv = convs[index];
                    final isGroup = conv.type == 'group';
                    final name = isGroup
                        ? (conv.title ?? 'Group')
                        : (conv.peerDisplayName ??
                            conv.peerUsername ??
                            'Chat');
                    return ListTile(
                      leading: VoidAvatar(
                        displayName: name,
                        imageUrl: isGroup ? conv.avatarUrl : conv.peerAvatarUrl,
                        httpHeaders: authHeaders,
                        size: 38,
                        isGroup: isGroup,
                      ),
                      title: Text(name),
                      onTap: () => Navigator.of(ctx).pop(conv.id),
                    );
                  },
                ),
              ),
          ],
        ),
      ),
    );
    if (chosenConvId == null || !mounted) return;

    setState(() => _submitting = true);
    try {
      await ref.read(chatRepositoryProvider).sendImageMessage(
            conversationId: chosenConvId,
            sourceFilePath: path,
            caption: _captionController.text,
          );
      if (!mounted) return;
      _discardCapture();
      context.push('/chat/$chosenConvId');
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

    final c = VoidColors.of(context);
    if (_capturedPath != null) {
      return _buildPreview(c, _capturedPath!);
    }

    final flashIcon = switch (_flashMode) {
      FlashMode.auto => Icons.flash_auto_rounded,
      FlashMode.torch => Icons.flash_on_rounded,
      _ => Icons.flash_off_rounded,
    };
    final lensLabel = _cameras.isNotEmpty &&
            _cameras[_selectedCameraIndex % _cameras.length].lensDirection ==
                CameraLensDirection.front
        ? 'FRONT'
        : 'REAR';

    return Scaffold(
      backgroundColor: Colors.black,
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(VoidSpacing.lg),
          child: Column(
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  VoidIconButton(
                    icon: flashIcon,
                    bordered: true,
                    color: Colors.white,
                    backgroundColor: const Color(0xFF141414),
                    tooltip: 'Flash',
                    onPressed: _cycleFlash,
                  ),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: VoidSpacing.md,
                      vertical: VoidSpacing.xs + 2,
                    ),
                    decoration: BoxDecoration(
                      color: const Color(0xFF141414),
                      borderRadius: VoidRadii.pillAll,
                      border: Border.all(color: const Color(0xFF262626)),
                    ),
                    child: Text(
                      lensLabel,
                      style: VoidTypography.micro.copyWith(
                        color: const Color(0xFFF5F5F5),
                        fontWeight: FontWeight.w600,
                        letterSpacing: 0.8,
                      ),
                    ),
                  ),
                  VoidIconButton(
                    icon: Icons.cameraswitch_outlined,
                    bordered: true,
                    color: Colors.white,
                    backgroundColor: const Color(0xFF141414),
                    tooltip: 'Switch camera',
                    onPressed: _cameras.length > 1 ? _flipCamera : null,
                  ),
                ],
              ),
              const SizedBox(height: VoidSpacing.md),
              Expanded(
                child: ClipRRect(
                  borderRadius: VoidRadii.lgAll,
                  child: Container(
                    width: double.infinity,
                    decoration: BoxDecoration(
                      color: const Color(0xFF0A0A0A),
                      border: Border.all(color: const Color(0xFF1F1F1F)),
                      borderRadius: VoidRadii.lgAll,
                    ),
                    child: _buildCameraSurface(),
                  ),
                ),
              ),
              const SizedBox(height: VoidSpacing.xl),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                children: [
                  VoidIconButton(
                    icon: Icons.photo_library_outlined,
                    bordered: true,
                    size: 46,
                    color: Colors.white,
                    backgroundColor: const Color(0xFF141414),
                    tooltip: 'Pick from gallery',
                    onPressed: _pickFromGallery,
                  ),
                  GestureDetector(
                    onTap: _capture,
                    child: Container(
                      width: 72,
                      height: 72,
                      padding: const EdgeInsets.all(4),
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        border: Border.all(color: Colors.white, width: 2.5),
                      ),
                      child: Container(
                        decoration: BoxDecoration(
                          color: _capturing ? Colors.white54 : Colors.white,
                          shape: BoxShape.circle,
                        ),
                      ),
                    ),
                  ),
                  VoidIconButton(
                    icon: Icons.chat_bubble_outline_rounded,
                    bordered: true,
                    size: 46,
                    color: Colors.white,
                    backgroundColor: const Color(0xFF141414),
                    tooltip: 'Go to chats',
                    onPressed: () => context.go('/chats'),
                  ),
                ],
              ),
              const SizedBox(height: VoidSpacing.sm),
              Text(
                'Tap shutter to capture',
                style: VoidTypography.micro.copyWith(color: c.inkMuted),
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

    return LayoutBuilder(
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
  }

  Widget _buildPreview(VoidColors c, String path) {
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
                  VoidIconButton(
                    icon: Icons.close_rounded,
                    bordered: true,
                    color: Colors.white,
                    backgroundColor: const Color(0xFF141414),
                    onPressed: _submitting ? null : _discardCapture,
                  ),
                  const Spacer(),
                  if (_submitting)
                    const SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(
                        strokeWidth: 1.8,
                        valueColor: AlwaysStoppedAnimation<Color>(Colors.white),
                      ),
                    ),
                ],
              ),
              const SizedBox(height: VoidSpacing.md),
              Expanded(
                child: ClipRRect(
                  borderRadius: VoidRadii.lgAll,
                  child: Image.file(
                    File(path),
                    fit: BoxFit.contain,
                  ),
                ),
              ),
              const SizedBox(height: VoidSpacing.md),
              VoidTextField(
                controller: _captionController,
                hint: 'Add a caption...',
                enabled: !_submitting,
              ),
              const SizedBox(height: VoidSpacing.md),
              Row(
                children: [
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
                  Expanded(
                    child: VoidButton(
                      label: 'Send',
                      variant: VoidButtonVariant.primary,
                      compact: true,
                      onPressed: _submitting ? null : _sendToChat,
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
