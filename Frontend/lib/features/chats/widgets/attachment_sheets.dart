import 'dart:async';
import 'dart:io';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image_picker/image_picker.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../../../app/providers.dart';
import '../../../app/theme/void_colors.dart';
import '../../../app/theme/void_components.dart';
import '../../../app/theme/void_typography.dart';
import '../../../core/permissions/permission_service.dart';
import 'rich_message_bubbles.dart';

enum VoidAttachmentKind { camera, gallery, files, location }

/// Original monochrome 4-action attachment sheet (Camera, Gallery, Files, Location).
Future<VoidAttachmentKind?> showVoidAttachmentSheet(BuildContext context) {
  return showModalBottomSheet<VoidAttachmentKind>(
    context: context,
    builder: (ctx) {
      final c = VoidColors.of(ctx);
      return SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(
            VoidSpacing.lg,
            VoidSpacing.sm,
            VoidSpacing.lg,
            VoidSpacing.lg,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 36,
                height: 4,
                decoration: BoxDecoration(
                  color: c.borderStrong,
                  borderRadius: VoidRadii.pillAll,
                ),
              ),
              const SizedBox(height: VoidSpacing.lg),
              Row(
                children: [
                  _AttachTile(
                    icon: Icons.camera_alt_outlined,
                    label: 'Camera',
                    onTap: () => Navigator.of(ctx).pop(VoidAttachmentKind.camera),
                  ),
                  const SizedBox(width: VoidSpacing.sm),
                  _AttachTile(
                    icon: Icons.photo_outlined,
                    label: 'Gallery',
                    onTap: () => Navigator.of(ctx).pop(VoidAttachmentKind.gallery),
                  ),
                  const SizedBox(width: VoidSpacing.sm),
                  _AttachTile(
                    icon: Icons.folder_outlined,
                    label: 'Files',
                    onTap: () => Navigator.of(ctx).pop(VoidAttachmentKind.files),
                  ),
                  const SizedBox(width: VoidSpacing.sm),
                  _AttachTile(
                    icon: Icons.location_on_outlined,
                    label: 'Location',
                    onTap: () =>
                        Navigator.of(ctx).pop(VoidAttachmentKind.location),
                  ),
                ],
              ),
            ],
          ),
        ),
      );
    },
  );
}

class _AttachTile extends StatelessWidget {
  const _AttachTile({
    required this.icon,
    required this.label,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = VoidColors.of(context);
    return Expanded(
      child: Material(
        color: c.surface2,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
          side: BorderSide(color: c.border),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () {
            HapticFeedback.selectionClick();
            onTap();
          },
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(icon, size: 22, color: c.inkPrimary),
                const SizedBox(height: 6),
                Text(
                  label,
                  style: VoidTypography.micro.copyWith(
                    color: c.inkPrimary,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

@immutable
class PickedAttachmentFile {
  const PickedAttachmentFile({
    required this.path,
    required this.fileName,
    required this.isVideo,
    required this.isImage,
  });

  final String path;
  final String fileName;
  final bool isVideo;
  final bool isImage;
}

/// 3-tab monochrome Files Picker Sheet: Internal Storage | VoidChat | Gallery.
Future<PickedAttachmentFile?> showVoidFilesPickerSheet(BuildContext context) {
  return showModalBottomSheet<PickedAttachmentFile>(
    context: context,
    isScrollControlled: true,
    builder: (ctx) => const _FilesPickerSheet(),
  );
}

class _FilesPickerSheet extends StatefulWidget {
  const _FilesPickerSheet();

  @override
  State<_FilesPickerSheet> createState() => _FilesPickerSheetState();
}

class _FilesPickerSheetState extends State<_FilesPickerSheet> {
  final _picker = ImagePicker();
  int _selectedTab = 0; // 0: Internal Storage | 1: VoidChat | 2: Gallery
  List<File> _voidChatFiles = const <File>[];
  bool _loadingLocal = true;

  @override
  void initState() {
    super.initState();
    unawaited(_scanVoidChatMedia());
  }

  Future<void> _scanVoidChatMedia() async {
    try {
      final docs = await getApplicationDocumentsDirectory();
      final dir = Directory(p.join(docs.path, 'voidchat_media'));
      if (!dir.existsSync()) {
        if (mounted) setState(() => _loadingLocal = false);
        return;
      }
      final files = dir
          .listSync()
          .whereType<File>()
          .where((f) => !p.basename(f.path).startsWith('pending_'))
          .toList()
        ..sort((a, b) => b.lastModifiedSync().compareTo(a.lastModifiedSync()));
      if (mounted) {
        setState(() {
          _voidChatFiles = files;
          _loadingLocal = false;
        });
      }
    } catch (_) {
      if (mounted) setState(() => _loadingLocal = false);
    }
  }

  PickedAttachmentFile _classify(String filePath, {String? name}) {
    final fileName = name ?? p.basename(filePath);
    final ext = p.extension(fileName).toLowerCase();
    final isImage = const {'.jpg', '.jpeg', '.png', '.webp'}.contains(ext);
    final isVideo = const {'.mp4', '.mov', '.webm', '.mkv'}.contains(ext);
    return PickedAttachmentFile(
      path: filePath,
      fileName: fileName,
      isVideo: isVideo,
      isImage: isImage,
    );
  }

  Future<void> _pickInternal({
    FileType type = FileType.any,
    List<String>? allowedExtensions,
  }) async {
    HapticFeedback.selectionClick();
    List<PlatformFile> files;
    try {
      files = await FilePicker.pickFiles(
        type: type,
        allowedExtensions: allowedExtensions,
      );
    } catch (_) {
      if (type == FileType.custom) {
        try {
          files = await FilePicker.pickFiles(type: FileType.any);
        } catch (_) {
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(content: Text('Could not open file manager.')),
            );
          }
          return;
        }
      } else {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('Could not open file manager.')),
          );
        }
        return;
      }
    }
    if (files.isEmpty) return;
    final file = files.first;
    final path = file.path;
    if (path == null || !mounted) return;
    Navigator.of(context).pop(_classify(path, name: file.name));
  }

  Future<void> _pickGalleryMedia({required bool video}) async {
    final ok = await VoidPermissionService.ensureGallery(context);
    if (!ok || !mounted) return;
    final picked = video
        ? await _picker.pickVideo(source: ImageSource.gallery)
        : await _picker.pickImage(source: ImageSource.gallery);
    if (picked == null || !mounted) return;
    Navigator.of(context).pop(
      PickedAttachmentFile(
        path: picked.path,
        fileName: picked.name,
        isVideo: video,
        isImage: !video,
      ),
    );
  }

  Widget _buildSegmentedControl(VoidColors c) {
    const labels = <String>['Internal Storage', 'VoidChat', 'Gallery'];
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        VoidSpacing.lg,
        VoidSpacing.sm,
        VoidSpacing.lg,
        VoidSpacing.md,
      ),
      child: Container(
        padding: const EdgeInsets.all(3),
        decoration: BoxDecoration(
          color: c.surface2,
          borderRadius: VoidRadii.pillAll,
          border: Border.all(color: c.border),
        ),
        child: Row(
          children: [
            for (var i = 0; i < labels.length; i++)
              Expanded(
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () {
                    if (_selectedTab == i) return;
                    HapticFeedback.selectionClick();
                    setState(() => _selectedTab = i);
                  },
                  child: AnimatedContainer(
                    duration: const Duration(milliseconds: 160),
                    padding: const EdgeInsets.symmetric(vertical: 8),
                    decoration: BoxDecoration(
                      color: _selectedTab == i ? c.accent : Colors.transparent,
                      borderRadius: VoidRadii.pillAll,
                    ),
                    alignment: Alignment.center,
                    child: Text(
                      labels[i],
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: VoidTypography.micro.copyWith(
                        color: _selectedTab == i ? c.accentInk : c.inkSecondary,
                        fontWeight: _selectedTab == i
                            ? FontWeight.w700
                            : FontWeight.w500,
                        fontSize: 11,
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildInternalCategories(VoidColors c) {
    return ListView(
      padding: const EdgeInsets.fromLTRB(
        VoidSpacing.lg,
        0,
        VoidSpacing.lg,
        VoidSpacing.md,
      ),
      children: [
        _FileCategoryRow(
          icon: Icons.folder_open_rounded,
          title: 'All Files & Folders',
          subtitle: 'Browse device storage up to 100 MB',
          onTap: () => unawaited(_pickInternal(type: FileType.any)),
        ),
        const SizedBox(height: VoidSpacing.xs + 2),
        _FileCategoryRow(
          icon: Icons.description_outlined,
          title: 'Documents',
          subtitle: 'PDF, DOC, DOCX, XLS, XLSX, TXT, CSV',
          onTap: () => unawaited(
            _pickInternal(
              type: FileType.custom,
              allowedExtensions: const <String>[
                'pdf',
                'doc',
                'docx',
                'xls',
                'xlsx',
                'ppt',
                'pptx',
                'txt',
                'csv',
                'json',
              ],
            ),
          ),
        ),
        const SizedBox(height: VoidSpacing.xs + 2),
        _FileCategoryRow(
          icon: Icons.folder_zip_outlined,
          title: 'Archives',
          subtitle: 'ZIP, RAR, 7Z, TAR, GZ',
          onTap: () => unawaited(
            _pickInternal(
              type: FileType.custom,
              allowedExtensions: const <String>['zip', 'rar', '7z', 'tar', 'gz'],
            ),
          ),
        ),
        const SizedBox(height: VoidSpacing.xs + 2),
        _FileCategoryRow(
          icon: Icons.audiotrack_outlined,
          title: 'Audio & Music',
          subtitle: 'MP3, M4A, WAV, OGG, FLAC',
          onTap: () => unawaited(_pickInternal(type: FileType.audio)),
        ),
        const SizedBox(height: VoidSpacing.xs + 2),
        _FileCategoryRow(
          icon: Icons.videocam_outlined,
          title: 'Videos',
          subtitle: 'MP4, MOV, WebM, MKV',
          onTap: () => unawaited(_pickInternal(type: FileType.video)),
        ),
      ],
    );
  }

  Widget _buildVoidChatTab(VoidColors c) {
    if (_loadingLocal) {
      return const Center(child: CircularProgressIndicator(strokeWidth: 1.8));
    }
    if (_voidChatFiles.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(VoidSpacing.xl),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.inbox_outlined, size: 28, color: c.inkMuted),
              const SizedBox(height: VoidSpacing.sm),
              Text(
                'No saved VoidChat files yet.',
                style: VoidTypography.meta.copyWith(color: c.inkMuted),
              ),
            ],
          ),
        ),
      );
    }
    return ListView.separated(
      itemCount: _voidChatFiles.length,
      separatorBuilder: (_, _) => const VoidDivider(indent: 68),
      itemBuilder: (_, index) {
        final file = _voidChatFiles[index];
        final name = p.basename(file.path);
        final ext = p.extension(name).toLowerCase();
        final icon = const {'.jpg', '.jpeg', '.png', '.webp'}.contains(ext)
            ? Icons.image_outlined
            : (const {'.mp4', '.mov', '.webm', '.mkv'}.contains(ext)
                ? Icons.videocam_outlined
                : Icons.insert_drive_file_outlined);
        return ListTile(
          leading: Container(
            width: 38,
            height: 38,
            decoration: BoxDecoration(
              color: c.surface2,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: c.border),
            ),
            child: Icon(icon, size: 19, color: c.inkPrimary),
          ),
          title: Text(
            name,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: VoidTypography.body.copyWith(color: c.inkPrimary),
          ),
          subtitle: Text(
            formatBytes(file.lengthSync()),
            style: VoidTypography.micro.copyWith(color: c.inkMuted),
          ),
          onTap: () => Navigator.of(context).pop(_classify(file.path)),
        );
      },
    );
  }

  Widget _buildGalleryTab(VoidColors c) {
    return ListView(
      padding: const EdgeInsets.fromLTRB(
        VoidSpacing.lg,
        0,
        VoidSpacing.lg,
        VoidSpacing.md,
      ),
      children: [
        _FileCategoryRow(
          icon: Icons.photo_outlined,
          title: 'Choose photo',
          subtitle: 'Pick an image from your gallery',
          onTap: () => unawaited(_pickGalleryMedia(video: false)),
        ),
        const SizedBox(height: VoidSpacing.xs + 2),
        _FileCategoryRow(
          icon: Icons.videocam_outlined,
          title: 'Choose video',
          subtitle: 'Pick a video up to 100 MB',
          onTap: () => unawaited(_pickGalleryMedia(video: true)),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = VoidColors.of(context);
    return SafeArea(
      top: false,
      child: SizedBox(
        height: MediaQuery.of(context).size.height * 0.60,
        child: Column(
          children: [
            const VoidSheetHeader(
              title: 'Send file',
              subtitle: 'Encrypted end-to-end before upload',
            ),
            _buildSegmentedControl(c),
            Expanded(
              child: switch (_selectedTab) {
                0 => _buildInternalCategories(c),
                1 => _buildVoidChatTab(c),
                _ => _buildGalleryTab(c),
              },
            ),
          ],
        ),
      ),
    );
  }
}

class _FileCategoryRow extends StatelessWidget {
  const _FileCategoryRow({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.onTap,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = VoidColors.of(context);
    return Material(
      color: c.surface1,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(color: c.border),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(
            horizontal: VoidSpacing.md,
            vertical: 12,
          ),
          child: Row(
            children: [
              Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(
                  color: c.surface2,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: c.border),
                ),
                alignment: Alignment.center,
                child: Icon(icon, size: 20, color: c.inkPrimary),
              ),
              const SizedBox(width: VoidSpacing.md),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      title,
                      style: VoidTypography.body.copyWith(
                        color: c.inkPrimary,
                        fontWeight: FontWeight.w600,
                        fontSize: 14,
                      ),
                    ),
                    const SizedBox(height: 1),
                    Text(
                      subtitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: VoidTypography.micro.copyWith(
                        color: c.inkMuted,
                        fontSize: 11,
                      ),
                    ),
                  ],
                ),
              ),
              Icon(
                Icons.chevron_right_rounded,
                size: 18,
                color: c.inkMuted,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

@immutable
class SelectedGif {
  const SelectedGif({
    required this.id,
    required this.title,
    required this.previewUrl,
    required this.url,
    required this.width,
    required this.height,
  });

  final String id;
  final String title;
  final String previewUrl;
  final String url;
  final int width;
  final int height;

  factory SelectedGif.fromJson(Map<String, dynamic> json) {
    return SelectedGif(
      id: (json['id'] as String?) ?? '',
      title: (json['title'] as String?) ?? '',
      previewUrl: (json['previewUrl'] as String?) ?? '',
      url: (json['url'] as String?) ?? '',
      width: (json['width'] as num?)?.toInt() ?? 320,
      height: (json['height'] as num?)?.toInt() ?? 240,
    );
  }
}

Future<SelectedGif?> showVoidGifSheet(
  BuildContext context, {
  Future<List<SelectedGif>> Function(String query)? loaderOverride,
}) {
  return showModalBottomSheet<SelectedGif>(
    context: context,
    isScrollControlled: true,
    builder: (_) => _GifPickerSheet(loaderOverride: loaderOverride),
  );
}

class _GifPickerSheet extends ConsumerStatefulWidget {
  const _GifPickerSheet({this.loaderOverride});

  final Future<List<SelectedGif>> Function(String query)? loaderOverride;

  @override
  ConsumerState<_GifPickerSheet> createState() => _GifPickerSheetState();
}

class _GifPickerSheetState extends ConsumerState<_GifPickerSheet> {
  final _searchController = TextEditingController();
  Timer? _debounce;
  List<SelectedGif> _gifs = const <SelectedGif>[];
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    unawaited(_fetch(''));
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _searchController.dispose();
    super.dispose();
  }

  Future<void> _fetch(String query) async {
    setState(() => _loading = true);
    try {
      final List<SelectedGif> items;
      if (widget.loaderOverride != null) {
        items = await widget.loaderOverride!(query);
      } else {
        final api = ref.read(apiClientProvider);
        final res = query.trim().isEmpty
            ? await api.get<Map<String, dynamic>>('/api/gifs/trending')
            : await api.get<Map<String, dynamic>>(
                '/api/gifs/search',
                queryParameters: <String, dynamic>{'q': query.trim()},
              );
        final raw = res.data?['gifs'] as List<dynamic>? ?? const <dynamic>[];
        items = raw
            .whereType<Map<String, dynamic>>()
            .map(SelectedGif.fromJson)
            .where((g) => g.previewUrl.isNotEmpty || g.url.isNotEmpty)
            .toList(growable: false);
      }
      if (!mounted) return;
      setState(() {
        _gifs = items;
        _loading = false;
      });
    } catch (_) {
      if (mounted) {
        setState(() {
          _gifs = const <SelectedGif>[];
          _loading = false;
        });
      }
    }
  }

  void _onChanged(String value) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 300), () {
      unawaited(_fetch(value));
    });
  }

  @override
  Widget build(BuildContext context) {
    final c = VoidColors.of(context);
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.of(context).viewInsets.bottom),
      child: SafeArea(
        top: false,
        child: SizedBox(
          height: MediaQuery.of(context).size.height * 0.62,
          child: Column(
            children: [
              const VoidSheetHeader(title: 'GIFs'),
              Padding(
                padding: const EdgeInsets.all(VoidSpacing.md),
                child: VoidTextField(
                  controller: _searchController,
                  hint: 'Search GIFs',
                  prefixIcon: Icons.search_rounded,
                  onChanged: _onChanged,
                ),
              ),
              Expanded(
                child: _loading
                    ? const Center(
                        child: CircularProgressIndicator(strokeWidth: 1.8),
                      )
                    : _gifs.isEmpty
                        ? Center(
                            child: Text(
                              'No GIFs found.',
                              style: VoidTypography.meta.copyWith(
                                color: c.inkMuted,
                              ),
                            ),
                          )
                        : GridView.builder(
                            padding: const EdgeInsets.all(VoidSpacing.sm),
                            itemCount: _gifs.length,
                            gridDelegate:
                                const SliverGridDelegateWithFixedCrossAxisCount(
                              crossAxisCount: 2,
                              crossAxisSpacing: 6,
                              mainAxisSpacing: 6,
                              childAspectRatio: 1.35,
                            ),
                            itemBuilder: (_, index) {
                              final gif = _gifs[index];
                              return GestureDetector(
                                onTap: () {
                                  HapticFeedback.selectionClick();
                                  Navigator.of(context).pop(gif);
                                },
                                child: ClipRRect(
                                  borderRadius: BorderRadius.circular(10),
                                  child: CachedNetworkImage(
                                    imageUrl: gif.previewUrl.isNotEmpty
                                        ? gif.previewUrl
                                        : gif.url,
                                    fit: BoxFit.cover,
                                    placeholder: (_, _) =>
                                        Container(color: c.surface2),
                                    errorWidget: (_, _, _) =>
                                        Container(color: c.surface2),
                                  ),
                                ),
                              );
                            },
                          ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
