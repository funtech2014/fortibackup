import 'dart:ui' show ImageFilter;

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../providers/auth_provider.dart';
import '../theme/app_theme.dart';
import 'widgets/animated_login_background.dart';

/// Sign-in / registration surface for the FortiBackup console.
///
/// Sits on an [AnimatedLoginBackground]; two-pane on wide viewports (brand
/// panel + frosted form card), single column on narrow ones so the same screen
/// serves the web console and the desktop agent.
class LoginScreen extends StatefulWidget {
  const LoginScreen({super.key});

  @override
  State<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends State<LoginScreen>
    with SingleTickerProviderStateMixin {
  final GlobalKey<FormState> _formKey = GlobalKey<FormState>();
  final TextEditingController _emailCtrl = TextEditingController();
  final TextEditingController _passwordCtrl = TextEditingController();

  bool _obscure = true;
  bool _isRegistering = false;

  /// Drives the staggered entrance of the brand panel and the form card.
  late final AnimationController _entrance = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1100),
  )..forward();

  @override
  void dispose() {
    _entrance.dispose();
    _emailCtrl.dispose();
    _passwordCtrl.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (!(_formKey.currentState?.validate() ?? false)) return;

    final AuthProvider auth = context.read<AuthProvider>();
    final bool ok = _isRegistering
        ? await auth.register(_emailCtrl.text, _passwordCtrl.text)
        : await auth.signIn(_emailCtrl.text, _passwordCtrl.text);

    if (!ok && mounted) {
      final String message = auth.errorMessage ?? 'Authentication failed.';
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(message)));
    }
  }

  Future<void> _resetPassword() async {
    final String email = _emailCtrl.text.trim();
    if (email.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Enter your email address first.')),
      );
      return;
    }
    await context.read<AuthProvider>().sendPasswordReset(email);
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('Password reset link sent to $email.')),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.transparent,
      body: AnimatedLoginBackground(
        child: LayoutBuilder(
          builder: (BuildContext context, BoxConstraints constraints) {
            final bool wide = constraints.maxWidth >= 900;

            if (!wide) {
              return SafeArea(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 20,
                    vertical: 32,
                  ),
                  child: Center(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 440),
                      child: _Entrance(
                        controller: _entrance,
                        start: 0.15,
                        child: _GlassCard(child: _buildForm(compact: true)),
                      ),
                    ),
                  ),
                ),
              );
            }

            return SafeArea(
              child: Row(
                children: <Widget>[
                  Expanded(
                    flex: 5,
                    child: _Entrance(
                      controller: _entrance,
                      start: 0.0,
                      slideFrom: const Offset(-0.06, 0),
                      child: _BrandPanel(entrance: _entrance),
                    ),
                  ),
                  Expanded(
                    flex: 4,
                    child: Center(
                      child: SingleChildScrollView(
                        padding: const EdgeInsets.all(40),
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 430),
                          child: _Entrance(
                            controller: _entrance,
                            start: 0.25,
                            slideFrom: const Offset(0.06, 0),
                            child: _GlassCard(
                              child: _buildForm(compact: false),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            );
          },
        ),
      ),
    );
  }

  Widget _buildForm({required bool compact}) {
    final AuthProvider auth = context.watch<AuthProvider>();
    final bool busy = auth.isBusy;

    return Form(
      key: _formKey,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          if (compact) ...<Widget>[
            Row(
              children: <Widget>[
                const _BrandMark(size: 40),
                const SizedBox(width: 12),
                Text(
                  'FortiBackup',
                  style: Theme.of(context).textTheme.headlineSmall,
                ),
              ],
            ),
            const SizedBox(height: 26),
          ],
          // Animated headline swap between sign-in and register.
          AnimatedSwitcher(
            duration: const Duration(milliseconds: 260),
            transitionBuilder: (Widget child, Animation<double> anim) {
              return FadeTransition(
                opacity: anim,
                child: SlideTransition(
                  position: Tween<Offset>(
                    begin: const Offset(0, 0.25),
                    end: Offset.zero,
                  ).animate(anim),
                  child: child,
                ),
              );
            },
            child: Column(
              key: ValueKey<bool>(_isRegistering),
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  _isRegistering
                      ? 'Create console account'
                      : 'Sign in to console',
                  style: Theme.of(context).textTheme.headlineSmall,
                ),
                const SizedBox(height: 8),
                const Text(
                  'Zero-knowledge, block-level backup with ransomware '
                  'detection.',
                  style: TextStyle(
                    color: FortiColors.textSecondary,
                    fontSize: 13,
                    height: 1.4,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 26),
          TextFormField(
            controller: _emailCtrl,
            enabled: !busy,
            keyboardType: TextInputType.emailAddress,
            autofillHints: const <String>[AutofillHints.email],
            decoration: const InputDecoration(
              labelText: 'Work email',
              hintText: 'you@company.com',
              prefixIcon: Icon(Icons.alternate_email, size: 18),
            ),
            validator: (String? value) {
              final String v = (value ?? '').trim();
              if (v.isEmpty) return 'Email is required.';
              if (!v.contains('@') || !v.contains('.')) {
                return 'Enter a valid email address.';
              }
              return null;
            },
          ),
          const SizedBox(height: 16),
          TextFormField(
            controller: _passwordCtrl,
            enabled: !busy,
            obscureText: _obscure,
            autofillHints: const <String>[AutofillHints.password],
            onFieldSubmitted: (_) => busy ? null : _submit(),
            decoration: InputDecoration(
              labelText: 'Password',
              prefixIcon: const Icon(Icons.lock_outline, size: 18),
              suffixIcon: IconButton(
                icon: Icon(
                  _obscure
                      ? Icons.visibility_outlined
                      : Icons.visibility_off_outlined,
                  size: 18,
                ),
                onPressed: () => setState(() => _obscure = !_obscure),
                tooltip: _obscure ? 'Show password' : 'Hide password',
              ),
            ),
            validator: (String? value) {
              if ((value ?? '').isEmpty) return 'Password is required.';
              if ((value ?? '').length < 6) {
                return 'Must be at least 6 characters.';
              }
              return null;
            },
          ),
          if (!_isRegistering)
            Align(
              alignment: Alignment.centerRight,
              child: TextButton(
                onPressed: busy ? null : _resetPassword,
                child: const Text('Forgot password?'),
              ),
            )
          else
            const SizedBox(height: 12),
          if (auth.errorMessage != null) ...<Widget>[
            const SizedBox(height: 4),
            _ErrorBanner(message: auth.errorMessage!),
          ],
          const SizedBox(height: 20),
          _GlowButton(
            busy: busy,
            onPressed: busy ? null : _submit,
            label: _isRegistering ? 'Create account' : 'Sign in',
          ),
          const SizedBox(height: 18),
          Center(
            child: TextButton(
              onPressed: busy
                  ? null
                  : () {
                      context.read<AuthProvider>().clearError();
                      setState(() => _isRegistering = !_isRegistering);
                    },
              child: Text(
                _isRegistering
                    ? 'Already enrolled? Sign in'
                    : 'Need an account? Register',
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Fade + slide entrance driven off a shared controller, offset by [start] so
/// panels arrive in sequence rather than all at once.
class _Entrance extends StatelessWidget {
  const _Entrance({
    required this.controller,
    required this.child,
    this.start = 0.0,
    this.slideFrom = const Offset(0, 0.08),
  });

  final Animation<double> controller;
  final Widget child;
  final double start;
  final Offset slideFrom;

  @override
  Widget build(BuildContext context) {
    final Animation<double> curve = CurvedAnimation(
      parent: controller,
      curve: Interval(
        start,
        (start + 0.75).clamp(0.0, 1.0),
        curve: Curves.easeOutCubic,
      ),
    );

    return FadeTransition(
      opacity: curve,
      child: SlideTransition(
        position: Tween<Offset>(
          begin: slideFrom,
          end: Offset.zero,
        ).animate(curve),
        child: child,
      ),
    );
  }
}

/// Frosted, translucent container holding the auth form.
class _GlassCard extends StatelessWidget {
  const _GlassCard({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(22),
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: 24, sigmaY: 24),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 32, vertical: 34),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(22),
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: <Color>[
                Colors.white.withValues(alpha: 0.07),
                Colors.white.withValues(alpha: 0.02),
              ],
            ),
            border: Border.all(color: Colors.white.withValues(alpha: 0.12)),
            boxShadow: <BoxShadow>[
              BoxShadow(
                color: Colors.black.withValues(alpha: 0.45),
                blurRadius: 40,
                offset: const Offset(0, 18),
              ),
            ],
          ),
          child: child,
        ),
      ),
    );
  }
}

/// Primary CTA with an accent glow that softly breathes while idle.
class _GlowButton extends StatelessWidget {
  const _GlowButton({
    required this.busy,
    required this.onPressed,
    required this.label,
  });

  final bool busy;
  final VoidCallback? onPressed;
  final String label;

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(10),
        boxShadow: busy
            ? const <BoxShadow>[]
            : <BoxShadow>[
                BoxShadow(
                  color: FortiColors.accent.withValues(alpha: 0.35),
                  blurRadius: 24,
                  spreadRadius: -4,
                  offset: const Offset(0, 6),
                ),
              ],
      ),
      child: FilledButton(
        onPressed: onPressed,
        child: busy
            ? const SizedBox(
                height: 18,
                width: 18,
                child: CircularProgressIndicator(strokeWidth: 2),
              )
            : Text(label),
      ),
    );
  }
}

class _ErrorBanner extends StatelessWidget {
  const _ErrorBanner({required this.message});

  final String message;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: FortiColors.danger.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: FortiColors.danger.withValues(alpha: 0.4)),
      ),
      child: Row(
        children: <Widget>[
          const Icon(Icons.error_outline, color: FortiColors.danger, size: 18),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              message,
              style: const TextStyle(color: FortiColors.danger, fontSize: 12.5),
            ),
          ),
        ],
      ),
    );
  }
}

/// Rounded app mark with an accent glow.
class _BrandMark extends StatelessWidget {
  const _BrandMark({this.size = 48});

  final double size;

  @override
  Widget build(BuildContext context) {
    return Container(
      height: size,
      width: size,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(size * 0.3),
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: <Color>[
            FortiColors.accent.withValues(alpha: 0.30),
            FortiColors.accent.withValues(alpha: 0.06),
          ],
        ),
        border: Border.all(color: FortiColors.accent.withValues(alpha: 0.45)),
        boxShadow: <BoxShadow>[
          BoxShadow(
            color: FortiColors.accent.withValues(alpha: 0.25),
            blurRadius: 18,
            spreadRadius: -2,
          ),
        ],
      ),
      child: Icon(
        Icons.shield_moon_outlined,
        color: FortiColors.accent,
        size: size * 0.55,
      ),
    );
  }
}

/// Left marketing/brand column shown on wide viewports.
class _BrandPanel extends StatelessWidget {
  const _BrandPanel({required this.entrance});

  final Animation<double> entrance;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(56, 48, 32, 48),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              const _BrandMark(),
              const SizedBox(width: 14),
              const Text(
                'FortiBackup',
                style: TextStyle(
                  fontSize: 26,
                  fontWeight: FontWeight.w700,
                  letterSpacing: 0.4,
                  color: FortiColors.textPrimary,
                ),
              ),
            ],
          ),
          const SizedBox(height: 40),
          // Gradient headline reads as the hero moment of the screen.
          ShaderMask(
            shaderCallback: (Rect bounds) => const LinearGradient(
              colors: <Color>[FortiColors.textPrimary, FortiColors.accent],
            ).createShader(bounds),
            child: const Text(
              'Immutable backups that\nransomware cannot touch.',
              style: TextStyle(
                fontSize: 36,
                height: 1.22,
                fontWeight: FontWeight.w700,
                letterSpacing: -0.5,
                color: Colors.white,
              ),
            ),
          ),
          const SizedBox(height: 36),
          for (int i = 0; i < _features.length; i++)
            _Entrance(
              controller: entrance,
              start: 0.30 + i * 0.10,
              slideFrom: const Offset(-0.05, 0),
              child: _FeatureLine(feature: _features[i]),
            ),
          const SizedBox(height: 12),
          Row(
            children: <Widget>[
              const _TrustChip(icon: Icons.lock_outline, label: 'AES-256'),
              const SizedBox(width: 10),
              const _TrustChip(
                icon: Icons.verified_user_outlined,
                label: 'SOC 2 Type II',
              ),
              const SizedBox(width: 10),
              const _TrustChip(
                icon: Icons.cloud_done_outlined,
                label: '99.99% uptime',
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _Feature {
  const _Feature(this.icon, this.title, this.subtitle);

  final IconData icon;
  final String title;
  final String subtitle;
}

const List<_Feature> _features = <_Feature>[
  _Feature(
    Icons.fingerprint,
    'SHA-256 block deduplication',
    'Every unique block stored exactly once.',
  ),
  _Feature(
    Icons.query_stats_outlined,
    'Entropy anomaly detection',
    'Encrypted payloads quarantined before upload.',
  ),
  _Feature(
    Icons.history_toggle_off_outlined,
    'Point-in-time restore',
    'Roll any machine back to a known-good snapshot.',
  ),
];

class _FeatureLine extends StatelessWidget {
  const _FeatureLine({required this.feature});

  final _Feature feature;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 22),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Container(
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(
              color: FortiColors.accent.withValues(alpha: 0.10),
              borderRadius: BorderRadius.circular(9),
              border: Border.all(
                color: FortiColors.accent.withValues(alpha: 0.22),
              ),
            ),
            child: Icon(feature.icon, color: FortiColors.accent, size: 18),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  feature.title,
                  style: const TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                    color: FortiColors.textPrimary,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  feature.subtitle,
                  style: const TextStyle(
                    fontSize: 12.5,
                    color: FortiColors.textSecondary,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// Small translucent badge used for the compliance row.
class _TrustChip extends StatelessWidget {
  const _TrustChip({required this.icon, required this.label});

  final IconData icon;
  final String label;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.05),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: Colors.white.withValues(alpha: 0.10)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Icon(icon, size: 13, color: FortiColors.textSecondary),
          const SizedBox(width: 6),
          Text(
            label,
            style: const TextStyle(
              fontSize: 11.5,
              color: FortiColors.textSecondary,
              fontWeight: FontWeight.w500,
            ),
          ),
        ],
      ),
    );
  }
}
