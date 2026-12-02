// Вход, регистрация, подтверждение почты, восстановление пароля и приветственный экран.
// Контракт: FRONTEND_API_GUIDE.md §5 (email + пароль, код из 8 цифр, 10 минут, повтор раз в 60 с).

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/api/api_error.dart';
import '../../core/providers.dart';
import '../../core/theme/vibin_theme.dart';
import '../../core/widgets/common.dart';
import '../../core/widgets/depth.dart';
import '../../core/widgets/street.dart';

/// Пароль, выбранный при регистрации, хранится ТОЛЬКО в памяти процесса до подтверждения почты.
/// Никогда не записывается в постоянное хранилище.
class _PendingPassword {
  static String? email;
  static String? password;

  static void set(String e, String p) {
    email = e;
    password = p;
  }

  static String? forEmail(String e) => email == e ? password : null;

  static void clear() {
    email = null;
    password = null;
  }
}

String _normEmail(String s) => s.trim().toLowerCase();

bool _validEmail(String s) => RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$').hasMatch(s.trim());

/// Пароль: 12–128 символов, без обрезки пробелов.
String? _passwordError(String p) {
  if (p.isEmpty) return 'Введи пароль';
  if (p.length < 12) return 'Минимум 12 символов';
  if (p.length > 128) return 'Максимум 128 символов';
  return null;
}

// ─────────────────────────── Общие элементы ───────────────────────────

class _Logo extends StatelessWidget {
  final double size;
  const _Logo({this.size = VibinScale.h3});

  @override
  Widget build(BuildContext context) => Semantics(
        label: 'Vibin',
        child: Text.rich(TextSpan(children: [
          TextSpan(text: 'vibin', style: VibinType.display(size, color: context.vc.text)),
          TextSpan(text: '.', style: VibinType.display(size, color: VibinPalette.coral)),
        ])),
      );
}

class _StepDots extends StatelessWidget {
  final int step; // 1..3
  const _StepDots(this.step);

  @override
  Widget build(BuildContext context) => Semantics(
        label: 'Шаг $step из 3',
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: List.generate(3, (i) {
            final n = i + 1;
            return Container(
              margin: const EdgeInsets.only(left: VibinSpace.xs),
              width: n == step ? 28 : 8,
              height: 8,
              decoration: BoxDecoration(
                color: n <= step ? context.vc.signal : context.vc.line2,
                borderRadius: BorderRadius.circular(VibinRadius.pill),
              ),
            );
          }),
        ),
      );
}

/// Каркас экранов авторизации: кнопка «назад», заголовок, прокрутка, зерно поверх.
class _AuthScaffold extends StatelessWidget {
  final String title;
  final String? subtitle;
  final List<Widget> children;
  final bool showBack;
  const _AuthScaffold({required this.title, this.subtitle, required this.children, this.showBack = true});

  @override
  Widget build(BuildContext context) {
    final vc = context.vc;
    return Scaffold(
      body: Stack(fit: StackFit.expand, children: [
        SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(20, 12, 20, 24),
            keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SizedBox(
                  height: 48,
                  child: Row(children: [
                    if (showBack)
                      RoundIconButton(
                        icon: Icons.arrow_back_rounded,
                        label: 'Назад',
                        onTap: () => context.canPop() ? context.pop() : context.go('/welcome'),
                      ),
                    const Spacer(),
                    const _Logo(size: VibinScale.h4),
                  ]),
                ),
                const SizedBox(height: 28),
                Text(title, style: VibinType.display(VibinScale.h3, color: vc.text)),
                if (subtitle != null) ...[
                  const SizedBox(height: 8),
                  Text(subtitle!, style: VibinType.ui(15, color: vc.muted)),
                ],
                const SizedBox(height: VibinSpace.xl),
                ...children,
              ],
            ),
          ),
        ),
        const Positioned.fill(child: GrainOverlay()),
      ]),
    );
  }
}

class _Field extends StatelessWidget {
  final TextEditingController controller;
  final String label;
  final bool obscure;
  final TextInputType? keyboard;
  final Iterable<String>? autofill;
  final String? helper;
  final String? error;
  final ValueChanged<String>? onChanged;
  final List<TextInputFormatter>? formatters;
  final int? maxLength;
  final TextInputAction action;
  final VoidCallback? onSubmit;
  final Widget? suffix;

  const _Field({
    required this.controller,
    required this.label,
    this.obscure = false,
    this.keyboard,
    this.autofill,
    this.helper,
    this.error,
    this.onChanged,
    this.formatters,
    this.maxLength,
    this.action = TextInputAction.next,
    this.onSubmit,
    this.suffix,
  });

  @override
  Widget build(BuildContext context) {
    final vc = context.vc;
    return Padding(
      padding: const EdgeInsets.only(bottom: VibinSpace.m),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Padding(
          padding: const EdgeInsets.only(left: VibinSpace.xs, bottom: VibinSpace.xs),
          child: Text(label.toUpperCase(), style: VibinType.label(vc.muted)),
        ),
        TextField(
          controller: controller,
          obscureText: obscure,
          enableSuggestions: !obscure,
          autocorrect: false,
          keyboardType: keyboard,
          autofillHints: autofill,
          onChanged: onChanged,
          inputFormatters: formatters,
          maxLength: maxLength,
          textInputAction: action,
          onSubmitted: onSubmit == null ? null : (_) => onSubmit!(),
          style: VibinType.ui(16, color: vc.text, weight: FontWeight.w700),
          decoration: InputDecoration(
            counterText: '',
            suffixIcon: suffix,
            errorText: error,
            errorStyle: VibinType.ui(12, color: VibinPalette.coral, weight: FontWeight.w700),
          ),
        ),
        if (helper != null && error == null)
          Padding(
            padding: const EdgeInsets.only(left: VibinSpace.xs, top: VibinSpace.xs),
            child: Text(helper!, style: VibinType.ui(12, color: vc.muted)),
          ),
      ]),
    );
  }
}

/// Поле пароля с кнопкой «показать».
class _PasswordField extends StatefulWidget {
  final TextEditingController controller;
  final String label;
  final String? helper;
  final String? error;
  final Iterable<String> autofill;
  final ValueChanged<String>? onChanged;
  final TextInputAction action;
  final VoidCallback? onSubmit;
  const _PasswordField({
    required this.controller,
    this.label = 'Пароль',
    this.helper,
    this.error,
    this.autofill = const [AutofillHints.password],
    this.onChanged,
    this.action = TextInputAction.next,
    this.onSubmit,
  });

  @override
  State<_PasswordField> createState() => _PasswordFieldState();
}

class _PasswordFieldState extends State<_PasswordField> {
  bool _hidden = true;

  @override
  Widget build(BuildContext context) => _Field(
        controller: widget.controller,
        label: widget.label,
        obscure: _hidden,
        keyboard: TextInputType.visiblePassword,
        autofill: widget.autofill,
        helper: widget.helper,
        error: widget.error,
        onChanged: widget.onChanged,
        maxLength: 128,
        action: widget.action,
        onSubmit: widget.onSubmit,
        suffix: Semantics(
          button: true,
          label: _hidden ? 'Показать пароль' : 'Скрыть пароль',
          child: IconButton(
            constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
            icon: Icon(_hidden ? Icons.visibility_outlined : Icons.visibility_off_outlined, color: context.vc.muted),
            onPressed: () => setState(() => _hidden = !_hidden),
          ),
        ),
      );
}

class _TextLink extends StatelessWidget {
  final String text;
  final VoidCallback? onTap;
  const _TextLink(this.text, {this.onTap});

  @override
  Widget build(BuildContext context) => Semantics(
        button: true,
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(VibinRadius.small),
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 44),
            child: Center(
              child: Text(
                text,
                textAlign: TextAlign.center,
                style: VibinType.ui(14, color: onTap == null ? context.vc.muted : context.vc.signalText, weight: FontWeight.w800),
              ),
            ),
          ),
        ),
      );
}

class _ErrorLine extends StatelessWidget {
  final String? text;
  const _ErrorLine(this.text);

  @override
  Widget build(BuildContext context) => text == null
      ? const SizedBox.shrink()
      : Padding(
          padding: const EdgeInsets.only(bottom: VibinSpace.m),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: VibinSpace.m, vertical: VibinSpace.s),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(VibinRadius.small),
              border: Border.all(color: VibinPalette.coral, width: 2),
            ),
            child: Semantics(
              liveRegion: true,
              child: Text(text!, style: VibinType.ui(14, color: context.vc.text, weight: FontWeight.w700)),
            ),
          ),
        );
}

// ─────────────────────────── Приветствие (онбординг 1) ───────────────────────────

class WelcomeScreen extends StatelessWidget {
  const WelcomeScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final vc = context.vc;
    const ink = Color(0xFF16171D);
    return Scaffold(
      body: Stack(fit: StackFit.expand, children: [
        Positioned(
          right: -36,
          top: 96,
          // Отдельный слой: анимация звёздочки не перерисовывает экран.
          child: RepaintBoundary(child: ExcludeSemantics(child: ClayAsterisk(size: 200, color: VibinPalette.butter))),
        ),
        SafeArea(
          // Прокрутка на маленьких экранах; на больших Spacer по-прежнему прижимает кнопки вниз.
          child: LayoutBuilder(
            builder: (context, box) => SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(20, 12, 20, 20),
            child: ConstrainedBox(
            constraints: BoxConstraints(minHeight: (box.maxHeight - 32).clamp(0.0, double.infinity)),
            child: IntrinsicHeight(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const SizedBox(
                  height: 48,
                  child: Row(children: [_Logo(), Spacer(), _StepDots(1)]),
                ),
                const SizedBox(height: 56),
                // Заголовок-коллаж: каждое слово на своём клочке.
                Semantics(
                  header: true,
                  label: 'Самое страшное — начать.',
                  child: ExcludeSemantics(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 310),
                      child: Wrap(
                        spacing: VibinSpace.xs,
                        runSpacing: VibinSpace.xs,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          StickerIn(
                            rotation: -4,
                            delay: const Duration(milliseconds: 150),
                            child: ClipPath(
                              clipper: const TornClipper(seed: 3, jag: 5),
                              child: Container(
                                color: VibinPalette.lavender,
                                padding: const EdgeInsets.fromLTRB(VibinSpace.s, VibinSpace.xs, VibinSpace.s, VibinSpace.xs),
                                child: FittedBox(fit: BoxFit.scaleDown, child: Text('САМОЕ', style: VibinType.display(VibinScale.h1, color: ink))),
                              ),
                            ),
                          ),
                          StickerIn(
                            rotation: 3,
                            delay: const Duration(milliseconds: 320),
                            child: ClipPath(
                              clipper: const TornClipper(seed: 7, jag: 4),
                              child: Newsprint(
                                padding: const EdgeInsets.fromLTRB(VibinSpace.s, VibinSpace.xxs, VibinSpace.s, VibinSpace.xs),
                                child: FittedBox(
                                  fit: BoxFit.scaleDown,
                                  child: Text('страшное —',
                                      style: VibinType.news(34, color: VibinPalette.newsInk, italic: true)),
                                ),
                              ),
                            ),
                          ),
                          StickerIn(
                            rotation: -2,
                            delay: const Duration(milliseconds: 500),
                            child: ClipPath(
                              clipper: const TornClipper(seed: 11, jag: 5),
                              child: Container(
                                color: VibinPalette.coral,
                                padding: const EdgeInsets.fromLTRB(VibinSpace.s, VibinSpace.xs, VibinSpace.s, VibinSpace.xs),
                                child: FittedBox(fit: BoxFit.scaleDown, child: Text('НАЧАТЬ.', style: VibinType.display(VibinScale.h1, color: ink))),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: VibinSpace.xl),
                ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 330),
                  child: Text(
                    'Vibin тихо ищет рядом людей с твоими вкусами и подсказывает, с чего начать разговор. Дальше вы говорите вживую.',
                    style: VibinType.ui(17, color: vc.text, weight: FontWeight.w500),
                  ),
                ),
                const SizedBox(height: 12),
                const Align(
                  alignment: Alignment.centerLeft,
                  child: HandNote('экран нужен секунд на пять', rotation: -3),
                ),
                const Spacer(),
                VibinButton(
                  'Погнали',
                  icon: const Icon(Icons.arrow_forward_rounded),
                  onPressed: () => context.push('/auth/register'),
                ),
                const SizedBox(height: VibinSpace.xs),
                _TextLink('У меня уже есть аккаунт', onTap: () => context.push('/auth/login')),
              ],
            ),
            ),
            ),
            ),
          ),
        ),
        const Positioned.fill(child: GrainOverlay()),
      ]),
    );
  }
}

// ─────────────────────────── Вход ───────────────────────────

class LoginScreen extends ConsumerStatefulWidget {
  const LoginScreen({super.key});

  @override
  ConsumerState<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends ConsumerState<LoginScreen> {
  final _email = TextEditingController();
  final _password = TextEditingController();
  bool _loading = false;
  String? _error;
  bool _notVerified = false;

  @override
  void dispose() {
    _email.dispose();
    _password.dispose();
    super.dispose();
  }

  bool get _canSubmit => _validEmail(_email.text) && _password.text.isNotEmpty && !_loading;

  Future<void> _submit() async {
    if (!_canSubmit) return;
    FocusScope.of(context).unfocus();
    setState(() {
      _loading = true;
      _error = null;
      _notVerified = false;
    });
    final email = _normEmail(_email.text);
    try {
      await ref.read(authProvider.notifier).login(email, _password.text);
      // Роутер сам перенаправит по стадии (онбординг или радар).
    } on ApiError catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.userMessage;
        _notVerified = e.code == 'EMAIL_NOT_VERIFIED';
      });
      if (_notVerified) _PendingPassword.set(email, _password.text);
    } catch (_) {
      if (mounted) setState(() => _error = 'Что-то пошло не так.');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return AutofillGroup(
      child: _AuthScaffold(
        title: 'С возвращением',
        subtitle: 'Войди по почте и паролю.',
        children: [
          _Field(
            controller: _email,
            label: 'Почта',
            keyboard: TextInputType.emailAddress,
            autofill: const [AutofillHints.email],
            onChanged: (_) => setState(() {}),
          ),
          _PasswordField(
            controller: _password,
            onChanged: (_) => setState(() {}),
            action: TextInputAction.done,
            onSubmit: _submit,
          ),
          _ErrorLine(_error),
          if (_notVerified) ...[
            VibinButton(
              'Ввести код из письма',
              kind: VibinButtonKind.outline,
              onPressed: () => context.push('/auth/verify?email=${Uri.encodeQueryComponent(_normEmail(_email.text))}'),
            ),
            const SizedBox(height: 12),
          ],
          VibinButton('Войти', loading: _loading, onPressed: _canSubmit ? _submit : null),
          const SizedBox(height: 8),
          _TextLink('Забыли пароль?', onTap: () => context.push('/auth/forgot')),
          _TextLink('Нет аккаунта? Зарегистрироваться', onTap: () => context.pushReplacement('/auth/register')),
        ],
      ),
    );
  }
}

// ─────────────────────────── Регистрация ───────────────────────────

class RegisterScreen extends ConsumerStatefulWidget {
  const RegisterScreen({super.key});

  @override
  ConsumerState<RegisterScreen> createState() => _RegisterScreenState();
}

class _RegisterScreenState extends ConsumerState<RegisterScreen> {
  final _email = TextEditingController();
  final _password = TextEditingController();
  final _repeat = TextEditingController();
  bool _loading = false;
  bool _touched = false;
  String? _error;

  @override
  void dispose() {
    _email.dispose();
    _password.dispose();
    _repeat.dispose();
    super.dispose();
  }

  String? get _emailErr => _touched && !_validEmail(_email.text) ? 'Проверь почту' : null;
  String? get _pwErr => _touched ? _passwordError(_password.text) : null;
  String? get _repeatErr => _touched && _repeat.text != _password.text ? 'Пароли не совпадают' : null;

  bool get _valid =>
      _validEmail(_email.text) && _passwordError(_password.text) == null && _repeat.text == _password.text;

  Future<void> _submit() async {
    setState(() => _touched = true);
    if (!_valid || _loading) return;
    FocusScope.of(context).unfocus();
    setState(() {
      _loading = true;
      _error = null;
    });
    final email = _normEmail(_email.text);
    try {
      await ref.read(apiProvider).register(email, _password.text);
      _PendingPassword.set(email, _password.text);
      if (!mounted) return;
      context.push('/auth/verify?email=${Uri.encodeQueryComponent(email)}');
    } on ApiError catch (e) {
      if (mounted) setState(() => _error = e.userMessage);
    } catch (_) {
      if (mounted) setState(() => _error = 'Что-то пошло не так.');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return AutofillGroup(
      child: _AuthScaffold(
        title: 'Создадим аккаунт',
        subtitle: 'Пришлём на почту код из 8 цифр, чтобы подтвердить, что она твоя.',
        children: [
          _Field(
            controller: _email,
            label: 'Почта',
            keyboard: TextInputType.emailAddress,
            autofill: const [AutofillHints.email],
            error: _emailErr,
            onChanged: (_) => setState(() {}),
          ),
          _PasswordField(
            controller: _password,
            autofill: const [AutofillHints.newPassword],
            helper: 'От 12 до 128 символов. Пробелы тоже считаются.',
            error: _pwErr,
            onChanged: (_) => setState(() {}),
          ),
          _PasswordField(
            controller: _repeat,
            label: 'Повтори пароль',
            autofill: const [AutofillHints.newPassword],
            error: _repeatErr,
            onChanged: (_) => setState(() {}),
            action: TextInputAction.done,
            onSubmit: _submit,
          ),
          _ErrorLine(_error),
          VibinButton('Получить код', loading: _loading, onPressed: _loading ? null : _submit),
          const SizedBox(height: 8),
          _TextLink('Уже есть аккаунт? Войти', onTap: () => context.pushReplacement('/auth/login')),
        ],
      ),
    );
  }
}

// ─────────────────────────── Подтверждение почты ───────────────────────────

/// Таймер повторной отправки кода (не чаще раза в 60 секунд).
mixin _ResendCooldown<T extends StatefulWidget> on State<T> {
  Timer? _cooldownTimer;
  int cooldown = 0;

  void startCooldown([int seconds = 60]) {
    _cooldownTimer?.cancel();
    setState(() => cooldown = seconds);
    _cooldownTimer = Timer.periodic(const Duration(seconds: 1), (t) {
      if (!mounted) return t.cancel();
      setState(() => cooldown = cooldown > 0 ? cooldown - 1 : 0);
      if (cooldown == 0) t.cancel();
    });
  }

  @override
  void dispose() {
    _cooldownTimer?.cancel();
    super.dispose();
  }
}

class _CodeField extends StatelessWidget {
  final TextEditingController controller;
  final ValueChanged<String>? onChanged;
  final VoidCallback? onComplete;
  const _CodeField({required this.controller, this.onChanged, this.onComplete});

  @override
  Widget build(BuildContext context) {
    final vc = context.vc;
    return Padding(
      padding: const EdgeInsets.only(bottom: VibinSpace.m),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Padding(
          padding: const EdgeInsets.only(left: VibinSpace.xs, bottom: VibinSpace.xs),
          child: Text('КОД ИЗ ПИСЬМА', style: VibinType.label(vc.muted)),
        ),
        TextField(
          controller: controller,
          keyboardType: TextInputType.number,
          autofillHints: const [AutofillHints.oneTimeCode],
          inputFormatters: [FilteringTextInputFormatter.digitsOnly, LengthLimitingTextInputFormatter(8)],
          textAlign: TextAlign.center,
          onChanged: (v) {
            onChanged?.call(v);
            if (v.length == 8) onComplete?.call();
          },
          style: VibinType.display(VibinScale.h3, color: vc.text, weight: FontWeight.w700).copyWith(letterSpacing: 6),
          decoration: const InputDecoration(hintText: '••••••••', counterText: ''),
        ),
      ]),
    );
  }
}

class VerifyEmailScreen extends ConsumerStatefulWidget {
  final String email;
  const VerifyEmailScreen({super.key, required this.email});

  @override
  ConsumerState<VerifyEmailScreen> createState() => _VerifyEmailScreenState();
}

class _VerifyEmailScreenState extends ConsumerState<VerifyEmailScreen> with _ResendCooldown<VerifyEmailScreen> {
  final _code = TextEditingController();
  final _password = TextEditingController();
  late final bool _needPassword;
  bool _loading = false;
  bool _resending = false;
  String? _error;

  String get _email => _normEmail(widget.email);

  @override
  void initState() {
    super.initState();
    _needPassword = _PendingPassword.forEmail(_email) == null;
    // Письмо только что отправлено при регистрации — первый повтор через 60 с.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && !_needPassword) startCooldown();
    });
  }

  @override
  void dispose() {
    _code.dispose();
    _password.dispose();
    super.dispose();
  }

  String get _pw => _needPassword ? _password.text : (_PendingPassword.forEmail(_email) ?? '');

  bool get _canSubmit =>
      _code.text.length == 8 && _passwordError(_pw) == null && _email.isNotEmpty && !_loading;

  Future<void> _submit() async {
    if (!_canSubmit) return;
    FocusScope.of(context).unfocus();
    setState(() {
      _loading = true;
      _error = null;
    });
    final pw = _pw;
    try {
      await ref.read(apiProvider).verifyEmail(_email, _code.text, pw);
      await ref.read(authProvider.notifier).login(_email, pw);
      _PendingPassword.clear();
      // Роутер перенаправит на онбординг профиля.
    } on ApiError catch (e) {
      if (mounted) setState(() => _error = e.userMessage);
    } catch (_) {
      if (mounted) setState(() => _error = 'Что-то пошло не так.');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _resend() async {
    if (cooldown > 0 || _resending || _email.isEmpty) return;
    setState(() {
      _resending = true;
      _error = null;
    });
    try {
      await ref.read(apiProvider).resendEmail(_email);
      if (!mounted) return;
      startCooldown();
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Если запрос допустим, письмо придёт.')));
    } on ApiError catch (e) {
      if (!mounted) return;
      setState(() => _error = e.userMessage);
      if (e.retryAfter != null) startCooldown(e.retryAfter!.inSeconds);
    } finally {
      if (mounted) setState(() => _resending = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final vc = context.vc;
    return _AuthScaffold(
      title: 'Проверь почту',
      subtitle: 'Код из 8 цифр отправили на $_email. Он действует 10 минут.',
      children: [
        _CodeField(
          controller: _code,
          onChanged: (_) => setState(() {}),
          onComplete: _needPassword ? null : _submit,
        ),
        if (_needPassword)
          _PasswordField(
            controller: _password,
            label: 'Пароль, который ты выбрал',
            helper: 'Введи его ещё раз: мы не храним пароль на устройстве.',
            onChanged: (_) => setState(() {}),
            action: TextInputAction.done,
            onSubmit: _submit,
          ),
        _ErrorLine(_error),
        VibinButton('Подтвердить', loading: _loading, onPressed: _canSubmit ? _submit : null),
        const SizedBox(height: 8),
        _TextLink(
          cooldown > 0 ? 'Отправить код ещё раз через $cooldown с' : 'Отправить код ещё раз',
          onTap: cooldown > 0 || _resending ? null : _resend,
        ),
        const SizedBox(height: VibinSpace.m),
        Align(
          alignment: Alignment.centerLeft,
          child: HandNote('письмо может прийти в «Спам»', size: 20, color: vc.muted),
        ),
      ],
    );
  }
}

// ─────────────────────────── Восстановление пароля ───────────────────────────

class ForgotPasswordScreen extends ConsumerStatefulWidget {
  const ForgotPasswordScreen({super.key});

  @override
  ConsumerState<ForgotPasswordScreen> createState() => _ForgotPasswordScreenState();
}

class _ForgotPasswordScreenState extends ConsumerState<ForgotPasswordScreen> {
  final _email = TextEditingController();
  bool _loading = false;
  String? _error;

  @override
  void dispose() {
    _email.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (!_validEmail(_email.text) || _loading) return;
    FocusScope.of(context).unfocus();
    setState(() {
      _loading = true;
      _error = null;
    });
    final email = _normEmail(_email.text);
    try {
      await ref.read(apiProvider).forgotPassword(email);
      if (!mounted) return;
      context.push('/auth/reset?email=${Uri.encodeQueryComponent(email)}');
    } on ApiError catch (e) {
      if (mounted) setState(() => _error = e.userMessage);
    } catch (_) {
      if (mounted) setState(() => _error = 'Что-то пошло не так.');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) => _AuthScaffold(
        title: 'Забыли пароль?',
        subtitle: 'Пришлём код для сброса, если такой аккаунт есть.',
        children: [
          _Field(
            controller: _email,
            label: 'Почта',
            keyboard: TextInputType.emailAddress,
            autofill: const [AutofillHints.email],
            onChanged: (_) => setState(() {}),
            action: TextInputAction.done,
            onSubmit: _submit,
          ),
          _ErrorLine(_error),
          VibinButton('Получить код', loading: _loading, onPressed: _validEmail(_email.text) ? _submit : null),
        ],
      );
}

class ResetPasswordScreen extends ConsumerStatefulWidget {
  final String email;
  const ResetPasswordScreen({super.key, required this.email});

  @override
  ConsumerState<ResetPasswordScreen> createState() => _ResetPasswordScreenState();
}

class _ResetPasswordScreenState extends ConsumerState<ResetPasswordScreen> with _ResendCooldown<ResetPasswordScreen> {
  final _code = TextEditingController();
  final _password = TextEditingController();
  final _repeat = TextEditingController();
  bool _loading = false;
  bool _touched = false;
  String? _error;

  String get _email => _normEmail(widget.email);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) startCooldown();
    });
  }

  @override
  void dispose() {
    _code.dispose();
    _password.dispose();
    _repeat.dispose();
    super.dispose();
  }

  bool get _valid =>
      _code.text.length == 8 && _passwordError(_password.text) == null && _repeat.text == _password.text;

  Future<void> _submit() async {
    setState(() => _touched = true);
    if (!_valid || _loading) return;
    FocusScope.of(context).unfocus();
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      await ref.read(apiProvider).resetPassword(_email, _code.text, _password.text);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Пароль обновлён. Войди с новым паролем.')),
      );
      context.go('/auth/login');
    } on ApiError catch (e) {
      if (mounted) setState(() => _error = e.userMessage);
    } catch (_) {
      if (mounted) setState(() => _error = 'Что-то пошло не так.');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _resend() async {
    if (cooldown > 0) return;
    try {
      await ref.read(apiProvider).forgotPassword(_email);
      if (mounted) startCooldown();
    } on ApiError catch (e) {
      if (!mounted) return;
      setState(() => _error = e.userMessage);
      if (e.retryAfter != null) startCooldown(e.retryAfter!.inSeconds);
    }
  }

  @override
  Widget build(BuildContext context) => AutofillGroup(
        child: _AuthScaffold(
          title: 'Новый пароль',
          subtitle: 'Введи код из письма для $_email и придумай новый пароль.',
          children: [
            _CodeField(controller: _code, onChanged: (_) => setState(() {})),
            _PasswordField(
              controller: _password,
              label: 'Новый пароль',
              autofill: const [AutofillHints.newPassword],
              helper: 'От 12 до 128 символов.',
              error: _touched ? _passwordError(_password.text) : null,
              onChanged: (_) => setState(() {}),
            ),
            _PasswordField(
              controller: _repeat,
              label: 'Повтори пароль',
              autofill: const [AutofillHints.newPassword],
              error: _touched && _repeat.text != _password.text ? 'Пароли не совпадают' : null,
              onChanged: (_) => setState(() {}),
              action: TextInputAction.done,
              onSubmit: _submit,
            ),
            _ErrorLine(_error),
            VibinButton('Сменить пароль', loading: _loading, onPressed: _loading ? null : _submit),
            const SizedBox(height: 8),
            _TextLink(
              cooldown > 0 ? 'Отправить код ещё раз через $cooldown с' : 'Отправить код ещё раз',
              onTap: cooldown > 0 ? null : _resend,
            ),
          ],
        ),
      );
}
