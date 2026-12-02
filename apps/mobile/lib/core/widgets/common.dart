import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../api/api_error.dart';
import '../config.dart';
import '../models/models.dart';
import '../theme/vibin_theme.dart';

/// Пастельный цвет категории интереса (единый для всего приложения).
Color categoryColor(InterestCategory c) => switch (c) {
      InterestCategory.music => VibinPalette.lavender,
      InterestCategory.movies => VibinPalette.peach,
      InterestCategory.books => VibinPalette.mint,
      InterestCategory.hobbies => VibinPalette.coral,
    };

String categoryTitle(InterestCategory c) => switch (c) {
      InterestCategory.music => 'Музыка',
      InterestCategory.movies => 'Кино и сериалы',
      InterestCategory.books => 'Книги',
      InterestCategory.hobbies => 'Хобби',
    };

String rarityTitle(Rarity r) => switch (r) {
      Rarity.common => 'Обычный',
      Rarity.rare => 'Редкий',
      Rarity.epic => 'Эпический',
      Rarity.legendary => 'Легендарный',
    };

Color rarityColor(Rarity r) => switch (r) {
      Rarity.common => const Color(0xFF30313B),
      Rarity.rare => VibinPalette.sky,
      Rarity.epic => VibinPalette.lilac,
      Rarity.legendary => VibinPalette.butter,
    };

String proximityTitle(Proximity p) => p == Proximity.nearby ? 'рядом' : 'в пределах 1 км';

/// Пастельный цвет аватара по userId (стабильный).
Color avatarColor(String id) {
  const colors = [VibinPalette.coral, VibinPalette.mint, VibinPalette.lavender, VibinPalette.peach, VibinPalette.lilac, VibinPalette.sky];
  return colors[id.codeUnits.fold<int>(0, (a, b) => a + b) % colors.length];
}

/// Полный URL аватара (backend может вернуть относительный путь).
String? absoluteUrl(String? url) {
  if (url == null || url.isEmpty) return null;
  if (url.startsWith('http')) return url;
  return '${AppConfig.apiOrigin}${url.startsWith('/') ? '' : '/'}$url';
}

/// Круглый аватар: фото или первая буква имени на пастели.
class VibinAvatar extends StatelessWidget {
  final String id;
  final String name;
  final String? url;
  final double size;
  final Color? ring;
  const VibinAvatar({super.key, required this.id, required this.name, this.url, this.size = 48, this.ring});

  @override
  Widget build(BuildContext context) {
    final u = absoluteUrl(url);
    final letter = name.trim().isEmpty ? '?' : name.trim().characters.first.toUpperCase();
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: avatarColor(id),
        border: ring == null ? null : Border.all(color: ring!, width: 3),
        // onError: битая ссылка не кидает исключение — остаётся пастельный круг.
        image: u == null ? null : DecorationImage(image: NetworkImage(u), fit: BoxFit.cover, onError: (_, __) {}),
      ),
      alignment: Alignment.center,
      child: u == null
          ? Text(letter, style: VibinType.display(size * 0.38, color: const Color(0xFF16171D)))
          : null,
    );
  }
}

enum VibinButtonKind { primary, outline, dark }

/// Кнопка-пилюля Vibin (мин. высота 56, нажатие проседает на 1 px).
class VibinButton extends StatefulWidget {
  final String label;
  final VoidCallback? onPressed;
  final VibinButtonKind kind;
  final Color? color;
  final Widget? icon;
  final bool loading;
  final bool expand;
  const VibinButton(
    this.label, {
    super.key,
    this.onPressed,
    this.kind = VibinButtonKind.primary,
    this.color,
    this.icon,
    this.loading = false,
    this.expand = true,
  });

  @override
  State<VibinButton> createState() => _VibinButtonState();
}

class _VibinButtonState extends State<VibinButton> {
  bool _down = false;

  @override
  Widget build(BuildContext context) {
    final vc = context.vc;
    final enabled = widget.onPressed != null && !widget.loading;
    final Color bg;
    final Color fg;
    Border? border;
    switch (widget.kind) {
      case VibinButtonKind.primary:
        bg = widget.color ?? vc.signal;
        fg = vc.onPastel;
      case VibinButtonKind.dark:
        bg = vc.onPastel;
        fg = vc.bg == VibinColors.dark.bg ? VibinColors.dark.text : Colors.white;
      case VibinButtonKind.outline:
        bg = Colors.transparent;
        fg = vc.text;
        border = Border.all(color: vc.text, width: 2);
    }
    return Semantics(
      button: true,
      enabled: enabled,
      label: widget.label,
      child: GestureDetector(
        onTapDown: enabled ? (_) => setState(() => _down = true) : null,
        onTapUp: enabled ? (_) => setState(() => _down = false) : null,
        onTapCancel: () => setState(() => _down = false),
        onTap: enabled ? widget.onPressed : null,
        child: AnimatedScale(
          scale: _down ? 0.985 : 1,
          duration: VibinMotion.press,
          child: AnimatedOpacity(
            opacity: enabled ? 1 : 0.5,
            duration: const Duration(milliseconds: 150),
            child: Container(
              constraints: const BoxConstraints(minHeight: 56),
              width: widget.expand ? double.infinity : null,
              padding: const EdgeInsets.symmetric(horizontal: 22),
              decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(VibinRadius.pill), border: border),
              alignment: Alignment.center,
              child: widget.loading
                  ? SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2.5, color: fg))
                  : Row(mainAxisSize: MainAxisSize.min, children: [
                      if (widget.icon != null) ...[IconTheme(data: IconThemeData(color: fg, size: 20), child: widget.icon!), const SizedBox(width: 8)],
                      Flexible(
                        child: Text(widget.label,
                            textAlign: TextAlign.center, style: VibinType.ui(16, color: fg, weight: FontWeight.w800)),
                      ),
                    ]),
            ),
          ),
        ),
      ),
    );
  }
}

/// Чип интереса. Выбранный — тёмная заливка на пастельной карточке.
class InterestChip extends StatelessWidget {
  final String label;
  final bool selected;
  final VoidCallback? onTap;
  final Color? fill; // для отображения общих интересов (заливка цветом категории)
  const InterestChip({super.key, required this.label, this.selected = false, this.onTap, this.fill});

  @override
  Widget build(BuildContext context) {
    const ink = Color(0xFF16171D);
    final bg = fill ?? (selected ? ink : Colors.transparent);
    final fg = fill != null ? ink : (selected ? const Color(0xFFF6F5F1) : ink);
    return Semantics(
      button: onTap != null,
      selected: selected,
      child: GestureDetector(
        onTap: onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 160),
          constraints: const BoxConstraints(minHeight: 36),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
          decoration: BoxDecoration(
            color: bg,
            borderRadius: BorderRadius.circular(VibinRadius.pill),
            border: Border.all(color: ink, width: 2),
          ),
          child: Text(label, style: VibinType.ui(13, color: fg, weight: FontWeight.w800)),
        ),
      ),
    );
  }
}

/// Пастельная карточка-плитка.
class PastelCard extends StatelessWidget {
  final Color color;
  final Widget child;
  final EdgeInsetsGeometry padding;
  const PastelCard({super.key, required this.color, required this.child, this.padding = const EdgeInsets.all(16)});

  @override
  Widget build(BuildContext context) => Container(
        padding: padding,
        decoration: BoxDecoration(color: color, borderRadius: BorderRadius.circular(VibinRadius.card)),
        child: DefaultTextStyle.merge(style: TextStyle(color: context.vc.onPastel), child: child),
      );
}

/// Круглая кнопка-иконка 44×44 (назад, закрыть, колокольчик).
class RoundIconButton extends StatelessWidget {
  final IconData icon;
  final String label;
  final VoidCallback? onTap;
  final Widget? badge;
  const RoundIconButton({super.key, required this.icon, required this.label, this.onTap, this.badge});

  @override
  Widget build(BuildContext context) => Semantics(
        button: true,
        label: label,
        child: InkResponse(
          onTap: onTap,
          radius: 28,
          child: Stack(clipBehavior: Clip.none, children: [
            Container(
              width: 44,
              height: 44,
              decoration: BoxDecoration(shape: BoxShape.circle, border: Border.all(color: context.vc.line2, width: 2)),
              child: Icon(icon, size: 20, color: context.vc.text),
            ),
            if (badge != null) Positioned(top: -4, right: -4, child: badge!),
          ]),
        ),
      );
}

/// Бейдж-счётчик.
class CountBadge extends StatelessWidget {
  final int count;
  const CountBadge(this.count, {super.key});

  @override
  Widget build(BuildContext context) => count <= 0
      ? const SizedBox.shrink()
      : Container(
          constraints: const BoxConstraints(minWidth: 20, minHeight: 20),
          padding: const EdgeInsets.symmetric(horizontal: 5),
          decoration: BoxDecoration(
            color: VibinPalette.coral,
            borderRadius: BorderRadius.circular(99),
            border: Border.all(color: context.vc.bg, width: 2),
          ),
          alignment: Alignment.center,
          child: Text(count > 99 ? '99+' : '$count', style: VibinType.ui(10, color: const Color(0xFF16171D), weight: FontWeight.w800)),
        );
}

/// Состояние ошибки с повтором (показывает requestId для диагностики).
class ErrorState extends StatelessWidget {
  final Object error;
  final VoidCallback? onRetry;
  const ErrorState({super.key, required this.error, this.onRetry});

  @override
  Widget build(BuildContext context) {
    final msg = error is ApiError ? (error as ApiError).userMessage : 'Что-то пошло не так.';
    final rid = error is ApiError ? (error as ApiError).requestId : null;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Text(msg, textAlign: TextAlign.center, style: VibinType.ui(15, color: context.vc.text)),
          if (rid != null) ...[
            const SizedBox(height: 6),
            Text('код: $rid', style: VibinType.ui(11, color: context.vc.muted)),
          ],
          if (onRetry != null) ...[
            const SizedBox(height: 16),
            VibinButton('Повторить', onPressed: onRetry, expand: false, kind: VibinButtonKind.outline),
          ],
        ]),
      ),
    );
  }
}

void showError(BuildContext context, Object e) {
  final msg = e is ApiError ? e.userMessage : 'Что-то пошло не так.';
  ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
}

/// Нижний таббар: Радар · Чаты · Профиль (карта открывается из радара).
/// Тёмный кружок активной вкладки плавно переезжает между пунктами.
class VibinTabBar extends StatefulWidget {
  final int index;
  final int unreadChats;
  final ValueChanged<int> onTap;

  /// Живая позиция ленты вкладок (0..2, дробная во время свайпа) — бегунок едет за ней.
  final ValueListenable<double> page;

  /// Пилюлю можно «тянуть» пальцем: лента вкладок едет следом, на отпускании — докатывается.
  final ValueChanged<double> onScrub;
  final ValueChanged<int> onScrubEnd;

  const VibinTabBar({
    super.key,
    required this.index,
    required this.onTap,
    required this.page,
    required this.onScrub,
    required this.onScrubEnd,
    this.unreadChats = 0,
  });

  static const labels = ['Радар', 'Чаты', 'Профиль'];
  static const _icons = [Icons.radar_rounded, Icons.chat_bubble_outline_rounded, Icons.person_outline_rounded];
  static const _ink = Color(0xFF16171D);
  static const _count = 3;

  @override
  State<VibinTabBar> createState() => _VibinTabBarState();
}

class _VibinTabBarState extends State<VibinTabBar> {
  bool _dragging = false;
  double _startPos = 0, _startX = 0, _pos = 0;
  int _lastSlot = 0;


  void _dragStart(DragStartDetails d) {
    _dragging = true;
    _startPos = _pos = widget.page.value;
    _startX = d.localPosition.dx;
    _lastSlot = _pos.round();
    setState(() {});
  }

  void _dragUpdate(DragUpdateDetails d, double seg) {
    _pos = (_startPos + (d.localPosition.dx - _startX) / seg).clamp(0.0, VibinTabBar._count - 1.0);
    final slot = _pos.round();
    if (slot != _lastSlot) {
      _lastSlot = slot;
      HapticFeedback.selectionClick();
    }
    widget.onScrub(_pos);
  }

  void _dragEnd(DragEndDetails d, double seg) {
    // Учитываем бросок: быстрый флик докатывает до следующей вкладки.
    final v = d.primaryVelocity ?? 0;
    final target = (_pos + v / seg * 0.12).round().clamp(0, VibinTabBar._count - 1);
    _dragging = false;
    setState(() {});
    widget.onScrubEnd(target);
  }

  @override
  Widget build(BuildContext context) {
    final vc = context.vc;
    final reduce = MediaQuery.of(context).disableAnimations;
    return SafeArea(
      top: false,
      minimum: const EdgeInsets.fromLTRB(16, 0, 16, 12),
      child: Container(
        // Фиксированная высота: bottomNavigationBar даёт свободную высоту,
        // и без неё таббар растягивался на весь экран.
        height: 68,
        padding: const EdgeInsets.all(6),
        decoration: BoxDecoration(
          color: vc.navBg,
          borderRadius: BorderRadius.circular(VibinRadius.pill),
          boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.25), blurRadius: 16, offset: const Offset(0, 6))],
        ),
        child: LayoutBuilder(builder: (context, box) {
          final seg = box.maxWidth / VibinTabBar._count;
          return GestureDetector(
            behavior: HitTestBehavior.opaque,
            onHorizontalDragStart: _dragStart,
            onHorizontalDragUpdate: (d) => _dragUpdate(d, seg),
            onHorizontalDragEnd: (d) => _dragEnd(d, seg),
            onHorizontalDragCancel: () => _dragEnd(DragEndDetails(primaryVelocity: 0), seg),
            child: ValueListenableBuilder<double>(
              valueListenable: widget.page,
              builder: (context, page, _) {
                final p = page.clamp(0.0, VibinTabBar._count - 1.0);
                return Stack(children: [
                  // Бегунок: позиция = позиция ленты, поэтому он едет и при свайпе экрана, и при протяжке пилюли.
                  Positioned(
                    left: p * seg,
                    top: 0,
                    bottom: 0,
                    width: seg,
                    child: Center(
                      child: AnimatedScale(
                        scale: _dragging && !reduce ? 1.12 : 1,
                        duration: const Duration(milliseconds: 180),
                        curve: VibinMotion.spring,
                        child: Container(
                          width: 56,
                          height: 56,
                          decoration: const BoxDecoration(shape: BoxShape.circle, color: VibinTabBar._ink),
                        ),
                      ),
                    ),
                  ),
                  Row(
                    children: List.generate(VibinTabBar._count, (i) {
                      // Плавный переход цвета иконки по мере того, как бегунок наезжает на неё.
                      final t = (1 - (p - i).abs()).clamp(0.0, 1.0);
                      final active = p.round() == i;
                      return Expanded(
                        child: Semantics(
                          button: true,
                          selected: i == widget.index,
                          label: VibinTabBar.labels[i],
                          child: GestureDetector(
                            behavior: HitTestBehavior.opaque,
                            onTap: () {
                              HapticFeedback.selectionClick();
                              widget.onTap(i);
                            },
                            child: Center(
                              child: Stack(clipBehavior: Clip.none, children: [
                                SizedBox(
                                  width: 56,
                                  height: 56,
                                  child: Icon(VibinTabBar._icons[i], color: Color.lerp(VibinTabBar._ink, vc.signal, t)),
                                ),
                                if (i == 1 && widget.unreadChats > 0 && !active)
                                  Positioned(top: 4, right: 4, child: CountBadge(widget.unreadChats)),
                              ]),
                            ),
                          ),
                        ),
                      );
                    }),
                  ),
                ]);
              },
            ),
          );
        }),
      ),
    );
  }
}
