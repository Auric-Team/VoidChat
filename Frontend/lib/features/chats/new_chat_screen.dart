import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../app/providers.dart';
import '../../app/theme/void_colors.dart';
import '../../app/theme/void_components.dart';
import '../../app/theme/void_typography.dart';
import '../../core/network/api_client.dart';
import 'chat_models.dart';
import 'chat_repository.dart';

class NewChatScreen extends ConsumerStatefulWidget {
  const NewChatScreen({super.key});

  @override
  ConsumerState<NewChatScreen> createState() => _NewChatScreenState();
}

class _NewChatScreenState extends ConsumerState<NewChatScreen> {
  final _searchController = TextEditingController();
  final _groupTitleController = TextEditingController();
  Timer? _debounce;

  bool _groupMode = false;
  bool _searching = false;
  bool _creating = false;
  String? _error;
  List<UserSearchResult> _results = const <UserSearchResult>[];
  final Map<String, UserSearchResult> _selected = <String, UserSearchResult>{};

  @override
  void dispose() {
    _debounce?.cancel();
    _searchController.dispose();
    _groupTitleController.dispose();
    super.dispose();
  }

  void _onQueryChanged(String value) {
    _debounce?.cancel();
    final trimmed = value.trim();
    if (trimmed.isEmpty) {
      setState(() {
        _results = const <UserSearchResult>[];
        _searching = false;
        _error = null;
      });
      return;
    }

    _debounce = Timer(const Duration(milliseconds: 280), () async {
      if (!mounted) return;
      setState(() {
        _searching = true;
        _error = null;
      });
      try {
        final users = await ref.read(chatRepositoryProvider).searchUsers(trimmed);
        if (!mounted) return;
        setState(() {
          _results = users;
          _searching = false;
        });
      } catch (err) {
        if (!mounted) return;
        setState(() {
          _searching = false;
          _error = ApiClient.extractErrorMessage(err, fallback: 'Search failed.');
        });
      }
    });
  }

  Future<void> _openDm(UserSearchResult user) async {
    setState(() {
      _creating = true;
      _error = null;
    });
    try {
      final convId = await ref.read(chatRepositoryProvider).openOrCreateDm(user.id);
      if (!mounted) return;
      context.pushReplacement('/chat/$convId');
    } catch (err) {
      if (!mounted) return;
      setState(() {
        _creating = false;
        _error = ApiClient.extractErrorMessage(err, fallback: 'Could not open chat.');
      });
    }
  }

  Future<void> _createGroup() async {
    final title = _groupTitleController.text.trim();
    if (title.isEmpty) {
      setState(() => _error = 'Enter a group name.');
      return;
    }
    if (_selected.isEmpty) {
      setState(() => _error = 'Select at least one member.');
      return;
    }

    setState(() {
      _creating = true;
      _error = null;
    });
    try {
      final convId = await ref.read(chatRepositoryProvider).createGroup(
            title: title,
            memberIds: _selected.keys.toList(growable: false),
          );
      if (!mounted) return;
      context.pushReplacement('/chat/$convId');
    } catch (err) {
      if (!mounted) return;
      setState(() {
        _creating = false;
        _error = ApiClient.extractErrorMessage(err, fallback: 'Could not create group.');
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = VoidColors.of(context);
    final authHeaders = ref.watch(authHeadersProvider).asData?.value;

    return Scaffold(
      appBar: AppBar(
        leading: VoidIconButton(
          icon: Icons.arrow_back_rounded,
          onPressed: () => context.pop(),
        ),
        title: Text(_groupMode ? 'New group' : 'New chat'),
        actions: [
          TextButton(
            onPressed: _creating
                ? null
                : () {
                    setState(() {
                      _groupMode = !_groupMode;
                      _error = null;
                      if (!_groupMode) _selected.clear();
                    });
                  },
            style: TextButton.styleFrom(
              foregroundColor: c.inkPrimary,
              textStyle: VoidTypography.meta.copyWith(fontWeight: FontWeight.w600),
            ),
            child: Text(_groupMode ? 'Direct' : 'New group'),
          ),
          const SizedBox(width: VoidSpacing.xs),
        ],
      ),
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (_groupMode) ...[
            Padding(
              padding: const EdgeInsets.fromLTRB(
                VoidSpacing.lg,
                VoidSpacing.md,
                VoidSpacing.lg,
                0,
              ),
              child: VoidTextField(
                controller: _groupTitleController,
                label: 'Group name',
                hint: 'Core team',
                maxLength: 80,
                enabled: !_creating,
              ),
            ),
            if (_selected.isNotEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(
                  VoidSpacing.lg,
                  VoidSpacing.md,
                  VoidSpacing.lg,
                  0,
                ),
                child: Wrap(
                  spacing: VoidSpacing.sm,
                  runSpacing: VoidSpacing.sm,
                  children: _selected.values.map((u) {
                    return InputChip(
                      label: Text(
                        '@${u.username}',
                        style: VoidTypography.micro.copyWith(color: c.inkPrimary),
                      ),
                      backgroundColor: c.surface2,
                      side: BorderSide(color: c.borderStrong),
                      deleteIconColor: c.inkSecondary,
                      onDeleted: _creating
                          ? null
                          : () => setState(() => _selected.remove(u.id)),
                    );
                  }).toList(growable: false),
                ),
              ),
          ],
          Padding(
            padding: const EdgeInsets.fromLTRB(
              VoidSpacing.lg,
              VoidSpacing.md,
              VoidSpacing.lg,
              VoidSpacing.md,
            ),
            child: VoidTextField(
              controller: _searchController,
              hint: 'Search by @username',
              prefixIcon: Icons.search_rounded,
              autofocus: !_groupMode,
              enabled: !_creating,
              onChanged: _onQueryChanged,
            ),
          ),
          if (_error != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(
                VoidSpacing.lg,
                0,
                VoidSpacing.lg,
                VoidSpacing.sm,
              ),
              child: Text(
                _error!,
                style: VoidTypography.meta.copyWith(color: c.destructive),
              ),
            ),
          const VoidDivider(),
          Expanded(
            child: _searching
                ? Center(
                    child: SizedBox(
                      width: 22,
                      height: 22,
                      child: CircularProgressIndicator(
                        strokeWidth: 1.8,
                        valueColor: AlwaysStoppedAnimation<Color>(c.inkSecondary),
                      ),
                    ),
                  )
                : _results.isEmpty
                    ? Center(
                        child: Text(
                          _searchController.text.trim().isEmpty
                              ? 'Type a @username to find people'
                              : 'No users found',
                          style: VoidTypography.meta.copyWith(color: c.inkMuted),
                        ),
                      )
                    : ListView.separated(
                        itemCount: _results.length,
                        separatorBuilder: (_, _) => const VoidDivider(indent: 72),
                        itemBuilder: (context, index) {
                          final user = _results[index];
                          final isSelected = _selected.containsKey(user.id);
                          return InkWell(
                            onTap: _creating
                                ? null
                                : () {
                                    if (_groupMode) {
                                      setState(() {
                                        if (isSelected) {
                                          _selected.remove(user.id);
                                        } else {
                                          _selected[user.id] = user;
                                        }
                                      });
                                    } else {
                                      _openDm(user);
                                    }
                                  },
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: VoidSpacing.lg,
                                vertical: VoidSpacing.md,
                              ),
                              child: Row(
                                children: [
                                  VoidAvatar(
                                    displayName: user.displayName,
                                    imageUrl: user.avatarUrl,
                                    httpHeaders: authHeaders,
                                    size: 42,
                                  ),
                                  const SizedBox(width: VoidSpacing.md),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Text(
                                          user.displayName,
                                          style: VoidTypography.body.copyWith(
                                            color: c.inkPrimary,
                                            fontWeight: FontWeight.w500,
                                          ),
                                        ),
                                        Text(
                                          '@${user.username}',
                                          style: VoidTypography.meta.copyWith(
                                            color: c.inkSecondary,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                  if (_groupMode)
                                    Icon(
                                      isSelected
                                          ? Icons.check_circle_rounded
                                          : Icons.circle_outlined,
                                      size: 20,
                                      color: isSelected
                                          ? c.inkPrimary
                                          : c.inkMuted,
                                    )
                                  else
                                    Icon(
                                      Icons.chevron_right_rounded,
                                      size: 20,
                                      color: c.inkMuted,
                                    ),
                                ],
                              ),
                            ),
                          );
                        },
                      ),
          ),
          if (_groupMode)
            SafeArea(
              top: false,
              child: Container(
                padding: const EdgeInsets.all(VoidSpacing.lg),
                decoration: BoxDecoration(
                  color: c.canvas,
                  border: Border(top: BorderSide(color: c.border)),
                ),
                child: VoidButton(
                  label: 'Create group (${_selected.length})',
                  isLoading: _creating,
                  onPressed: _selected.isEmpty ? null : _createGroup,
                ),
              ),
            ),
        ],
      ),
    );
  }
}
