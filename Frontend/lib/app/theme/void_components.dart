import 'dart:math' as math;

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/network/api_config.dart';
import 'void_colors.dart';
import 'void_typography.dart';

enum VoidButtonVariant { primary, secondary, ghost, destructive }

/// Flat, zero-elevation button with hairline borders and subtle haptic tap.
class VoidButton extends StatelessWidget {
  const VoidButton({
    super.key,
    required this.label,
    required this.onPressed,
    this.variant = VoidButtonVariant.primary,
    this.icon,
    this.isLoading = false,
    this.expanded = true,
    this.compact = false,
  });

  final String label;
  final VoidCallback? onPressed;
  final VoidButtonVariant variant;
  final IconData? icon;
  final bool isLoading;
  final bool expanded;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final c = VoidColors.of(context);
    final enabled = onPressed != null && !isLoading;

    final (Color bg, Color fg, Color border) = switch (variant) {
      VoidButtonVariant.primary => (
          enabled ? c.accent : c.surface3,
          enabled ? c.accentInk : c.inkMuted,
          Colors.transparent,
        ),
      VoidButtonVariant.secondary => (
          c.surface1,
          enabled ? c.inkPrimary : c.inkMuted,
          enabled ? c.borderStrong : c.border,
        ),
      VoidButtonVariant.ghost => (
          Colors.transparent,
          enabled ? c.inkPrimary : c.inkMuted,
          Colors.transparent,
        ),
      VoidButtonVariant.destructive => (
          enabled ? c.destructiveSurface : c.surface2,
          enabled ? c.destructive : c.inkMuted,
          enabled ? c.destructive.withValues(alpha: 0.35) : c.border,
        ),
    };

    final height = compact ? 36.0 : 48.0;
    final horizontalPadding = compact ? VoidSpacing.md : VoidSpacing.lg;

    final content = Row(
      mainAxisSize: expanded ? MainAxisSize.max : MainAxisSize.min,
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        if (isLoading)
          SizedBox(
            width: 16,
            height: 16,
            child: CircularProgressIndicator(
              strokeWidth: 1.75,
              valueColor: AlwaysStoppedAnimation<Color>(fg),
            ),
          )
        else ...[
          if (icon != null) ...[
            Icon(icon, size: compact ? 16 : 18, color: fg),
            const SizedBox(width: VoidSpacing.sm),
          ],
          Flexible(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: VoidTypography.meta.copyWith(
                color: fg,
                fontWeight: FontWeight.w600,
                fontSize: compact ? 13 : 14,
              ),
            ),
          ),
        ],
      ],
    );

    return SizedBox(
      width: expanded ? double.infinity : null,
      height: height,
      child: Material(
        color: bg,
        shape: RoundedRectangleBorder(
          borderRadius: VoidRadii.mdAll,
          side: BorderSide(color: border, width: border == Colors.transparent ? 0 : 1),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: enabled
              ? () {
                  HapticFeedback.lightImpact();
                  onPressed!();
                }
              : null,
          child: Padding(
            padding: EdgeInsets.symmetric(horizontal: horizontalPadding),
            child: content,
          ),
        ),
      ),
    );
  }
}

/// Hairline-bordered monochrome text input with optional label and prefix/suffix.
class VoidTextField extends StatelessWidget {
  const VoidTextField({
    super.key,
    this.controller,
    this.focusNode,
    this.label,
    this.hint,
    this.errorText,
    this.prefix,
    this.suffix,
    this.prefixIcon,
    this.obscureText = false,
    this.enabled = true,
    this.readOnly = false,
    this.autofocus = false,
    this.maxLines = 1,
    this.minLines,
    this.maxLength,
    this.keyboardType,
    this.textInputAction,
    this.textCapitalization = TextCapitalization.none,
    this.inputFormatters,
    this.onChanged,
    this.onSubmitted,
    this.onTap,
  });

  final TextEditingController? controller;
  final FocusNode? focusNode;
  final String? label;
  final String? hint;
  final String? errorText;
  final Widget? prefix;
  final Widget? suffix;
  final IconData? prefixIcon;
  final bool obscureText;
  final bool enabled;
  final bool readOnly;
  final bool autofocus;
  final int? maxLines;
  final int? minLines;
  final int? maxLength;
  final TextInputType? keyboardType;
  final TextInputAction? textInputAction;
  final TextCapitalization textCapitalization;
  final List<TextInputFormatter>? inputFormatters;
  final ValueChanged<String>? onChanged;
  final ValueChanged<String>? onSubmitted;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final c = VoidColors.of(context);

    final field = TextField(
      controller: controller,
      focusNode: focusNode,
      obscureText: obscureText,
      enabled: enabled,
      readOnly: readOnly,
      autofocus: autofocus,
      maxLines: obscureText ? 1 : maxLines,
      minLines: minLines,
      maxLength: maxLength,
      keyboardType: keyboardType,
      textInputAction: textInputAction,
      textCapitalization: textCapitalization,
      inputFormatters: inputFormatters,
      onChanged: onChanged,
      onSubmitted: onSubmitted,
      onTap: onTap,
      cursorColor: c.inkPrimary,
      style: VoidTypography.body.copyWith(color: c.inkPrimary),
      decoration: InputDecoration(
        hintText: hint,
        errorText: errorText,
        counterText: '',
        prefixIcon: prefix ??
            (prefixIcon != null
                ? Icon(prefixIcon, size: 18, color: c.inkMuted)
                : null),
        suffixIcon: suffix,
      ),
    );

    if (label == null) return field;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          label!,
          style: VoidTypography.meta.copyWith(color: c.inkSecondary),
        ),
        const SizedBox(height: VoidSpacing.xs + 2),
        field,
      ],
    );
  }
}

/// Circular monochrome avatar with optional cached network image and online dot.
///
/// Relative `/api/media/...` paths are resolved against [ApiConfig.baseUrl].
class VoidAvatar extends StatelessWidget {
  const VoidAvatar({
    super.key,
    required this.displayName,
    this.imageUrl,
    this.httpHeaders,
    this.size = 44,
    this.isOnline = false,
    this.showOnlineIndicator = false,
    this.isGroup = false,
  });

  final String displayName;
  final String? imageUrl;
  final Map<String, String>? httpHeaders;
  final double size;
  final bool isOnline;
  final bool showOnlineIndicator;
  final bool isGroup;

  String get _initials {
    final cleaned = displayName.trim();
    if (cleaned.isEmpty) return '?';
    final parts = cleaned.split(RegExp(r'\s+')).where((p) => p.isNotEmpty).toList();
    if (parts.length == 1) {
      return parts.first.characters.take(2).toString().toUpperCase();
    }
    return (parts.first.characters.first + parts.last.characters.first)
        .toUpperCase();
  }

  @override
  Widget build(BuildContext context) {
    final c = VoidColors.of(context);
    final rawUrl = imageUrl?.trim() ?? '';
    final hasUrl = rawUrl.isNotEmpty;
    final resolvedUrl = hasUrl ? ApiConfig.resolveUrl(rawUrl) : '';
    final cachePx = math.max(256, (size * 3.5).round());
    final fontSize = (size * 0.34).clamp(11.0, 24.0);
    final dotSize = (size * 0.24).clamp(8.0, 12.0);

    final circle = Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: c.surface2,
        shape: BoxShape.circle,
        border: Border.all(color: c.border, width: 1),
      ),
      clipBehavior: Clip.antiAlias,
      alignment: Alignment.center,
      child: hasUrl
          ? CachedNetworkImage(
              imageUrl: resolvedUrl,
              httpHeaders: httpHeaders,
              width: size,
              height: size,
              memCacheWidth: cachePx,
              memCacheHeight: cachePx,
              filterQuality: FilterQuality.high,
              fit: BoxFit.cover,
              placeholder: (_, _) => _buildFallback(c, fontSize),
              errorWidget: (_, _, _) => _buildFallback(c, fontSize),
            )
          : _buildFallback(c, fontSize),
    );

    if (!showOnlineIndicator || !isOnline) return circle;

    return SizedBox(
      width: size,
      height: size,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          circle,
          Positioned(
            right: 0,
            bottom: 0,
            child: Container(
              width: dotSize,
              height: dotSize,
              decoration: BoxDecoration(
                color: c.online,
                shape: BoxShape.circle,
                border: Border.all(color: c.canvas, width: 2),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildFallback(VoidColors c, double fontSize) {
    if (isGroup && displayName.trim().isEmpty) {
      return Icon(Icons.group_outlined, size: fontSize * 1.25, color: c.inkSecondary);
    }
    return Text(
      _initials,
      style: TextStyle(
        fontSize: fontSize,
        fontWeight: FontWeight.w600,
        letterSpacing: -0.2,
        color: c.inkPrimary,
      ),
    );
  }
}

/// Crisp 1px hairline divider.
class VoidDivider extends StatelessWidget {
  const VoidDivider({
    super.key,
    this.indent = 0,
    this.endIndent = 0,
    this.thickness = 1,
  });

  final double indent;
  final double endIndent;
  final double thickness;

  @override
  Widget build(BuildContext context) {
    return Divider(
      height: thickness,
      thickness: thickness,
      indent: indent,
      endIndent: endIndent,
      color: VoidColors.of(context).border,
    );
  }
}

/// Minimal 40x40 icon button with optional hairline border.
class VoidIconButton extends StatelessWidget {
  const VoidIconButton({
    super.key,
    required this.icon,
    required this.onPressed,
    this.tooltip,
    this.bordered = false,
    this.size = 40,
    this.iconSize = 20,
    this.color,
    this.backgroundColor,
    this.canRequestFocus = true,
  });

  final IconData icon;
  final VoidCallback? onPressed;
  final String? tooltip;
  final bool bordered;
  final double size;
  final double iconSize;
  final Color? color;
  final Color? backgroundColor;
  final bool canRequestFocus;

  @override
  Widget build(BuildContext context) {
    final c = VoidColors.of(context);
    final enabled = onPressed != null;
    final fg = color ?? (enabled ? c.inkPrimary : c.inkMuted);

    final button = SizedBox(
      width: size,
      height: size,
      child: Material(
        color: backgroundColor ?? (bordered ? c.surface1 : Colors.transparent),
        shape: CircleBorder(
          side: bordered
              ? BorderSide(color: c.border, width: 1)
              : BorderSide.none,
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          canRequestFocus: canRequestFocus,
          onTap: enabled
              ? () {
                  HapticFeedback.selectionClick();
                  onPressed!();
                }
              : null,
          child: Center(
            child: Icon(icon, size: iconSize, color: fg),
          ),
        ),
      ),
    );

    if (tooltip == null) return button;
    return Tooltip(message: tooltip!, child: button);
  }
}

/// Consistent header for modal bottom sheets with grab handle and hairline rule.
class VoidSheetHeader extends StatelessWidget {
  const VoidSheetHeader({
    super.key,
    required this.title,
    this.subtitle,
    this.trailing,
  });

  final String title;
  final String? subtitle;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final c = VoidColors.of(context);
    return Column(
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
          padding: const EdgeInsets.fromLTRB(
            VoidSpacing.lg,
            VoidSpacing.md,
            VoidSpacing.md,
            VoidSpacing.md,
          ),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      title,
                      style: VoidTypography.title.copyWith(color: c.inkPrimary),
                    ),
                    if (subtitle != null) ...[
                      const SizedBox(height: 2),
                      Text(
                        subtitle!,
                        style: VoidTypography.meta.copyWith(color: c.inkSecondary),
                      ),
                    ],
                  ],
                ),
              ),
              ?trailing,
            ],
          ),
        ),
        const VoidDivider(),
      ],
    );
  }
}

/// Cached network image helper that resolves relative `/api/media/...` paths
/// and forwards optional bearer headers for authenticated media routes.
class VoidNetworkImage extends StatelessWidget {
  const VoidNetworkImage({
    super.key,
    required this.url,
    this.httpHeaders,
    this.fit = BoxFit.cover,
    this.width,
    this.height,
    this.borderRadius,
    this.placeholder,
    this.errorWidget,
  });

  final String url;
  final Map<String, String>? httpHeaders;
  final BoxFit fit;
  final double? width;
  final double? height;
  final BorderRadius? borderRadius;
  final Widget? placeholder;
  final Widget? errorWidget;

  @override
  Widget build(BuildContext context) {
    final c = VoidColors.of(context);
    final resolved = ApiConfig.resolveUrl(url);

    Widget image = CachedNetworkImage(
      imageUrl: resolved,
      httpHeaders: httpHeaders,
      fit: fit,
      width: width,
      height: height,
      placeholder: (_, _) =>
          placeholder ??
          Container(
            width: width,
            height: height,
            color: c.surface2,
          ),
      errorWidget: (_, _, _) =>
          errorWidget ??
          Container(
            width: width,
            height: height,
            color: c.surface2,
            alignment: Alignment.center,
            child: Icon(
              Icons.broken_image_outlined,
              size: 22,
              color: c.inkMuted,
            ),
          ),
    );

    if (borderRadius != null) {
      image = ClipRRect(borderRadius: borderRadius!, child: image);
    }
    return image;
  }
}
