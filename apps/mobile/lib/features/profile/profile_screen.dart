import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:image_picker/image_picker.dart';

import '../../core/api/api_error.dart';
import '../../core/models/models.dart';
import '../../core/providers.dart';
import '../../core/push/push_setting.dart';
import '../../core/theme/vibin_theme.dart';
import '../../core/widgets/common.dart';
import '../../core/widgets/depth.dart';
import '../../core/widgets/street.dart';

/// Профиль: аватар-полароид, имя и описание, интересы (полная замена), тема,
/// блокировки, выход и удаление аккаунта.
class ProfileScreen extends ConsumerStatefulWidget {
  const ProfileScreen({super.key});

  @override
  ConsumerState<ProfileScreen> createState() => _ProfileScreenState();
}

class _ProfileScreenState extends ConsumerState<ProfileScreen> {
  // Локальный выбор интересов (null — ещё не изменяли) и флаг сохранения.
  // Держим в ValueNotifier: переключение чипа перестраивает только затронутую карточку,
  // счётчик в шапке и кнопку «Сохранить», а не весь профиль.
  final _selected = ValueNotifier<Set<String>?>(null);
  final _savingInterests = ValueNotifier<bool>(false);
  bool _avatarBusy = false;

  static const _maxInterests = 20;

  @override
  void dispose() {
    _selected.dispose();
    _savingInterests.dispose();
    super.dispose();
  }

  Future<void> _pickAvatar() async {
    final vc = context.vc;
    final hasAvatar = ref.read(myProfileProvider).valueOrNull?.avatarUrl != null;
    final action = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: vc.surface,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(VibinRadius.card))),
      builder: (c) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          ListTile(
            leading: const Icon(Icons.photo_library_outlined),
            title: const Text('Выбрать фото'),
            onTap: () => Navigator.pop(c, 'pick'),
          ),
          if (hasAvatar)
            ListTile(
              leading: const Icon(Icons.delete_outline_rounded),
              title: const Text('Удалить фото'),
              onTap: () => Navigator.pop(c, 'delete'),
            ),
        ]),
      ),
    );
    if (action == null || !mounted) return;
    setState(() => _avatarBusy = true);
    try {
      final api = ref.read(apiProvider);
      if (action == 'pick') {
        final file = await ImagePicker().pickImage(source: ImageSource.gallery, maxWidth: 2048, imageQuality: 90);
        if (file == null) return;
        await api.uploadAvatar(file.path);
      } else {
        await api.deleteAvatar();
      }
      ref.invalidate(myProfileProvider);
    } catch (e) {
      if (mounted) showError(context, e);
    } finally {
      if (mounted) setState(() => _avatarBusy = false);
    }
  }

  Future<void> _editAbout(MyProfile p) async {
    final name = TextEditingController(text: p.displayName);
    final bio = TextEditingController(text: p.bio);
    final vc = context.vc;
    final ok = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      backgroundColor: vc.surface,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(VibinRadius.card))),
      builder: (c) => Padding(
        padding: EdgeInsets.only(bottom: MediaQuery.of(c).viewInsets.bottom),
        // Скролл: с клавиатурой лист не помещается на 375×667.
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(20),
          child: SafeArea(
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('О себе', style: VibinType.display(VibinScale.h4, color: vc.text)),
            const SizedBox(height: VibinSpace.m),
            TextField(
              controller: name,
              maxLength: 50,
              textCapitalization: TextCapitalization.words,
              style: VibinType.ui(15, color: vc.text),
              decoration: const InputDecoration(hintText: 'Имя'),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: bio,
              maxLength: 300,
              minLines: 2,
              maxLines: 4,
              style: VibinType.ui(15, color: vc.text),
              decoration: const InputDecoration(
                hintText: 'Пара слов о себе (необязательно)',
                border: OutlineInputBorder(borderRadius: BorderRadius.all(Radius.circular(VibinRadius.card))),
                enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.all(Radius.circular(VibinRadius.card))),
                focusedBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.all(Radius.circular(VibinRadius.card)),
                    borderSide: BorderSide(color: VibinPalette.focus, width: 2)),
              ),
            ),
            const SizedBox(height: 12),
            VibinButton('Сохранить', onPressed: () => Navigator.pop(c, true)),
          ]),
          ),
        ),
      ),
    );
    if (ok != true) return;
    final n = name.text.trim();
    if (n.isEmpty) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Имя не может быть пустым')));
      return;
    }
    try {
      await ref.read(apiProvider).updateMe(displayName: n, bio: bio.text.trim());
      ref.invalidate(myProfileProvider);
    } catch (e) {
      if (mounted) showError(context, e);
    }
  }

  void _toggleInterest(MyProfile p, Interest i) {
    final cur = _selected.value ?? p.interests.map((e) => e.id).toSet();
    final next = {...cur};
    if (next.contains(i.id)) {
      if (next.length == 1) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('Нужен хотя бы один интерес — иначе радар не найдёт своих')));
        return;
      }
      next.remove(i.id);
    } else {
      if (next.length >= _maxInterests) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Можно выбрать до 20 интересов')));
        return;
      }
      next.add(i.id);
    }
    _selected.value = next;
  }

  Future<void> _saveInterests() async {
    final sel = _selected.value;
    if (sel == null || sel.isEmpty) return;
    _savingInterests.value = true;
    try {
      await ref.read(apiProvider).setMyInterests(sel.toList());
      ref.invalidate(myProfileProvider);
      if (mounted) {
        _selected.value = null;
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Вайб сохранён')));
      }
    } catch (e) {
      if (mounted) showError(context, e);
    } finally {
      if (mounted) _savingInterests.value = false;
    }
  }

  Future<void> _logout() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Выйти из аккаунта?'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Отмена')),
          TextButton(onPressed: () => Navigator.pop(c, true), child: const Text('Выйти')),
        ],
      ),
    );
    if (ok == true) await ref.read(authProvider.notifier).logout();
  }

  Future<void> _deleteAccount() async {
    final pass = TextEditingController();
    String? error;
    var busy = false;
    await showDialog<void>(
      context: context,
      builder: (c) => StatefulBuilder(
        builder: (c, setD) => AlertDialog(
          title: const Text('Удалить аккаунт?'),
          content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            const Text('Удалятся профиль, интересы, приглашения и тексты твоих сообщений. Это нельзя отменить.'),
            const SizedBox(height: 12),
            TextField(
              controller: pass,
              obscureText: true,
              decoration: InputDecoration(hintText: 'Текущий пароль', errorText: error),
            ),
          ]),
          actions: [
            TextButton(onPressed: busy ? null : () => Navigator.pop(c), child: const Text('Отмена')),
            TextButton(
              onPressed: busy
                  ? null
                  : () async {
                      if (pass.text.length < 12) {
                        setD(() => error = 'Пароль — от 12 символов');
                        return;
                      }
                      setD(() {
                        busy = true;
                        error = null;
                      });
                      try {
                        await ref.read(authProvider.notifier).deleteAccount(pass.text);
                        if (c.mounted) Navigator.pop(c);
                      } on ApiError catch (e) {
                        setD(() {
                          busy = false;
                          error = e.code == 'INVALID_CREDENTIALS' ? 'Неверный пароль' : e.userMessage;
                        });
                      } catch (_) {
                        setD(() {
                          busy = false;
                          error = 'Не удалось удалить. Попробуй ещё раз.';
                        });
                      }
                    },
              child: Text('Удалить', style: TextStyle(color: busy ? null : VibinPalette.coral)),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final vc = context.vc;
    final profile = ref.watch(myProfileProvider);
    return Scaffold(
      backgroundColor: vc.bg,
      body: SafeArea(
        bottom: false,
        child: profile.when(
          loading: () => const Center(child: CircularProgressIndicator()),
          error: (e, _) => ErrorState(error: e, onRetry: () => ref.invalidate(myProfileProvider)),
          data: (p) => RefreshIndicator(
            onRefresh: () async {
              ref.invalidate(myProfileProvider);
              await ref.read(myProfileProvider.future);
            },
            child: ListView(
              padding: EdgeInsets.fromLTRB(20, 20, 20, math.max(112.0, MediaQuery.paddingOf(context).bottom + 20)),
              children: [
                _header(p),
                const SizedBox(height: VibinSpace.xl),
                _vibeTitle(),
                const SizedBox(height: VibinSpace.m),
                _interests(p),
                const SizedBox(height: VibinSpace.xl),
                _themeSwitch(),
                const SizedBox(height: VibinSpace.m),
                const PushSetting(),
                _row(Icons.block_rounded, 'Заблокированные', () => context.push('/profile/blocked')),
                _row(Icons.logout_rounded, 'Выйти', _logout),
                _row(Icons.delete_outline_rounded, 'Удалить аккаунт', _deleteAccount, danger: true),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _header(MyProfile p) {
    final vc = context.vc;
    return Row(crossAxisAlignment: CrossAxisAlignment.center, children: [
      SizedBox(
        width: 96,
        height: 112,
        child: Stack(clipBehavior: Clip.none, children: [
          Semantics(
            button: true,
            label: 'Сменить фото профиля',
            child: TiltCard(
              maxTilt: 14,
              borderRadius: BorderRadius.circular(VibinRadius.sticker),
              glare: true,
              onTap: _avatarBusy ? null : _pickAvatar,
              child: Transform.rotate(
                angle: -5 * math.pi / 180,
                child: Container(
                  padding: const EdgeInsets.fromLTRB(VibinSpace.xs, VibinSpace.xs, VibinSpace.xs, VibinSpace.l),
                  decoration: BoxDecoration(
                    color: VibinPalette.newsprint,
                    image: const DecorationImage(
                        image: AssetImage('assets/textures/paper.png'), repeat: ImageRepeat.repeat, scale: 2),
                    boxShadow: [
                      // Толщина карточки: несколько сдвинутых теней.
                      for (var i = 1; i <= 4; i++)
                        BoxShadow(color: const Color(0xFFCFC5B0), offset: Offset(i * 0.6, i * 0.8)),
                    ],
                  ),
                  child: SizedBox(
                    width: 72,
                    height: 72,
                    child: _avatarBusy
                        ? const Center(child: CircularProgressIndicator(strokeWidth: 2))
                        : _SquareAvatar(id: p.id, name: p.displayName, url: p.avatarUrl),
                  ),
                ),
              ),
            ),
          ),
          const Positioned(top: -6, left: 18, child: IgnorePointer(child: Tape(angle: -14, width: 44))),
        ]),
      ),
      const SizedBox(width: VibinSpace.m),
      Expanded(
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(p.displayName.isEmpty ? 'Без имени' : p.displayName,
              maxLines: 2, overflow: TextOverflow.ellipsis, style: VibinType.display(VibinScale.h4, color: vc.text, weight: FontWeight.w700)),
          const SizedBox(height: 4),
          ValueListenableBuilder<Set<String>?>(
            valueListenable: _selected,
            builder: (context, sel, _) {
              final count = sel?.length ?? p.interests.length;
              return Text('$count ${_plural(count)} в профиле',
                  maxLines: 1, overflow: TextOverflow.ellipsis, style: VibinType.ui(13, color: vc.muted, weight: FontWeight.w600));
            },
          ),
          if (p.bio.isNotEmpty) ...[
            const SizedBox(height: VibinSpace.xs),
            Text(p.bio, maxLines: 3, overflow: TextOverflow.ellipsis, style: VibinType.ui(14, color: vc.text)),
          ],
          const SizedBox(height: VibinSpace.xs),
          GestureDetector(
            onTap: () => _editAbout(p),
            child: Text('изменить', style: VibinType.hand(20, color: vc.signalText)),
          ),
        ]),
      ),
    ]);
  }

  String _plural(int n) {
    final m10 = n % 10, m100 = n % 100;
    if (m10 == 1 && m100 != 11) return 'интерес';
    if (m10 >= 2 && m10 <= 4 && (m100 < 12 || m100 > 14)) return 'интереса';
    return 'интересов';
  }

  Widget _vibeTitle() {
    final vc = context.vc;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Stack(clipBehavior: Clip.none, children: [
        FittedBox(
          fit: BoxFit.scaleDown,
          alignment: Alignment.centerLeft,
          child: Text.rich(TextSpan(children: [
            TextSpan(text: 'Твой вайб', style: VibinType.display(VibinScale.h3, color: vc.text)),
            TextSpan(text: '.', style: VibinType.display(VibinScale.h3, color: vc.signal)),
          ])),
        ),
        Positioned(
          left: -4,
          bottom: -12,
          child: RepaintBoundary(
            child: BoilingStroke(
            pathFor: Scribbles.underline,
            color: vc.signal,
            width: 4,
            size: const Size(210, 14),
          ),
          ),
        ),
      ]),
      const SizedBox(height: 16),
      HandNote('отметь, о чём не прочь поболтать', size: 20, rotation: 0, color: vc.muted),
    ]);
  }

  Widget _interests(MyProfile p) {
    final catalog = ref.watch(interestsCatalogProvider);
    final baseline = p.interests.map((e) => e.id).toSet();
    return catalog.when(
      loading: () => const Padding(padding: EdgeInsets.all(VibinSpace.xl), child: Center(child: CircularProgressIndicator())),
      error: (e, _) => ErrorState(error: e, onRetry: () => ref.invalidate(interestsCatalogProvider)),
      data: (all) {
        // Показываем и уже выбранные интересы, даже если их нет в каталоге (на всякий случай).
        final known = {for (final i in all) i.id: i};
        for (final i in p.interests) {
          known.putIfAbsent(i.id, () => i);
        }
        final byCat = <InterestCategory, List<Interest>>{};
        for (final i in known.values) {
          byCat.putIfAbsent(i.category, () => []).add(i);
        }
        return Column(children: [
          for (final cat in InterestCategory.values)
            if (byCat[cat] != null)
              Padding(
                padding: const EdgeInsets.only(bottom: VibinSpace.s),
                child: _InterestCategoryCard(
                  key: ValueKey(cat),
                  category: cat,
                  items: byCat[cat]!,
                  baseline: baseline,
                  selection: _selected,
                  onToggle: (i) => _toggleInterest(p, i),
                ),
              ),
          ListenableBuilder(
            listenable: Listenable.merge([_selected, _savingInterests]),
            builder: (context, _) {
              final changed = _selected.value != null;
              return AnimatedSwitcher(
                duration: const Duration(milliseconds: 250),
                child: changed
                    ? Padding(
                        key: const ValueKey('save'),
                        padding: const EdgeInsets.only(top: VibinSpace.xs),
                        child: Row(children: [
                          Expanded(
                            child: VibinButton('Сохранить вайб',
                                loading: _savingInterests.value, onPressed: _saveInterests),
                          ),
                          const SizedBox(width: VibinSpace.xs),
                          VibinButton('Отмена',
                              kind: VibinButtonKind.outline, expand: false, onPressed: () => _selected.value = null),
                        ]),
                      )
                    : const SizedBox.shrink(key: ValueKey('none')),
              );
            },
          ),
        ]);
      },
    );
  }

  Widget _themeSwitch() {
    final vc = context.vc;
    final mode = ref.watch(themeModeProvider);
    Widget pill(String label, ThemeMode m) {
      final active = mode == m;
      return Expanded(
        child: Semantics(
          button: true,
          selected: active,
          child: GestureDetector(
            onTap: () => ref.read(themeModeProvider.notifier).state = m,
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 200),
              height: 48,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: active ? const Color(0xFF16171D) : Colors.transparent,
                borderRadius: BorderRadius.circular(VibinRadius.pill),
              ),
              child: Text(label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: VibinType.ui(14, color: active ? VibinPalette.butter : const Color(0xFF16171D), weight: FontWeight.w800)),
            ),
          ),
        ),
      );
    }

    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text('ТЕМА', style: VibinType.label(vc.muted)),
      const SizedBox(height: VibinSpace.xs),
      Container(
        padding: const EdgeInsets.all(VibinSpace.xxs),
        decoration: BoxDecoration(color: vc.navBg, borderRadius: BorderRadius.circular(VibinRadius.pill)),
        child: Row(children: [pill('Тёмная', ThemeMode.dark), pill('Светлая', ThemeMode.light)]),
      ),
    ]);
  }

  Widget _row(IconData icon, String label, VoidCallback onTap, {bool danger = false}) {
    final vc = context.vc;
    final color = danger ? VibinPalette.coral : vc.text;
    return Padding(
      padding: const EdgeInsets.only(bottom: VibinSpace.xs),
      child: Semantics(
        button: true,
        child: GestureDetector(
          onTap: onTap,
          child: Container(
            constraints: const BoxConstraints(minHeight: 56),
            padding: const EdgeInsets.symmetric(horizontal: 16),
            decoration: BoxDecoration(
              color: vc.surface,
              borderRadius: BorderRadius.circular(VibinRadius.card),
              border: Border.all(color: vc.line, width: 2),
            ),
            child: Row(children: [
              Icon(icon, color: color, size: 22),
              const SizedBox(width: 12),
              Expanded(child: Text(label, style: VibinType.ui(15, color: color, weight: FontWeight.w700))),
              Icon(Icons.chevron_right_rounded, color: vc.muted),
            ]),
          ),
        ),
      ),
    );
  }
}

/// Карточка категории интересов с наклоном. Слушает общий выбор сама и перестраивается
/// только когда меняется выбор внутри её категории — профиль целиком не трогается.
class _InterestCategoryCard extends StatefulWidget {
  final InterestCategory category;
  final List<Interest> items;
  final Set<String> baseline; // интересы профиля, пока выбор не меняли
  final ValueListenable<Set<String>?> selection;
  final ValueChanged<Interest> onToggle;
  const _InterestCategoryCard({
    super.key,
    required this.category,
    required this.items,
    required this.baseline,
    required this.selection,
    required this.onToggle,
  });

  @override
  State<_InterestCategoryCard> createState() => _InterestCategoryCardState();
}

class _InterestCategoryCardState extends State<_InterestCategoryCard> {
  late Set<String> _mine = _compute();

  Set<String> _compute() {
    final sel = widget.selection.value ?? widget.baseline;
    return {for (final i in widget.items) if (sel.contains(i.id)) i.id};
  }

  void _onSelection() {
    final next = _compute();
    if (next.length != _mine.length || !next.containsAll(_mine)) setState(() => _mine = next);
  }

  @override
  void initState() {
    super.initState();
    widget.selection.addListener(_onSelection);
  }

  @override
  void didUpdateWidget(_InterestCategoryCard old) {
    super.didUpdateWidget(old);
    if (old.selection != widget.selection) {
      old.selection.removeListener(_onSelection);
      widget.selection.addListener(_onSelection);
    }
    _mine = _compute();
  }

  @override
  void dispose() {
    widget.selection.removeListener(_onSelection);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final onPastel = context.vc.onPastel;
    // Наклон карточки перерисовывает только её слой.
    return RepaintBoundary(
      child: TiltCard(
        maxTilt: 4,
        child: PastelCard(
          color: categoryColor(widget.category),
          padding: const EdgeInsets.fromLTRB(VibinSpace.m, VibinSpace.s, VibinSpace.m, VibinSpace.s),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              Expanded(
                child: Text(categoryTitle(widget.category).toUpperCase(),
                    maxLines: 1, overflow: TextOverflow.ellipsis, style: VibinType.label(onPastel)),
              ),
              const SizedBox(width: VibinSpace.xs),
              Text('${_mine.length}/${widget.items.length}',
                  style: VibinType.display(VibinScale.h6, color: onPastel, weight: FontWeight.w700)),
            ]),
            const SizedBox(height: VibinSpace.xs),
            DepthLayer(
              depth: 0.6,
              child: Wrap(spacing: VibinSpace.xs, runSpacing: VibinSpace.xs, children: [
                for (final i in widget.items)
                  InterestChip(label: i.name, selected: _mine.contains(i.id), onTap: () => widget.onToggle(i)),
              ]),
            ),
          ]),
        ),
      ),
    );
  }
}

class _SquareAvatar extends StatelessWidget {
  final String id;
  final String name;
  final String? url;
  const _SquareAvatar({required this.id, required this.name, this.url});

  @override
  Widget build(BuildContext context) {
    final u = absoluteUrl(url);
    final letter = name.trim().isEmpty ? '?' : name.trim().characters.first.toUpperCase();
    return Container(
      color: avatarColor(id),
      alignment: Alignment.center,
      child: u != null
          ? Image.network(u, fit: BoxFit.cover, width: 72, height: 72,
              errorBuilder: (_, __, ___) => Text(letter, style: VibinType.display(VibinScale.h3, color: const Color(0xFF16171D))))
          : Text(letter, style: VibinType.display(VibinScale.h3, color: const Color(0xFF16171D))),
    );
  }
}
