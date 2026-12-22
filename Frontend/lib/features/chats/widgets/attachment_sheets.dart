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

class _FilesPickerSheetState extends State<_FilesPickerSheet>
    with SingleTickerProviderStateMixin {
  late final TabController _tabController =
      TabController(length: 3, vsync: this);
  final _picker = ImagePicker();
  List<File> _voidChatFiles = const <File>[];
  bool _loadingLocal = true;

  @override
  void initState() {
    super.initState();
    unawaited(_scanVoidChatMedia());
  }

  @override
  void dispose() {
    _tabController.dispose();
    super.dispose();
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

  Future<void> _pickInternalStorage() async {
    final files = await FilePicker.pickFiles(type: FileType.any);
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

  @override
  Widget build(BuildContext context) {
    final c = VoidColors.of(context);
    return SafeArea(
      top: false,
      child: SizedBox(
        height: MediaQuery.of(context).size.height * 0.56,
        child: Column(
          children: [
            const VoidSheetHeader(title: 'Send file'),
            TabBar(
              controller: _tabController,
              indicatorColor: c.inkPrimary,
              labelColor: c.inkPrimary,
              unselectedLabelColor: c.inkMuted,
              labelStyle: VoidTypography.micro.copyWith(
                fontWeight: FontWeight.w600,
              ),
              tabs: const [
                Tab(text: 'Internal'),
                Tab(text: 'VoidChat'),
                Tab(text: 'Gallery'),
              ],
            ),
            const VoidDivider(),
            Expanded(
              child: TabBarView(
                controller: _tabController,
                children: [
                  Center(
                    child: Padding(
                      padding: const EdgeInsets.all(VoidSpacing.xl),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.folder_open_rounded,
                            size: 32,
                            color: c.inkSecondary,
                          ),
                          const SizedBox(height: VoidSpacing.md),
                          Text(
                            'Documents, archives, audio & video up to 100 MB',
                            style: VoidTypography.meta.copyWith(
                              color: c.inkSecondary,
                            ),
                            textAlign: TextAlign.center,
                          ),
                          const SizedBox(height: VoidSpacing.lg),
                          VoidButton(
                            label: 'Browse storage',
                            expanded: false,
                            compact: true,
                            onPressed: _pickInternalStorage,
                          ),
                        ],
                      ),
                    ),
                  ),
                  _loadingLocal
                      ? const Center(
                          child: CircularProgressIndicator(strokeWidth: 1.8),
                        )
                      : _voidChatFiles.isEmpty
                          ? Center(
                              child: Text(
                                'No saved VoidChat files yet.',
                                style: VoidTypography.meta.copyWith(
                                  color: c.inkMuted,
                                ),
                              ),
                            )
                          : ListView.separated(
                              itemCount: _voidChatFiles.length,
                              separatorBuilder: (_, _) =>
                                  const VoidDivider(indent: 56),
                              itemBuilder: (_, index) {
                                final file = _voidChatFiles[index];
                                final name = p.basename(file.path);
                                return ListTile(
                                  leading: Icon(
                                    Icons.insert_drive_file_outlined,
                                    color: c.inkSecondary,
                                  ),
                                  title: Text(
                                    name,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                  subtitle: Text(
                                    formatBytes(file.lengthSync()),
                                    style: VoidTypography.micro.copyWith(
                                      color: c.inkMuted,
                                    ),
                                  ),
                                  onTap: () => Navigator.of(context)
                                      .pop(_classify(file.path)),
                                );
                              },
                            ),
                  Padding(
                    padding: const EdgeInsets.all(VoidSpacing.xl),
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        VoidButton(
                          label: 'Choose photo',
                          icon: Icons.photo_outlined,
                          variant: VoidButtonVariant.secondary,
                          onPressed: () => unawaited(_pickGalleryMedia(video: false)),
                        ),
                        const SizedBox(height: VoidSpacing.md),
                        VoidButton(
                          label: 'Choose video',
                          icon: Icons.videocam_outlined,
                          variant: VoidButtonVariant.secondary,
                          onPressed: () => unawaited(_pickGalleryMedia(video: true)),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ],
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
