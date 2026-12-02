import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/models/models.dart';
import '../../core/providers.dart';
import '../../core/theme/vibin_theme.dart';
import '../../core/widgets/common.dart';
import '../../core/widgets/street.dart';

/// Мои блокировки: GET /me/blocks (пагинация), разблокировка DELETE /me/blocks/:userId.
class BlockedUsersScreen extends ConsumerStatefulWidget {
  const BlockedUsersScreen({super.key});

  @override
  ConsumerState<BlockedUsersScreen> createState() => _BlockedUsersScreenState();
}

class _BlockedUsersScreenState extends ConsumerState<BlockedUsersScreen> {
  final _items = <PublicUser>[];
  String? _cursor;
  bool _loading = true;
  bool _loadingMore = false;
  Object? _error;
  final Set<String> _busy = {};
  final _scroll = ScrollController();

  @override
  void initState() {
    super.initState();
    _scroll.addListener(() {
      if (_scroll.position.pixels > _scroll.position.maxScrollExtent - 200) _more();
    });
    _load();
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final p = await ref.read(apiProvider).blocks();
      if (!mounted) return;
      setState(() {
        _items
          ..clear()
          ..addAll(p.items);
        _cursor = p.nextCursor;
        _loading = false;
      });
    } catch (e) {
      if (mounted) {
        setState(() {
          _error = e;
          _loading = false;
        });
      }
    }
  }

  Future<void> _more() async {
    final c = _cursor;
    if (c == null || _loadingMore) return;
    _loadingMore = true;
    try {
      final p = await ref.read(apiProvider).blocks(cursor: c);
      if (!mounted) return;
      setState(() {
        final ids = _items.map((e) => e.userId).toSet();
        _items.addAll(p.items.where((e) => !ids.contains(e.userId)));
        _cursor = p.nextCursor;
      });
    } on Exception catch (_) {
      // Курсор мог истечь — начинаем с первой страницы.
      _load();
    } finally {
      _loadingMore = false;
    }
  }

  Future<void> _unblock(PublicUser u) async {
    setState(() => _busy.add(u.userId));
    try {
      await ref.read(apiProvider).unblock(u.userId);
      if (!mounted) return;
      setState(() => _items.removeWhere((e) => e.userId == u.userId));
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('${u.displayName} разблокирован(а)')));
    } catch (e) {
      if (mounted) showError(context, e);
    } finally {
      if (mounted) setState(() => _busy.remove(u.userId));
    }
  }

  @override
  Widget build(BuildContext context) {
    final vc = context.vc;
    return Scaffold(
      backgroundColor: vc.bg,
      body: Stack(fit: StackFit.expand, children: [
        SafeArea(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
              child: Row(children: [
                RoundIconButton(
                  icon: Icons.arrow_back_rounded,
                  label: 'Назад',
                  onTap: () => context.canPop() ? context.pop() : context.go('/profile'),
                ),
                const SizedBox(width: VibinSpace.s),
                Expanded(
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: Alignment.centerLeft,
                    child: Text('Заблокированные', style: VibinType.display(VibinScale.h4, color: vc.text, weight: FontWeight.w700)),
                  ),
                ),
              ]),
            ),
            Expanded(
              child: _loading
                  ? const Center(child: CircularProgressIndicator())
                  : _error != null
                      ? ErrorState(error: _error!, onRetry: _load)
                      : _items.isEmpty
                          ? Center(
                              child: Padding(
                                padding: const EdgeInsets.all(24),
                                child: Clipping(
                                  seed: 9,
                                  child: Text('Список пуст. И это прекрасно.',
                                      style: VibinType.news(16, color: VibinPalette.newsInk)),
                                ),
                              ),
                            )
                          : RefreshIndicator(
                              onRefresh: _load,
                              child: ListView.separated(
                                controller: _scroll,
                                padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
                                itemCount: _items.length,
                                separatorBuilder: (_, __) => const SizedBox(height: 8),
                                itemBuilder: (_, i) {
                                  final u = _items[i];
                                  return Container(
                                    padding: const EdgeInsets.all(VibinSpace.s),
                                    decoration: BoxDecoration(
                                      color: vc.surface,
                                      borderRadius: BorderRadius.circular(VibinRadius.card),
                                      border: Border.all(color: vc.line, width: 2),
                                    ),
                                    child: Row(children: [
                                      VibinAvatar(id: u.userId, name: u.displayName, url: u.avatarUrl, size: 46),
                                      const SizedBox(width: 12),
                                      Expanded(
                                        child: Text(u.displayName,
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: VibinType.ui(15, color: vc.text, weight: FontWeight.w800)),
                                      ),
                                      const SizedBox(width: 8),
                                      Flexible(
                                        child: VibinButton(
                                          'Разблокировать',
                                          kind: VibinButtonKind.outline,
                                          expand: false,
                                          loading: _busy.contains(u.userId),
                                          onPressed: () => _unblock(u),
                                        ),
                                      ),
                                    ]),
                                  );
                                },
                              ),
                            ),
            ),
          ]),
        ),
        const Positioned.fill(child: GrainOverlay()),
      ]),
    );
  }
}
