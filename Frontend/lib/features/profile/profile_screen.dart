import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image_picker/image_picker.dart';

import '../../app/providers.dart';
import '../../app/theme/void_colors.dart';
import '../../app/theme/void_components.dart';
import '../../app/theme/void_typography.dart';
import '../../core/network/api_client.dart';
import '../../core/permissions/permission_service.dart';
import '../auth/auth_notifier.dart';
import '../stories_feed/stories_feed_repository.dart';

final RegExp _kUsernamePattern = RegExp(r'^[a-z0-9_]{3,24}$');

class ProfileScreen extends ConsumerStatefulWidget {
  const ProfileScreen({super.key});

  @override
  ConsumerState<ProfileScreen> createState() => _ProfileScreenState();
}

class _ProfileScreenState extends ConsumerState<ProfileScreen> {
  final _picker = ImagePicker();
  bool _uploadingAvatar = false;
  bool _shareActivity = true;
  bool _loadingPrivacy = false;
  bool _savingPrivacy = false;
  String? _loadedPrivacyUserId;

  Future<void> _loadPrivacyIfNeeded(String userId) async {
    if (_loadingPrivacy || _loadedPrivacyUserId == userId) return;
    _loadedPrivacyUserId = userId;
    _loadingPrivacy = true;
    try {
      final res = await ref
          .read(apiClientProvider)
          .get<Map<String, dynamic>>('/api/users/id/$userId');
      final hideLastSeen = res.data?['hideLastSeen'] as bool? ??
          (res.data?['user'] as Map<String, dynamic>?)?['hideLastSeen']
              as bool? ??
          false;
      if (mounted) {
        setState(() {
          _shareActivity = !hideLastSeen;
        });
      }
    } catch (_) {
      // Offline: keep current default state without crashing.
    } finally {
      _loadingPrivacy = false;
    }
  }

  Future<void> _toggleShareActivity(bool nextShare) async {
    if (_savingPrivacy) return;
    final prev = _shareActivity;
    HapticFeedback.selectionClick();
    setState(() {
      _shareActivity = nextShare;
      _savingPrivacy = true;
    });
    try {
      await ref.read(apiClientProvider).patch<Map<String, dynamic>>(
        '/api/users/me',
        data: <String, dynamic>{'hideLastSeen': !nextShare},
      );
    } catch (err) {
      if (mounted) {
        setState(() => _shareActivity = prev);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              ApiClient.extractErrorMessage(
                err,
                fallback: 'Could not update activity status setting.',
              ),
            ),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _savingPrivacy = false);
    }
  }

  Future<String?> _pickAvatarFile() async {
    final source = await showModalBottomSheet<ImageSource>(
      context: context,
      builder: (ctx) => SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const VoidSheetHeader(title: 'Update profile photo'),
            ListTile(
              leading: const Icon(Icons.camera_alt_outlined, size: 20),
              title: const Text('Take photo'),
              onTap: () => Navigator.of(ctx).pop(ImageSource.camera),
            ),
            ListTile(
              leading: const Icon(Icons.photo_library_outlined, size: 20),
              title: const Text('Choose from gallery'),
              onTap: () => Navigator.of(ctx).pop(ImageSource.gallery),
            ),
            const SizedBox(height: VoidSpacing.xs),
          ],
        ),
      ),
    );
    if (source == null || !mounted) return null;

    final bool allowed;
    if (source == ImageSource.camera) {
      allowed = await VoidPermissionService.ensureCamera(context);
    } else {
      allowed = await VoidPermissionService.ensureGallery(context);
    }
    if (!allowed) return null;

    final picked = await _picker.pickImage(source: source);
    return picked?.path;
  }

  Future<void> _updateAvatar(AuthUserSession session) async {
    if (_uploadingAvatar) return;
    final path = await _pickAvatarFile();
    if (path == null || !mounted) return;

    setState(() => _uploadingAvatar = true);
    try {
      final uploaded = await ref
          .read(storiesFeedRepositoryProvider)
          .uploadPublicImage(path, isAvatar: true);
      final res = await ref.read(apiClientProvider).patch<Map<String, dynamic>>(
        '/api/users/me',
        data: <String, dynamic>{'avatarUrl': uploaded.url},
      );
      final user = res.data?['user'] as Map<String, dynamic>?;
      final nextAvatarUrl = (user?['avatarUrl'] as String?) ?? uploaded.url;
      final updated = AuthUserSession(
        userId: session.userId,
        deviceId: session.deviceId,
        username: (user?['username'] as String?) ?? session.username,
        displayName: (user?['displayName'] as String?) ?? session.displayName,
        bio: (user?['bio'] as String?) ?? session.bio,
        avatarUrl: nextAvatarUrl,
        email: session.email,
        identityPubKey: session.identityPubKey,
      );
      await ref.read(authStateProvider.notifier).updateUser(updated);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Profile photo updated')),
        );
      }
    } catch (err) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              ApiClient.extractErrorMessage(err, fallback: 'Photo upload failed.'),
            ),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _uploadingAvatar = false);
    }
  }

  Future<void> _openEditProfileSheet(AuthUserSession session) async {
    final nameController = TextEditingController(text: session.displayName);
    final usernameController = TextEditingController(text: session.username);
    final bioController = TextEditingController(text: session.bio);
    Timer? debounce;
    var saving = false;
    var checkingUsername = false;
    bool? usernameAvailable = true;
    String? usernameFeedback;
    String? error;

    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheetState) {
          final c = VoidColors.of(ctx);
          final authHeaders = ref.read(authHeadersProvider).asData?.value;

          void onUsernameChanged(String raw) {
            debounce?.cancel();
            final normalized = raw.trim().replaceFirst(RegExp(r'^@'), '').toLowerCase();
            if (normalized == session.username.toLowerCase()) {
              setSheetState(() {
                checkingUsername = false;
                usernameAvailable = true;
                usernameFeedback = null;
                error = null;
              });
              return;
            }
            if (!_kUsernamePattern.hasMatch(normalized)) {
              setSheetState(() {
                checkingUsername = false;
                usernameAvailable = false;
                usernameFeedback = '3–24 chars: lowercase letters, numbers, or _';
                error = null;
              });
              return;
            }

            setSheetState(() {
              checkingUsername = true;
              usernameAvailable = null;
              usernameFeedback = 'Checking availability...';
              error = null;
            });

            debounce = Timer(const Duration(milliseconds: 300), () async {
              try {
                final res = await ref.read(apiClientProvider).get<Map<String, dynamic>>(
                  '/api/users/check-username',
                  queryParameters: <String, dynamic>{'username': normalized},
                );
                if (!ctx.mounted) return;
                final available = res.data?['available'] as bool? ?? false;
                final reason = res.data?['reason'] as String?;
                setSheetState(() {
                  checkingUsername = false;
                  usernameAvailable = available;
                  usernameFeedback = available
                      ? '@$normalized is available'
                      : (reason ?? 'Username is already taken');
                });
              } catch (_) {
                if (!ctx.mounted) return;
                setSheetState(() {
                  checkingUsername = false;
                  usernameAvailable = null;
                  usernameFeedback = 'Could not verify username right now';
                });
              }
            });
          }

          final canSave = !saving &&
              !checkingUsername &&
              usernameAvailable != false;

          return Padding(
            padding: EdgeInsets.only(
              bottom: MediaQuery.of(ctx).viewInsets.bottom,
            ),
            child: SafeArea(
              top: false,
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    const VoidSheetHeader(title: 'Edit profile'),
                    Padding(
                      padding: const EdgeInsets.all(VoidSpacing.lg),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Center(
                            child: GestureDetector(
                              onTap: saving
                                  ? null
                                  : () async {
                                      Navigator.of(ctx).pop();
                                      await _updateAvatar(session);
                                    },
                              child: Stack(
                                clipBehavior: Clip.none,
                                children: [
                                  VoidAvatar(
                                    displayName: session.displayName,
                                    imageUrl: session.avatarUrl,
                                    httpHeaders: authHeaders,
                                    size: 72,
                                  ),
                                  Positioned(
                                    right: -2,
                                    bottom: -2,
                                    child: Container(
                                      width: 24,
                                      height: 24,
                                      decoration: BoxDecoration(
                                        color: c.accent,
                                        shape: BoxShape.circle,
                                        border: Border.all(
                                          color: c.surface1,
                                          width: 2,
                                        ),
                                      ),
                                      child: Icon(
                                        Icons.camera_alt_outlined,
                                        size: 13,
                                        color: c.accentInk,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                          const SizedBox(height: VoidSpacing.lg),
                          VoidTextField(
                            controller: nameController,
                            label: 'Display name',
                            maxLength: 64,
                            enabled: !saving,
                          ),
                          const SizedBox(height: VoidSpacing.lg),
                          VoidTextField(
                            controller: usernameController,
                            label: 'Username',
                            prefixIcon: Icons.alternate_email_rounded,
                            maxLength: 24,
                            enabled: !saving,
                            inputFormatters: [
                              FilteringTextInputFormatter.allow(
                                RegExp(r'[a-zA-Z0-9_]'),
                              ),
                            ],
                            onChanged: onUsernameChanged,
                            suffix: checkingUsername
                                ? const Padding(
                                    padding: EdgeInsets.all(12),
                                    child: SizedBox(
                                      width: 14,
                                      height: 14,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 1.5,
                                      ),
                                    ),
                                  )
                                : (usernameFeedback != null && usernameAvailable != null
                                    ? Icon(
                                        usernameAvailable!
                                            ? Icons.check_circle_outline_rounded
                                            : Icons.error_outline_rounded,
                                        size: 18,
                                        color: usernameAvailable!
                                            ? c.online
                                            : c.destructive,
                                      )
                                    : null),
                          ),
                          if (usernameFeedback != null) ...[
                            const SizedBox(height: 6),
                            Text(
                              usernameFeedback!,
                              style: VoidTypography.micro.copyWith(
                                color: usernameAvailable == true
                                    ? c.online
                                    : (usernameAvailable == false
                                        ? c.destructive
                                        : c.inkSecondary),
                              ),
                            ),
                          ],
                          const SizedBox(height: VoidSpacing.lg),
                          VoidTextField(
                            controller: bioController,
                            label: 'Bio',
                            hint: 'Short note about you',
                            maxLines: 3,
                            minLines: 2,
                            maxLength: 240,
                            enabled: !saving,
                          ),
                          if (error != null) ...[
                            const SizedBox(height: VoidSpacing.md),
                            Text(
                              error!,
                              style: VoidTypography.meta.copyWith(
                                color: c.destructive,
                              ),
                            ),
                          ],
                          const SizedBox(height: VoidSpacing.xl),
                          VoidButton(
                            label: 'Save changes',
                            isLoading: saving,
                            onPressed: !canSave
                                ? null
                                : () async {
                                    final nextName = nameController.text.trim();
                                    final nextUsername = usernameController.text
                                        .trim()
                                        .replaceFirst(RegExp(r'^@'), '')
                                        .toLowerCase();
                                    final nextBio = bioController.text.trim();

                                    if (nextName.isEmpty) {
                                      setSheetState(
                                        () => error = 'Display name cannot be empty.',
                                      );
                                      return;
                                    }
                                    final usernameChanged = nextUsername !=
                                        session.username.toLowerCase();
                                    if (usernameChanged &&
                                        !_kUsernamePattern.hasMatch(nextUsername)) {
                                      setSheetState(
                                        () => error =
                                            'Username must be 3–24 lowercase chars, digits, or _.',
                                      );
                                      return;
                                    }

                                    setSheetState(() {
                                      saving = true;
                                      error = null;
                                    });
                                    try {
                                      final payload = <String, dynamic>{
                                        'displayName': nextName,
                                        'bio': nextBio,
                                        if (usernameChanged)
                                          'username': nextUsername,
                                      };
                                      final res = await ref
                                          .read(apiClientProvider)
                                          .patch<Map<String, dynamic>>(
                                            '/api/users/me',
                                            data: payload,
                                          );
                                      final user = res.data?['user']
                                          as Map<String, dynamic>?;
                                      final updated = AuthUserSession(
                                        userId: session.userId,
                                        deviceId: session.deviceId,
                                        username: (user?['username'] as String?) ??
                                            nextUsername,
                                        displayName:
                                            (user?['displayName'] as String?) ??
                                                nextName,
                                        bio: (user?['bio'] as String?) ?? nextBio,
                                        avatarUrl: (user?['avatarUrl'] as String?) ??
                                            session.avatarUrl,
                                        email: session.email,
                                        identityPubKey: session.identityPubKey,
                                      );
                                      await ref
                                          .read(authStateProvider.notifier)
                                          .updateUser(updated);
                                      if (ctx.mounted) Navigator.of(ctx).pop();
                                    } catch (err) {
                                      setSheetState(() {
                                        saving = false;
                                        error = ApiClient.extractErrorMessage(
                                          err,
                                          fallback: 'Could not save profile.',
                                        );
                                      });
                                    }
                                  },
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );

    debounce?.cancel();
    nameController.dispose();
    usernameController.dispose();
    bioController.dispose();
  }

  Future<void> _showFingerprintSheet(AuthUserSession session) async {
    final fingerprint = await ref
        .read(e2eeServiceProvider)
        .formatIdentityFingerprint(session.identityPubKey);
    if (!mounted) return;

    final c = VoidColors.of(context);
    showModalBottomSheet<void>(
      context: context,
      builder: (ctx) => SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const VoidSheetHeader(
              title: 'Identity fingerprint',
              subtitle: 'Ed25519 public identity key digest',
            ),
            Padding(
              padding: const EdgeInsets.all(VoidSpacing.xl),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Container(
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
                  const SizedBox(height: VoidSpacing.md),
                  VoidButton(
                    label: 'Copy fingerprint',
                    variant: VoidButtonVariant.secondary,
                    icon: Icons.copy_rounded,
                    onPressed: () async {
                      await Clipboard.setData(ClipboardData(text: fingerprint));
                      if (ctx.mounted) Navigator.of(ctx).pop();
                    },
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _confirmSignOut() async {
    final c = VoidColors.of(context);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Sign out?'),
        content: const Text(
          'Local message cache and device encryption keys will be wiped from this device.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: Text('Cancel', style: TextStyle(color: c.inkSecondary)),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: Text('Sign out', style: TextStyle(color: c.destructive)),
          ),
        ],
      ),
    );
    if (confirmed == true) {
      await ref.read(authFlowProvider.notifier).signOut();
    }
  }

  void _openPostPreview(FeedPost post, Map<String, String>? headers) {
    final url = post.mediaUrls.isNotEmpty ? post.mediaUrls.first : null;
    if (url == null) return;
    showDialog<void>(
      context: context,
      barrierColor: Colors.black.withValues(alpha: 0.94),
      builder: (ctx) => Scaffold(
        backgroundColor: Colors.transparent,
        appBar: AppBar(
          backgroundColor: Colors.transparent,
          shape: const Border(),
          leading: IconButton(
            icon: const Icon(Icons.close_rounded, color: Colors.white),
            onPressed: () => Navigator.of(ctx).pop(),
          ),
          actions: [
            IconButton(
              icon: const Icon(Icons.delete_outline_rounded, color: Colors.white),
              onPressed: () async {
                Navigator.of(ctx).pop();
                await ref.read(storiesFeedRepositoryProvider).deletePost(post.id);
                ref.read(feedPostsProvider.notifier).removePost(post.id);
                ref.invalidate(userPostsProvider(post.userId));
              },
            ),
          ],
        ),
        body: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Flexible(
                child: InteractiveViewer(
                  child: VoidNetworkImage(
                    url: url,
                    httpHeaders: headers,
                    fit: BoxFit.contain,
                  ),
                ),
              ),
              if (post.caption.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.all(VoidSpacing.lg),
                  child: Text(
                    post.caption,
                    style: VoidTypography.body.copyWith(color: Colors.white),
                    textAlign: TextAlign.center,
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = VoidColors.of(context);
    final session = ref.watch(authStateProvider).session;
    final themeMode = ref.watch(themeModeProvider);
    final authHeaders = ref.watch(authHeadersProvider).asData?.value;

    if (session == null) {
      return const Scaffold(body: SizedBox.shrink());
    }

    final postsAsync = ref.watch(userPostsProvider(session.userId));
    if (_loadedPrivacyUserId != session.userId) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) unawaited(_loadPrivacyIfNeeded(session.userId));
      });
    }

    return Scaffold(
      appBar: AppBar(
        title: const Text('Profile'),
        actions: [
          VoidIconButton(
            icon: Icons.edit_outlined,
            tooltip: 'Edit profile',
            onPressed: () => unawaited(_openEditProfileSheet(session)),
          ),
          const SizedBox(width: VoidSpacing.sm),
        ],
      ),
      body: RefreshIndicator(
        color: c.inkPrimary,
        backgroundColor: c.surface1,
        onRefresh: () async {
          ref.invalidate(userPostsProvider(session.userId));
        },
        child: ListView(
          children: [
            Padding(
              padding: const EdgeInsets.all(VoidSpacing.xl),
              child: Row(
                children: [
                  GestureDetector(
                    onTap: _uploadingAvatar
                        ? null
                        : () => unawaited(_updateAvatar(session)),
                    child: Stack(
                      clipBehavior: Clip.none,
                      children: [
                        VoidAvatar(
                          displayName: session.displayName,
                          imageUrl: session.avatarUrl,
                          httpHeaders: authHeaders,
                          size: 68,
                        ),
                        Positioned(
                          right: -2,
                          bottom: -2,
                          child: Container(
                            width: 22,
                            height: 22,
                            decoration: BoxDecoration(
                              color: c.accent,
                              shape: BoxShape.circle,
                              border: Border.all(color: c.canvas, width: 2),
                            ),
                            child: _uploadingAvatar
                                ? Padding(
                                    padding: const EdgeInsets.all(3),
                                    child: CircularProgressIndicator(
                                      strokeWidth: 1.5,
                                      valueColor: AlwaysStoppedAnimation<Color>(
                                        c.accentInk,
                                      ),
                                    ),
                                  )
                                : Icon(
                                    Icons.camera_alt_outlined,
                                    size: 12,
                                    color: c.accentInk,
                                  ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: VoidSpacing.lg),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          session.displayName,
                          style: VoidTypography.title.copyWith(color: c.inkPrimary),
                        ),
                        const SizedBox(height: 2),
                        GestureDetector(
                          onTap: () {
                            unawaited(
                              Clipboard.setData(
                                ClipboardData(text: '@${session.username}'),
                              ),
                            );
                            HapticFeedback.selectionClick();
                            ScaffoldMessenger.of(context).showSnackBar(
                              const SnackBar(content: Text('Handle copied')),
                            );
                          },
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                '@${session.username}',
                                style: VoidTypography.meta.copyWith(
                                  color: c.inkSecondary,
                                ),
                              ),
                              const SizedBox(width: 4),
                              Icon(
                                Icons.copy_rounded,
                                size: 13,
                                color: c.inkMuted,
                              ),
                            ],
                          ),
                        ),
                        if (session.bio.isNotEmpty) ...[
                          const SizedBox(height: VoidSpacing.sm),
                          Text(
                            session.bio,
                            style: VoidTypography.body.copyWith(
                              color: c.inkSecondary,
                              fontSize: 14,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ],
              ),
            ),
            const VoidDivider(),
            Padding(
              padding: const EdgeInsets.fromLTRB(
                VoidSpacing.lg,
                VoidSpacing.lg,
                VoidSpacing.lg,
                VoidSpacing.sm,
              ),
              child: Text(
                'POSTS',
                style: VoidTypography.micro.copyWith(
                  color: c.inkMuted,
                  fontWeight: FontWeight.w600,
                  letterSpacing: 0.8,
                ),
              ),
            ),
            postsAsync.when(
              loading: () => const Padding(
                padding: EdgeInsets.all(VoidSpacing.xl),
                child: Center(
                  child: SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 1.6),
                  ),
                ),
              ),
              error: (_, _) => Padding(
                padding: const EdgeInsets.fromLTRB(
                  VoidSpacing.lg,
                  VoidSpacing.xs,
                  VoidSpacing.lg,
                  VoidSpacing.lg,
                ),
                child: Text(
                  'Could not load posts',
                  style: VoidTypography.meta.copyWith(color: c.inkMuted),
                ),
              ),
              data: (posts) {
                if (posts.isEmpty) {
                  return Padding(
                    padding: const EdgeInsets.fromLTRB(
                      VoidSpacing.lg,
                      VoidSpacing.xs,
                      VoidSpacing.lg,
                      VoidSpacing.lg,
                    ),
                    child: Text(
                      'No posts yet.',
                      style: VoidTypography.meta.copyWith(color: c.inkMuted),
                    ),
                  );
                }
                return Padding(
                  padding: const EdgeInsets.fromLTRB(
                    VoidSpacing.lg,
                    VoidSpacing.xs,
                    VoidSpacing.lg,
                    VoidSpacing.lg,
                  ),
                  child: GridView.builder(
                    shrinkWrap: true,
                    physics: const NeverScrollableScrollPhysics(),
                    itemCount: posts.length,
                    gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                      crossAxisCount: 3,
                      crossAxisSpacing: 3,
                      mainAxisSpacing: 3,
                    ),
                    itemBuilder: (_, index) {
                      final post = posts[index];
                      final url = post.mediaUrls.isNotEmpty
                          ? post.mediaUrls.first
                          : null;
                      return GestureDetector(
                        onTap: () => _openPostPreview(post, authHeaders),
                        child: Container(
                          color: c.surface2,
                          child: url != null
                              ? VoidNetworkImage(
                                  url: url,
                                  httpHeaders: authHeaders,
                                  fit: BoxFit.cover,
                                )
                              : null,
                        ),
                      );
                    },
                  ),
                );
              },
            ),
            const VoidDivider(),
            Padding(
              padding: const EdgeInsets.fromLTRB(
                VoidSpacing.lg,
                VoidSpacing.lg,
                VoidSpacing.lg,
                VoidSpacing.sm,
              ),
              child: Text(
                'APPEARANCE',
                style: VoidTypography.micro.copyWith(
                  color: c.inkMuted,
                  fontWeight: FontWeight.w600,
                  letterSpacing: 0.8,
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: VoidSpacing.lg,
                vertical: VoidSpacing.xs,
              ),
              child: Container(
                padding: const EdgeInsets.all(4),
                decoration: BoxDecoration(
                  color: c.surface1,
                  borderRadius: VoidRadii.mdAll,
                  border: Border.all(color: c.border),
                ),
                child: Row(
                  children: [
                    _ThemeSegment(
                      label: 'Dark',
                      selected: themeMode == ThemeMode.dark,
                      onTap: () => ref
                          .read(themeModeProvider.notifier)
                          .setThemeMode(ThemeMode.dark),
                    ),
                    _ThemeSegment(
                      label: 'Light',
                      selected: themeMode == ThemeMode.light,
                      onTap: () => ref
                          .read(themeModeProvider.notifier)
                          .setThemeMode(ThemeMode.light),
                    ),
                    _ThemeSegment(
                      label: 'System',
                      selected: themeMode == ThemeMode.system,
                      onTap: () => ref
                          .read(themeModeProvider.notifier)
                          .setThemeMode(ThemeMode.system),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: VoidSpacing.lg),
            const VoidDivider(),
            Padding(
              padding: const EdgeInsets.fromLTRB(
                VoidSpacing.lg,
                VoidSpacing.lg,
                VoidSpacing.lg,
                VoidSpacing.xs,
              ),
              child: Text(
                'SECURITY',
                style: VoidTypography.micro.copyWith(
                  color: c.inkMuted,
                  fontWeight: FontWeight.w600,
                  letterSpacing: 0.8,
                ),
              ),
            ),
            SwitchListTile.adaptive(
              secondary: const Icon(Icons.visibility_outlined, size: 21),
              title: const Text('Share activity status'),
              subtitle: const Text('Allow contacts to see when you were active'),
              value: _shareActivity,
              activeTrackColor: c.accent,
              onChanged: _savingPrivacy
                  ? null
                  : (value) => unawaited(_toggleShareActivity(value)),
            ),
            const VoidDivider(indent: 56),
            ListTile(
              leading: const Icon(Icons.fingerprint_rounded, size: 22),
              title: const Text('Identity fingerprint'),
              subtitle: const Text('Verify your Ed25519 public key'),
              trailing: Icon(Icons.chevron_right_rounded, color: c.inkMuted),
              onTap: () => unawaited(_showFingerprintSheet(session)),
            ),
            const VoidDivider(indent: 56),
            ListTile(
              leading: const Icon(Icons.devices_outlined, size: 20),
              title: const Text('Active device'),
              subtitle: Text(
                session.deviceId,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: VoidTypography.mono.copyWith(
                  color: c.inkSecondary,
                  fontSize: 11,
                ),
              ),
            ),
            const VoidDivider(),
            Padding(
              padding: const EdgeInsets.all(VoidSpacing.lg),
              child: VoidButton(
                label: 'Sign out & wipe device keys',
                variant: VoidButtonVariant.destructive,
                icon: Icons.logout_rounded,
                onPressed: () => unawaited(_confirmSignOut()),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ThemeSegment extends StatelessWidget {
  const _ThemeSegment({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = VoidColors.of(context);
    return Expanded(
      child: InkWell(
        borderRadius: VoidRadii.smAll,
        onTap: onTap,
        child: Container(
          height: 36,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: selected ? c.surface3 : Colors.transparent,
            borderRadius: VoidRadii.smAll,
            border: selected ? Border.all(color: c.borderStrong) : null,
          ),
          child: Text(
            label,
            style: VoidTypography.meta.copyWith(
              color: selected ? c.inkPrimary : c.inkSecondary,
              fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
            ),
          ),
        ),
      ),
    );
  }
}
