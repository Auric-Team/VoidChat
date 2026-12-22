import 'package:flutter/material.dart';

import '../../../app/theme/void_colors.dart';
import '../../../app/theme/void_components.dart';

/// Original VoidChat active-in-app signal: a crisp double-ring concentric
/// live-signal badge. Shown strictly when a peer has a foreground socket open
/// (`status == 'active'`). Renders nothing when offline.
class VoidActiveBadge extends StatelessWidget {
  const VoidActiveBadge({
    super.key,
    this.size = 12,
  });

  final double size;

  @override
  Widget build(BuildContext context) {
    final c = VoidColors.of(context);
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: c.canvas,
        shape: BoxShape.circle,
        border: Border.all(color: c.online, width: 1.5),
      ),
      alignment: Alignment.center,
      child: Container(
        width: (size * 0.42).clamp(3.0, 6.0),
        height: (size * 0.42).clamp(3.0, 6.0),
        decoration: BoxDecoration(
          color: c.online,
          shape: BoxShape.circle,
        ),
      ),
    );
  }
}

/// Wraps [VoidAvatar] with VoidChat's concentric [VoidActiveBadge] instead of
/// the default filled circle dot.
class VoidAvatarWithPresence extends StatelessWidget {
  const VoidAvatarWithPresence({
    super.key,
    required this.displayName,
    this.imageUrl,
    this.httpHeaders,
    this.size = 44,
    this.isActive = false,
    this.showPresence = true,
    this.isGroup = false,
  });

  final String displayName;
  final String? imageUrl;
  final Map<String, String>? httpHeaders;
  final double size;
  final bool isActive;
  final bool showPresence;
  final bool isGroup;

  @override
  Widget build(BuildContext context) {
    final avatar = VoidAvatar(
      displayName: displayName,
      imageUrl: imageUrl,
      httpHeaders: httpHeaders,
      size: size,
      isOnline: false,
      showOnlineIndicator: false,
      isGroup: isGroup,
    );

    if (!showPresence || isGroup || !isActive) return avatar;

    final badgeSize = (size * 0.28).clamp(11.0, 15.0);
    return SizedBox(
      width: size,
      height: size,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          avatar,
          Positioned(
            right: -1,
            bottom: -1,
            child: VoidActiveBadge(size: badgeSize),
          ),
        ],
      ),
    );
  }
}
