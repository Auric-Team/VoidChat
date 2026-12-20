import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart';
import '../../app/theme/void_colors.dart';
import '../../app/theme/void_components.dart';
import '../../app/theme/void_typography.dart';

/// Monochrome Phase-3-ready Stories rail & chronological Feed tab.
/// Binds strictly to live session state with zero placeholder posts.
class StoriesFeedScreen extends ConsumerWidget {
  const StoriesFeedScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = VoidColors.of(context);
    final session = ref.watch(authStateProvider).session;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Feed'),
      ),
      body: CustomScrollView(
        slivers: [
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(
                VoidSpacing.lg,
                VoidSpacing.lg,
                VoidSpacing.lg,
                VoidSpacing.md,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'STORIES',
                    style: VoidTypography.micro.copyWith(
                      color: c.inkMuted,
                      fontWeight: FontWeight.w600,
                      letterSpacing: 0.8,
                    ),
                  ),
                  const SizedBox(height: VoidSpacing.md),
                  Row(
                    children: [
                      Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Stack(
                            clipBehavior: Clip.none,
                            children: [
                              Container(
                                width: 58,
                                height: 58,
                                padding: const EdgeInsets.all(2),
                                decoration: BoxDecoration(
                                  shape: BoxShape.circle,
                                  border: Border.all(
                                    color: c.borderStrong,
                                    width: 1,
                                  ),
                                ),
                                child: VoidAvatar(
                                  displayName: session?.displayName ?? 'You',
                                  imageUrl: session?.avatarUrl,
                                  size: 52,
                                ),
                              ),
                              Positioned(
                                right: -1,
                                bottom: -1,
                                child: Container(
                                  width: 20,
                                  height: 20,
                                  decoration: BoxDecoration(
                                    color: c.accent,
                                    shape: BoxShape.circle,
                                    border: Border.all(
                                      color: c.canvas,
                                      width: 2,
                                    ),
                                  ),
                                  child: Icon(
                                    Icons.add_rounded,
                                    size: 13,
                                    color: c.accentInk,
                                  ),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: VoidSpacing.xs + 2),
                          Text(
                            'Your story',
                            style: VoidTypography.micro.copyWith(
                              color: c.inkSecondary,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(width: VoidSpacing.lg),
                      Expanded(
                        child: Text(
                          '24-hour stories from contacts you follow appear here.',
                          style: VoidTypography.meta.copyWith(
                            color: c.inkMuted,
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
          const SliverToBoxAdapter(child: VoidDivider()),
          SliverFillRemaining(
            hasScrollBody: false,
            child: Center(
              child: Padding(
                padding: const EdgeInsets.all(VoidSpacing.xxl),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      width: 52,
                      height: 52,
                      decoration: BoxDecoration(
                        color: c.surface1,
                        shape: BoxShape.circle,
                        border: Border.all(color: c.border),
                      ),
                      alignment: Alignment.center,
                      child: Icon(
                        Icons.dynamic_feed_outlined,
                        size: 24,
                        color: c.inkSecondary,
                      ),
                    ),
                    const SizedBox(height: VoidSpacing.lg),
                    Text(
                      'No posts yet',
                      style: VoidTypography.title.copyWith(color: c.inkPrimary),
                    ),
                    const SizedBox(height: VoidSpacing.xs + 2),
                    Text(
                      'Follow people to see their 24-hour stories and posts here.',
                      style: VoidTypography.meta.copyWith(color: c.inkSecondary),
                      textAlign: TextAlign.center,
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
