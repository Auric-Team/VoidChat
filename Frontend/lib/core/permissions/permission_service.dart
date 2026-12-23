import 'dart:io';

import 'package:flutter/material.dart';
import 'package:permission_handler/permission_handler.dart';

import '../../app/theme/void_colors.dart';
import '../../app/theme/void_components.dart';
import '../../app/theme/void_typography.dart';

/// Core runtime permission item returned by [VoidPermissionService.getMissingCorePermissions].
enum VoidPermissionKind {
  camera,
  microphone,
  notifications,
  media,
  location,
}

@immutable
class VoidPermissionItem {
  const VoidPermissionItem({
    required this.kind,
    required this.title,
    required this.description,
    required this.icon,
  });

  final VoidPermissionKind kind;
  final String title;
  final String description;
  final IconData icon;
}

/// Handles runtime permission checks/requests with clean monochrome recovery
/// dialogs that guide users to system Settings when access is denied.
abstract final class VoidPermissionService {
  /// Inspects core permissions WITHOUT triggering OS dialogs.
  /// Returns only the permissions that are not yet granted/limited.
  static Future<List<VoidPermissionItem>> getMissingCorePermissions() async {
    final missing = <VoidPermissionItem>[];

    if (!_isUsable(await Permission.camera.status)) {
      missing.add(
        const VoidPermissionItem(
          kind: VoidPermissionKind.camera,
          title: 'Camera',
          description: 'Capture photos, videos, stories, and video calls.',
          icon: Icons.camera_alt_outlined,
        ),
      );
    }

    if (!_isUsable(await Permission.microphone.status)) {
      missing.add(
        const VoidPermissionItem(
          kind: VoidPermissionKind.microphone,
          title: 'Microphone',
          description: 'Record encrypted voice notes and join calls.',
          icon: Icons.mic_none_rounded,
        ),
      );
    }

    if (Platform.isAndroid || Platform.isIOS) {
      if (!_isUsable(await Permission.notification.status)) {
        missing.add(
          const VoidPermissionItem(
            kind: VoidPermissionKind.notifications,
            title: 'Notifications',
            description: 'Ring for incoming calls even when VoidChat is closed.',
            icon: Icons.notifications_none_rounded,
          ),
        );
      }
    }

    final photosOk = _isUsable(await Permission.photos.status);
    final storageOk = Platform.isAndroid
        ? _isUsable(await Permission.storage.status)
        : false;
    if (!photosOk && !storageOk) {
      missing.add(
        const VoidPermissionItem(
          kind: VoidPermissionKind.media,
          title: 'Photos & Media',
          description: 'Share images, videos, and files from your library.',
          icon: Icons.photo_library_outlined,
        ),
      );
    }

    if (!_isUsable(await Permission.locationWhenInUse.status)) {
      missing.add(
        const VoidPermissionItem(
          kind: VoidPermissionKind.location,
          title: 'Location',
          description: 'Share your current coordinates in encrypted chats.',
          icon: Icons.location_on_outlined,
        ),
      );
    }

    return missing;
  }

  /// Requests only the ungranted permissions in [items].
  static Future<void> requestMissingPermissions(
    List<VoidPermissionItem> items,
  ) async {
    final toRequest = <Permission>[];
    var wantsMedia = false;

    for (final item in items) {
      switch (item.kind) {
        case VoidPermissionKind.camera:
          toRequest.add(Permission.camera);
        case VoidPermissionKind.microphone:
          toRequest.add(Permission.microphone);
        case VoidPermissionKind.notifications:
          toRequest.add(Permission.notification);
        case VoidPermissionKind.media:
          wantsMedia = true;
          toRequest.add(Permission.photos);
        case VoidPermissionKind.location:
          toRequest.add(Permission.locationWhenInUse);
      }
    }

    if (toRequest.isEmpty) return;
    final results = await toRequest.request();

    if (wantsMedia &&
        Platform.isAndroid &&
        !_isUsable(results[Permission.photos] ?? PermissionStatus.denied)) {
      await Permission.storage.request();
    }
  }
  static Future<bool> ensureCamera(BuildContext context) {
    return _ensureSingle(
      context,
      permission: Permission.camera,
      title: 'Camera access needed',
      description:
          'Allow camera access to capture photos, stories, and profile pictures.',
      icon: Icons.camera_alt_outlined,
    );
  }

  static Future<bool> ensureMicrophone(BuildContext context) {
    return _ensureSingle(
      context,
      permission: Permission.microphone,
      title: 'Microphone access needed',
      description:
          'Allow microphone access to record and send encrypted voice messages.',
      icon: Icons.mic_none_rounded,
    );
  }

  static Future<bool> ensureNotifications(BuildContext context) async {
    if (!Platform.isAndroid && !Platform.isIOS) return true;
    return _ensureSingle(
      context,
      permission: Permission.notification,
      title: 'Notification access needed',
      description:
          'Allow notifications so incoming encrypted voice and video calls ring reliably even when VoidChat is closed.',
      icon: Icons.notifications_none_rounded,
    );
  }

  static Future<bool> ensureLocation(BuildContext context) async {
    return _ensureSingle(
      context,
      permission: Permission.locationWhenInUse,
      title: 'Location access needed',
      description:
          'Allow location access to share your current coordinates inside an encrypted chat message.',
      icon: Icons.location_on_outlined,
    );
  }

  static Future<bool> ensureGallery(BuildContext context) async {
    final photosStatus = await Permission.photos.status;
    if (_isUsable(photosStatus)) return true;

    final requestedPhotos = await Permission.photos.request();
    if (_isUsable(requestedPhotos)) return true;

    // Older Android (<= 12 / API 32) falls back to READ_EXTERNAL_STORAGE.
    if (Platform.isAndroid && !requestedPhotos.isGranted && !requestedPhotos.isLimited) {
      final storageStatus = await Permission.storage.status;
      if (_isUsable(storageStatus)) return true;
      final requestedStorage = await Permission.storage.request();
      if (_isUsable(requestedStorage)) return true;
    }

    if (!context.mounted) return false;
    await _showSettingsDialog(
      context,
      title: 'Photo library access needed',
      description:
          'Allow access to your photos so you can share images in chats, stories, and feed posts.',
      icon: Icons.photo_library_outlined,
    );
    return false;
  }

  static Future<bool> ensureCameraAndMic(BuildContext context) async {
    final statuses = await <Permission>[
      Permission.camera,
      Permission.microphone,
    ].request();

    final camOk = _isUsable(statuses[Permission.camera] ?? PermissionStatus.denied);
    final micOk = _isUsable(statuses[Permission.microphone] ?? PermissionStatus.denied);
    if (camOk && micOk) return true;

    if (!context.mounted) return false;
    final missing = !camOk && !micOk
        ? 'camera and microphone'
        : (!camOk ? 'camera' : 'microphone');
    await _showSettingsDialog(
      context,
      title: 'Permissions required',
      description:
          'Allow $missing access in Settings to capture photos and record audio.',
      icon: Icons.perm_camera_mic_outlined,
    );
    return false;
  }

  static Future<bool> _ensureSingle(
    BuildContext context, {
    required Permission permission,
    required String title,
    required String description,
    required IconData icon,
  }) async {
    final current = await permission.status;
    if (_isUsable(current)) return true;

    final requested = await permission.request();
    if (_isUsable(requested)) return true;

    if (!context.mounted) return false;
    await _showSettingsDialog(
      context,
      title: title,
      description: description,
      icon: icon,
    );
    return false;
  }

  static bool _isUsable(PermissionStatus status) {
    return status.isGranted || status.isLimited || status.isProvisional;
  }

  static Future<void> _showSettingsDialog(
    BuildContext context, {
    required String title,
    required String description,
    required IconData icon,
  }) async {
    final c = VoidColors.of(context);
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => Dialog(
        backgroundColor: c.surface1,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: VoidRadii.lgAll,
          side: BorderSide(color: c.borderStrong, width: 1),
        ),
        child: Padding(
          padding: const EdgeInsets.all(VoidSpacing.xl),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(
                  color: c.surface2,
                  borderRadius: VoidRadii.mdAll,
                  border: Border.all(color: c.border, width: 1),
                ),
                alignment: Alignment.center,
                child: Icon(icon, size: 20, color: c.inkPrimary),
              ),
              const SizedBox(height: VoidSpacing.lg),
              Text(
                title,
                style: VoidTypography.title.copyWith(color: c.inkPrimary),
              ),
              const SizedBox(height: VoidSpacing.sm),
              Text(
                description,
                style: VoidTypography.body.copyWith(color: c.inkSecondary),
              ),
              const SizedBox(height: VoidSpacing.xl),
              Row(
                children: [
                  Expanded(
                    child: VoidButton(
                      label: 'Not now',
                      variant: VoidButtonVariant.secondary,
                      compact: true,
                      onPressed: () => Navigator.of(dialogContext).pop(),
                    ),
                  ),
                  const SizedBox(width: VoidSpacing.sm),
                  Expanded(
                    child: VoidButton(
                      label: 'Open Settings',
                      variant: VoidButtonVariant.primary,
                      compact: true,
                      onPressed: () {
                        Navigator.of(dialogContext).pop();
                        openAppSettings();
                      },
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
