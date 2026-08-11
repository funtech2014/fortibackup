import 'dart:math' as math;

import 'package:flutter/material.dart';

/// Palette and Material 3 theme for the FortiBackup console.
///
/// Elevated dark: four distinct surface levels so panels read as stacked
/// rather than flat, a duotone cyan→violet accent used for gradients and
/// glows, and status colour reserved for security state so it stays the
/// highest-signal thing on screen.
class FortiColors {
  const FortiColors._();

  /// App background - deepest level, near-black with a blue cast.
  static const Color canvas = Color(0xFF06090F);

  /// Page sections sitting directly on the canvas.
  static const Color surfaceLow = Color(0xFF0B1017);

  /// Cards, sidebar, table rows.
  static const Color surface = Color(0xFF101724);

  /// Hover states, inputs, nested panels.
  static const Color surfaceElevated = Color(0xFF16202F);

  /// Highest level - popovers, active nested rows.
  static const Color surfaceHigh = Color(0xFF1D2839);

  static const Color border = Color(0xFF1E2A3A);
  static const Color borderStrong = Color(0xFF2A3949);

  /// Primary accent - signal cyan.
  static const Color accent = Color(0xFF00E5C7);

  /// Secondary accent, used as the far end of gradients.
  static const Color accentAlt = Color(0xFF7C6CFF);
  static const Color accentDim = Color(0xFF0B6B60);

  static const Color info = Color(0xFF3D9CFF);
  static const Color success = Color(0xFF2ED47A);
  static const Color warning = Color(0xFFFFB020);
  static const Color danger = Color(0xFFFF5C5C);

  static const Color textPrimary = Color(0xFFF0F5FC);
  static const Color textSecondary = Color(0xFF93A2B8);
  static const Color textMuted = Color(0xFF5F6D80);

  /// Colour ramp for an entropy score (0.0 - 8.0 bits per byte).
  static Color forEntropy(double score) {
    if (score >= 7.8) return danger;
    if (score >= 7.0) return warning;
    if (score >= 6.0) return info;
    return success;
  }
}

/// Shared gradients. Kept here so every surface that wants depth pulls from
/// the same two or three ramps instead of inventing its own.
class FortiGradients {
  const FortiGradients._();

  /// Brand ramp, cyan → violet. Headline accents and primary actions.
  static const LinearGradient brand = LinearGradient(
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
    colors: <Color>[FortiColors.accent, FortiColors.accentAlt],
  );

  /// Barely-there sheen that lifts a card off the canvas.
  static LinearGradient cardSheen = LinearGradient(
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
    colors: <Color>[
      Colors.white.withValues(alpha: 0.045),
      Colors.white.withValues(alpha: 0.008),
    ],
  );

  /// Tinted wash for a status-coloured surface.
  static LinearGradient tint(Color color) => LinearGradient(
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
    colors: <Color>[
      color.withValues(alpha: 0.18),
      color.withValues(alpha: 0.04),
    ],
  );
}

class FortiTheme {
  const FortiTheme._();

  static ThemeData get dark {
    const ColorScheme scheme = ColorScheme.dark(
      primary: FortiColors.accent,
      onPrimary: Color(0xFF00201C),
      primaryContainer: FortiColors.accentDim,
      onPrimaryContainer: FortiColors.textPrimary,
      secondary: FortiColors.accentAlt,
      onSecondary: Color(0xFF120E2E),
      surface: FortiColors.surface,
      onSurface: FortiColors.textPrimary,
      surfaceContainerHighest: FortiColors.surfaceElevated,
      onSurfaceVariant: FortiColors.textSecondary,
      error: FortiColors.danger,
      onError: Color(0xFF2B0000),
      outline: FortiColors.border,
      outlineVariant: Color(0xFF1B222D),
    );

    final ThemeData base = ThemeData(
      useMaterial3: true,
      brightness: Brightness.dark,
      colorScheme: scheme,
      scaffoldBackgroundColor: FortiColors.canvas,
      fontFamily: 'Segoe UI',
      visualDensity: VisualDensity.standard,
    );

    return base.copyWith(
      appBarTheme: const AppBarTheme(
        backgroundColor: FortiColors.canvas,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        centerTitle: false,
        titleTextStyle: TextStyle(
          color: FortiColors.textPrimary,
          fontSize: 18,
          fontWeight: FontWeight.w700,
          letterSpacing: -0.2,
        ),
        iconTheme: IconThemeData(color: FortiColors.textSecondary, size: 20),
      ),
      cardTheme: CardThemeData(
        color: FortiColors.surface,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        margin: EdgeInsets.zero,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(18),
          side: const BorderSide(color: FortiColors.border),
        ),
      ),
      dividerTheme: const DividerThemeData(
        color: FortiColors.border,
        thickness: 1,
        space: 1,
      ),
      textTheme: base.textTheme
          .apply(
            bodyColor: FortiColors.textPrimary,
            displayColor: FortiColors.textPrimary,
          )
          .copyWith(
            displaySmall: const TextStyle(
              fontSize: 38,
              fontWeight: FontWeight.w800,
              letterSpacing: -1.0,
              height: 1.05,
              color: FortiColors.textPrimary,
              fontFeatures: <FontFeature>[FontFeature.tabularFigures()],
            ),
            headlineMedium: const TextStyle(
              fontSize: 28,
              fontWeight: FontWeight.w700,
              letterSpacing: -0.6,
              color: FortiColors.textPrimary,
            ),
            headlineSmall: const TextStyle(
              fontSize: 22,
              fontWeight: FontWeight.w700,
              letterSpacing: -0.4,
              color: FortiColors.textPrimary,
            ),
            titleMedium: const TextStyle(
              fontSize: 15.5,
              fontWeight: FontWeight.w600,
              letterSpacing: -0.1,
              color: FortiColors.textPrimary,
            ),
            bodyMedium: const TextStyle(
              fontSize: 13.5,
              height: 1.5,
              color: FortiColors.textPrimary,
            ),
            bodySmall: const TextStyle(
              fontSize: 12.5,
              height: 1.5,
              color: FortiColors.textSecondary,
            ),
            labelSmall: const TextStyle(
              fontSize: 11,
              letterSpacing: 0.7,
              fontWeight: FontWeight.w700,
              color: FortiColors.textMuted,
            ),
          ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: FortiColors.surfaceElevated,
        hintStyle: const TextStyle(color: FortiColors.textMuted, fontSize: 13),
        labelStyle: const TextStyle(
          color: FortiColors.textSecondary,
          fontSize: 13,
        ),
        prefixIconColor: FortiColors.textMuted,
        contentPadding: const EdgeInsets.symmetric(
          horizontal: 16,
          vertical: 16,
        ),
        border: _fieldBorder(FortiColors.border),
        enabledBorder: _fieldBorder(FortiColors.border),
        focusedBorder: _fieldBorder(FortiColors.accent, width: 1.5),
        errorBorder: _fieldBorder(FortiColors.danger),
        focusedErrorBorder: _fieldBorder(FortiColors.danger, width: 1.5),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          backgroundColor: FortiColors.accent,
          foregroundColor: const Color(0xFF00201C),
          disabledBackgroundColor: FortiColors.surfaceElevated,
          disabledForegroundColor: FortiColors.textMuted,
          padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 18),
          textStyle: const TextStyle(
            fontSize: 14.5,
            fontWeight: FontWeight.w700,
            letterSpacing: 0.1,
          ),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
          ),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          foregroundColor: FortiColors.textPrimary,
          side: const BorderSide(color: FortiColors.borderStrong),
          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 16),
          textStyle: const TextStyle(
            fontSize: 13.5,
            fontWeight: FontWeight.w600,
          ),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
          ),
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(
          foregroundColor: FortiColors.accent,
          textStyle: const TextStyle(fontWeight: FontWeight.w600),
        ),
      ),
      iconButtonTheme: IconButtonThemeData(
        style: IconButton.styleFrom(foregroundColor: FortiColors.textSecondary),
      ),
      chipTheme: ChipThemeData(
        backgroundColor: FortiColors.surfaceElevated,
        side: const BorderSide(color: FortiColors.border),
        labelStyle: const TextStyle(fontSize: 12),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      ),
      dataTableTheme: DataTableThemeData(
        headingRowColor: const WidgetStatePropertyAll<Color>(
          Colors.transparent,
        ),
        headingTextStyle: const TextStyle(
          fontSize: 11,
          fontWeight: FontWeight.w700,
          letterSpacing: 0.9,
          color: FortiColors.textMuted,
        ),
        dataTextStyle: const TextStyle(
          fontSize: 13.5,
          color: FortiColors.textPrimary,
        ),
        dividerThickness: 1,
        horizontalMargin: 22,
        columnSpacing: 32,
      ),
      listTileTheme: const ListTileThemeData(
        iconColor: FortiColors.textSecondary,
        textColor: FortiColors.textPrimary,
      ),
      progressIndicatorTheme: const ProgressIndicatorThemeData(
        color: FortiColors.accent,
        linearTrackColor: FortiColors.surfaceHigh,
        linearMinHeight: 8,
      ),
      snackBarTheme: SnackBarThemeData(
        backgroundColor: FortiColors.surfaceHigh,
        contentTextStyle: const TextStyle(
          color: FortiColors.textPrimary,
          fontSize: 13.5,
        ),
        actionTextColor: FortiColors.accent,
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: FortiColors.surface,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(22),
          side: const BorderSide(color: FortiColors.border),
        ),
      ),
      tooltipTheme: TooltipThemeData(
        decoration: BoxDecoration(
          color: FortiColors.surfaceHigh,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: FortiColors.borderStrong),
        ),
        textStyle: const TextStyle(
          color: FortiColors.textPrimary,
          fontSize: 12,
        ),
      ),
    );
  }

  static OutlineInputBorder _fieldBorder(Color color, {double width = 1}) {
    return OutlineInputBorder(
      borderRadius: BorderRadius.circular(12),
      borderSide: BorderSide(color: color, width: width),
    );
  }
}

// ---------------------------------------------------------------------------
// Shared building blocks
// ---------------------------------------------------------------------------

/// Small uppercase caption used above metric values and section headers.
class SectionLabel extends StatelessWidget {
  const SectionLabel(this.text, {super.key});

  final String text;

  @override
  Widget build(BuildContext context) {
    return Text(
      text.toUpperCase(),
      style: const TextStyle(
        fontSize: 10.5,
        letterSpacing: 1.0,
        fontWeight: FontWeight.w700,
        color: FortiColors.textMuted,
      ),
    );
  }
}

/// A plain-English heading with the technical term underneath.
///
/// The product's vocabulary (RPO, entropy, point-in-time) is what the project
/// is assessed on, but it's meaningless to someone using the app - so the
/// friendly label leads and the precise term rides along as a subtitle
/// instead of being dropped.
class LabelWithHint extends StatelessWidget {
  const LabelWithHint({
    super.key,
    required this.label,
    required this.hint,
    this.labelStyle,
  });

  final String label;
  final String hint;
  final TextStyle? labelStyle;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Text(
          label,
          style: labelStyle ??
              const TextStyle(
                fontSize: 13.5,
                fontWeight: FontWeight.w600,
                color: FortiColors.textPrimary,
              ),
        ),
        const SizedBox(height: 2),
        Text(
          hint,
          style: const TextStyle(
            fontSize: 11,
            color: FortiColors.textMuted,
            height: 1.3,
          ),
        ),
      ],
    );
  }
}

/// Card with a faint gradient sheen and optional status tint, so panels read
/// as lifted off the canvas rather than flat rectangles.
class GlassCard extends StatelessWidget {
  const GlassCard({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(22),
    this.tint,
    this.borderRadius = 18,
  });

  final Widget child;
  final EdgeInsetsGeometry padding;

  /// When set, the card takes a wash of this colour - used for alert states.
  final Color? tint;
  final double borderRadius;

  @override
  Widget build(BuildContext context) {
    final Color? t = tint;

    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(borderRadius),
        color: FortiColors.surface,
        border: Border.all(
          color: t == null
              ? FortiColors.border
              : t.withValues(alpha: 0.35),
        ),
        boxShadow: <BoxShadow>[
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.32),
            blurRadius: 24,
            offset: const Offset(0, 8),
          ),
        ],
      ),
      child: DecoratedBox(
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(borderRadius),
          gradient: t == null
              ? FortiGradients.cardSheen
              : FortiGradients.tint(t),
        ),
        child: Material(
          type: MaterialType.transparency,
          child: Padding(padding: padding, child: child),
        ),
      ),
    );
  }
}

/// Rounded-square tinted icon container. The recurring "chip" that sits at
/// the top-left of most cards.
class IconBadge extends StatelessWidget {
  const IconBadge({
    super.key,
    required this.icon,
    required this.color,
    this.size = 42,
    this.gradient = false,
  });

  final IconData icon;
  final Color color;
  final double size;

  /// Use the brand gradient instead of a flat tint - reserved for the one
  /// primary element on a screen.
  final bool gradient;

  @override
  Widget build(BuildContext context) {
    return Container(
      height: size,
      width: size,
      decoration: BoxDecoration(
        gradient: gradient ? FortiGradients.brand : null,
        color: gradient ? null : color.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(size * 0.30),
        border: Border.all(
          color: color.withValues(alpha: gradient ? 0.0 : 0.30),
        ),
        boxShadow: gradient
            ? <BoxShadow>[
                BoxShadow(
                  color: color.withValues(alpha: 0.35),
                  blurRadius: 18,
                  spreadRadius: -4,
                ),
              ]
            : null,
      ),
      child: Icon(
        icon,
        size: size * 0.46,
        color: gradient ? const Color(0xFF00201C) : color,
      ),
    );
  }
}

/// Coloured pill used for statuses, severities and counts.
class StatusPill extends StatelessWidget {
  const StatusPill({
    super.key,
    required this.label,
    required this.color,
    this.icon,
    this.dense = false,
  });

  final String label;
  final Color color;
  final IconData? icon;
  final bool dense;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: dense ? 9 : 12,
        vertical: dense ? 4 : 6,
      ),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.13),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: color.withValues(alpha: 0.38)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          if (icon != null) ...<Widget>[
            Icon(icon, size: dense ? 12 : 14, color: color),
            const SizedBox(width: 6),
          ],
          Text(
            label,
            style: TextStyle(
              color: color,
              fontSize: dense ? 11 : 12,
              fontWeight: FontWeight.w700,
              letterSpacing: 0.1,
            ),
          ),
        ],
      ),
    );
  }
}

/// Circular progress ring with free-form content in the middle.
///
/// Used for the restore dialog's headline progress: a large ring reads as
/// "something substantial is happening" far better than a 6px bar, and the
/// centre is where the percentage and stage live.
class ProgressRing extends StatelessWidget {
  const ProgressRing({
    super.key,
    required this.value,
    required this.center,
    this.size = 168,
    this.strokeWidth = 12,
    this.color = FortiColors.accent,
    this.trackColor = FortiColors.surfaceHigh,
  });

  /// 0.0-1.0, or null for an indeterminate sweep.
  final double? value;
  final Widget center;
  final double size;
  final double strokeWidth;
  final Color color;
  final Color trackColor;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: size,
      width: size,
      child: Stack(
        alignment: Alignment.center,
        children: <Widget>[
          // Soft outer glow, so the ring feels lit rather than drawn.
          Container(
            height: size,
            width: size,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              boxShadow: <BoxShadow>[
                BoxShadow(
                  color: color.withValues(alpha: 0.16),
                  blurRadius: 32,
                  spreadRadius: -8,
                ),
              ],
            ),
          ),
          SizedBox(
            height: size,
            width: size,
            child: CircularProgressIndicator(
              value: value,
              strokeWidth: strokeWidth,
              strokeCap: StrokeCap.round,
              color: color,
              backgroundColor: trackColor,
            ),
          ),
          Padding(
            padding: EdgeInsets.all(strokeWidth + 10),
            child: Center(child: center),
          ),
        ],
      ),
    );
  }
}

/// Horizontal meter with an optional threshold marker, used for the entropy
/// scale and the storage-savings bar.
class MeterBar extends StatelessWidget {
  const MeterBar({
    super.key,
    required this.fraction,
    required this.color,
    this.markerFraction,
    this.height = 8,
  });

  final double fraction;
  final Color color;

  /// Draws a vertical tick at this position, e.g. the quarantine threshold.
  final double? markerFraction;
  final double height;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final double w = constraints.maxWidth;
        final double clamped = fraction.clamp(0.0, 1.0);

        return SizedBox(
          height: height,
          child: Stack(
            children: <Widget>[
              // Track.
              DecoratedBox(
                decoration: BoxDecoration(
                  color: FortiColors.surfaceHigh,
                  borderRadius: BorderRadius.circular(height),
                ),
                child: const SizedBox(width: double.infinity),
              ),
              // Fill.
              FractionallySizedBox(
                widthFactor: clamped,
                child: Container(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      colors: <Color>[
                        color.withValues(alpha: 0.65),
                        color,
                      ],
                    ),
                    borderRadius: BorderRadius.circular(height),
                    boxShadow: <BoxShadow>[
                      BoxShadow(
                        color: color.withValues(alpha: 0.45),
                        blurRadius: 10,
                        spreadRadius: -2,
                      ),
                    ],
                  ),
                ),
              ),
              if (markerFraction != null)
                Positioned(
                  left: (w * markerFraction!.clamp(0.0, 1.0) - 1).clamp(
                    0.0,
                    math.max(0.0, w - 2),
                  ),
                  child: Container(
                    width: 2,
                    height: height,
                    color: FortiColors.textPrimary.withValues(alpha: 0.75),
                  ),
                ),
            ],
          ),
        );
      },
    );
  }
}
