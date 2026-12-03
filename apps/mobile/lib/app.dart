import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import 'core/providers.dart';
import 'core/push/push_listener.dart';
import 'core/theme/vibin_theme.dart';
import 'core/widgets/common.dart';
import 'core/widgets/street.dart';
import 'features/auth/auth_screens.dart';
import 'features/chats/chat_list_screen.dart';
import 'features/chats/chat_screen.dart';
import 'features/match/invitations_screen.dart';
import 'features/match/legendary_screen.dart';
import 'features/match/person_screen.dart';
import 'features/onboarding/onboarding_screens.dart';
import 'features/profile/blocked_screen.dart';
import 'features/profile/profile_screen.dart';
import 'features/radar/map_screen.dart';
import 'features/radar/radar_screen.dart';

/// Маршруты:
///   /welcome, /auth/login, /auth/register, /auth/verify?email=, /auth/forgot, /auth/reset?email=
///   /onboarding/profile, /onboarding/location
///   /radar (таб), /radar/map, /chats (таб), /profile (таб), /profile/blocked
///   /person/:userId, /legendary/:userId, /invitations, /chat/:conversationId
final routerProvider = Provider<GoRouter>((ref) {
  final refresh = ValueNotifier<int>(0);
  ref.listen(authProvider, (_, __) => refresh.value++);
  ref.onDispose(refresh.dispose);

  return GoRouter(
    initialLocation: '/splash',
    refreshListenable: refresh,
    redirect: (context, state) {
      final stage = ref.read(authProvider).stage;
      final loc = state.matchedLocation;
      final inAuth = loc == '/welcome' || loc.startsWith('/auth');
      final inOnboarding = loc.startsWith('/onboarding');
      switch (stage) {
        case AuthStage.loading:
          return loc == '/splash' ? null : '/splash';
        case AuthStage.signedOut:
          return inAuth ? null : '/welcome';
        case AuthStage.needsProfile:
          return inOnboarding ? null : '/onboarding/profile';
        case AuthStage.signedIn:
          // Экран геолокации — последний шаг онбординга, его не перебиваем.
          if (loc == '/onboarding/location') return null;
          return (inAuth || inOnboarding || loc == '/splash') ? '/radar' : null;
      }
    },
    routes: [
      GoRoute(path: '/splash', builder: (_, __) => const _Splash()),
      GoRoute(path: '/welcome', builder: (_, __) => const WelcomeScreen()),
      GoRoute(path: '/auth/login', builder: (_, __) => const LoginScreen()),
      GoRoute(path: '/auth/register', builder: (_, __) => const RegisterScreen()),
      GoRoute(
          path: '/auth/verify',
          builder: (_, s) => VerifyEmailScreen(email: s.uri.queryParameters['email'] ?? '')),
      GoRoute(path: '/auth/forgot', builder: (_, __) => const ForgotPasswordScreen()),
      GoRoute(
          path: '/auth/reset', builder: (_, s) => ResetPasswordScreen(email: s.uri.queryParameters['email'] ?? '')),
      GoRoute(path: '/onboarding/profile', builder: (_, __) => const ProfileSetupScreen()),
      GoRoute(path: '/onboarding/location', builder: (_, __) => const LocationPermissionScreen()),
      // Вкладки — одна горизонтальная лента: свайп между ними и плавная прокрутка по тапу в таббаре.
      // StatefulShellRoute сохраняет состояние каждой вкладки (позицию списков, загруженные данные).
      StatefulShellRoute(
        builder: (context, state, shell) => _TabShell(shell: shell),
        navigatorContainerBuilder: (context, shell, children) => _SwipeTabs(shell: shell, children: children),
        branches: [
          StatefulShellBranch(routes: [GoRoute(path: '/radar', builder: (_, __) => const RadarScreen())]),
          StatefulShellBranch(routes: [GoRoute(path: '/chats', builder: (_, __) => const ChatListScreen())]),
          StatefulShellBranch(routes: [GoRoute(path: '/profile', builder: (_, __) => const ProfileScreen())]),
        ],
      ),
      GoRoute(path: '/radar/map', builder: (_, __) => const MapScreen()),
      GoRoute(path: '/profile/blocked', builder: (_, __) => const BlockedUsersScreen()),
      GoRoute(path: '/person/:userId', builder: (_, s) => PersonScreen(userId: s.pathParameters['userId']!)),
      GoRoute(path: '/legendary/:userId', builder: (_, s) => LegendaryScreen(userId: s.pathParameters['userId']!)),
      GoRoute(path: '/invitations', builder: (_, __) => const InvitationsScreen()),
      GoRoute(
          path: '/chat/:conversationId',
          builder: (_, s) => ChatScreen(conversationId: s.pathParameters['conversationId']!)),
    ],
  );
});

/// Связка таббара и ленты вкладок: лента сообщает живую позицию,
/// таббар при протяжке пилюли двигает ленту.
class _TabLink {
  final ValueNotifier<double> page = ValueNotifier(0);
  ValueChanged<double>? onScrub;
  ValueChanged<int>? onScrubEnd;
}

final _tabs = _TabLink();

class _TabShell extends ConsumerWidget {
  final StatefulNavigationShell shell;
  const _TabShell({required this.shell});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return Scaffold(
      extendBody: true,
      body: Stack(fit: StackFit.expand, children: [shell, const Positioned.fill(child: GrainOverlay())]),
      bottomNavigationBar: VibinTabBar(
        index: shell.currentIndex,
        unreadChats: ref.watch(totalUnreadProvider),
        page: _tabs.page,
        onScrub: (p) => _tabs.onScrub?.call(p),
        onScrubEnd: (i) => _tabs.onScrubEnd?.call(i),
        // Повторный тап по активной вкладке возвращает её к корню.
        onTap: (i) => shell.goBranch(i, initialLocation: i == shell.currentIndex),
      ),
    );
  }
}

/// Лента вкладок: PageView с навигаторами веток. Свайп меняет вкладку,
/// а смена вкладки из таббара прокручивает ленту — без «въезда» нового экрана.
class _SwipeTabs extends StatefulWidget {
  final StatefulNavigationShell shell;
  final List<Widget> children;
  const _SwipeTabs({required this.shell, required this.children});

  @override
  State<_SwipeTabs> createState() => _SwipeTabsState();
}

class _SwipeTabsState extends State<_SwipeTabs> {
  late final PageController _pc = PageController(initialPage: widget.shell.currentIndex);
  bool _fromSwipe = false;
  bool _animating = false; // прокрутка по тапу: промежуточные страницы не переключают ветку
  bool _scrubbing = false; // ленту тянут через пилюлю таббара

  @override
  void initState() {
    super.initState();
    _tabs.page.value = widget.shell.currentIndex.toDouble();
    _pc.addListener(() {
      if (_pc.hasClients && _pc.position.haveDimensions) _tabs.page.value = _pc.page ?? _tabs.page.value;
    });
    _tabs.onScrub = (p) {
      if (!_pc.hasClients) return;
      _scrubbing = true;
      _pc.jumpTo(p * _pc.position.viewportDimension);
    };
    _tabs.onScrubEnd = (target) {
      _scrubbing = false;
      if (target != widget.shell.currentIndex) {
        _fromSwipe = true;
        widget.shell.goBranch(target);
      }
      if (!_pc.hasClients) return;
      if (MediaQuery.of(context).disableAnimations) {
        _pc.jumpToPage(target);
        return;
      }
      _animating = true;
      _pc
          .animateToPage(target, duration: const Duration(milliseconds: 260), curve: VibinMotion.easeOut)
          .whenComplete(() => _animating = false);
    };
  }

  @override
  void didUpdateWidget(covariant _SwipeTabs old) {
    super.didUpdateWidget(old);
    final target = widget.shell.currentIndex;
    if (_fromSwipe) {
      _fromSwipe = false;
      return;
    }
    if (_pc.hasClients && (_pc.page ?? target.toDouble()).round() != target) {
      final reduce = MediaQuery.of(context).disableAnimations;
      if (reduce) {
        _pc.jumpToPage(target);
      } else {
        _animating = true;
        _pc
            .animateToPage(target, duration: const Duration(milliseconds: 320), curve: VibinMotion.easeOut)
            .whenComplete(() => _animating = false);
      }
    }
  }

  @override
  void dispose() {
    _tabs.onScrub = null;
    _tabs.onScrubEnd = null;
    _pc.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => PageView(
        controller: _pc,
        physics: const BouncingScrollPhysics(parent: PageScrollPhysics()),
        onPageChanged: (i) {
          if (_animating || _scrubbing || i == widget.shell.currentIndex) return;
          _fromSwipe = true;
          widget.shell.goBranch(i);
        },
        children: [for (final c in widget.children) _KeepAlive(child: c)],
      );
}

class _KeepAlive extends StatefulWidget {
  final Widget child;
  const _KeepAlive({required this.child});

  @override
  State<_KeepAlive> createState() => _KeepAliveState();
}

class _KeepAliveState extends State<_KeepAlive> with AutomaticKeepAliveClientMixin {
  @override
  bool get wantKeepAlive => true;

  @override
  Widget build(BuildContext context) {
    super.build(context);
    // Каждая вкладка — отдельный слой отрисовки: при свайпе соседняя не перерисовывается.
    return RepaintBoundary(child: widget.child);
  }
}

class _Splash extends StatelessWidget {
  const _Splash();

  @override
  Widget build(BuildContext context) => Scaffold(
        body: Center(
          child: Text.rich(TextSpan(children: [
            TextSpan(text: 'vibin', style: VibinType.display(40, color: context.vc.text)),
            TextSpan(text: '.', style: VibinType.display(40, color: VibinPalette.coral)),
          ])),
        ),
      );
}

class VibinApp extends ConsumerWidget {
  const VibinApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) => MaterialApp.router(
        title: 'Vibin',
        debugShowCheckedModeBanner: false,
        scaffoldMessengerKey: pushMessengerKey,
        theme: buildVibinTheme(Brightness.light),
        darkTheme: buildVibinTheme(Brightness.dark),
        themeMode: ref.watch(themeModeProvider),
        routerConfig: ref.watch(routerProvider),
        // Адаптация под разные телефоны:
        // * крупная типографика масштабируется по ширине экрана (VibinType.scale);
        // * системный размер шрифта учитываем, но ограничиваем 0.9–1.2,
        //   чтобы коллажи и карточки не разваливались на «очень крупном» тексте.
        builder: (context, child) {
          final mq = MediaQuery.of(context);
          VibinType.adaptTo(mq.size);
          return MediaQuery(
            data: mq.copyWith(textScaler: mq.textScaler.clamp(minScaleFactor: 0.9, maxScaleFactor: 1.2)),
            child: PushListener(
              onNavigate: (route) => ref.read(routerProvider).go(route),
              child: child ?? const SizedBox.shrink(),
            ),
          );
        },
      );
}
