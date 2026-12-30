import 'dart:async';
import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:localsend_app/util/native/platform_check.dart';

/// Shared Bézier curves and durations extracted from the UI motion principles.
/// All animations are finite and event-driven so Android stays low-power.
class LinkSendMotion {
  const LinkSendMotion._();

  static const Curve snappy = Cubic(0.16, 1.0, 0.3, 1.0);
  static const Curve springOut = Cubic(0.34, 1.15, 0.64, 1.0);
  static const Curve fluidLayout = Cubic(0.22, 1.0, 0.36, 1.0);

  static const Duration fast = Duration(milliseconds: 160);
  static const Duration medium = Duration(milliseconds: 200);
  static const Duration layout = Duration(milliseconds: 300);

  /// Returns [Duration.zero] when the platform requests reduced motion.
  static Duration effectiveDuration(BuildContext context, Duration normal) {
    return MediaQuery.disableAnimationsOf(context) ? Duration.zero : normal;
  }
}

/// Theme extension providing Liquid Glass Obsidian (dark) and Frosted Porcelain (light) tokens.
@immutable
class LinkSendGlassColors extends ThemeExtension<LinkSendGlassColors> {
  final Color canvas;
  final Color ambientGlow;
  final Color glassFill;
  final Color glassFillStrong;
  final Color borderColor;
  final Color specularHighlight;
  final List<Color> sentBubbleGradient;
  final Color sentBubbleBorder;
  final Color receivedBubbleColor;
  final Color accent;
  final Color accentSecondary;
  final Color onlineEmerald;
  final Color onlineText;
  final Color shadowColor;

  const LinkSendGlassColors({
    required this.canvas,
    required this.ambientGlow,
    required this.glassFill,
    required this.glassFillStrong,
    required this.borderColor,
    required this.specularHighlight,
    required this.sentBubbleGradient,
    required this.sentBubbleBorder,
    required this.receivedBubbleColor,
    required this.accent,
    required this.accentSecondary,
    required this.onlineEmerald,
    required this.onlineText,
    required this.shadowColor,
  });

  factory LinkSendGlassColors.dark() => LinkSendGlassColors(
    canvas: const Color(0xFF0B0F17),
    ambientGlow: const Color(0xFF0E7490).withValues(alpha: 0.20),
    glassFill: const Color(0xFF131B2B).withValues(alpha: 0.78),
    glassFillStrong: const Color(0xFF111827).withValues(alpha: 0.88),
    borderColor: Colors.white.withValues(alpha: 0.11),
    specularHighlight: Colors.white.withValues(alpha: 0.14),
    sentBubbleGradient: const [Color(0xFF134E4A), Color(0xFF0F3A4A)],
    sentBubbleBorder: const Color(0xFF2DD4BF).withValues(alpha: 0.34),
    receivedBubbleColor: const Color(0xFF161F30),
    accent: const Color(0xFF2DD4BF),
    accentSecondary: const Color(0xFF38BDF8),
    onlineEmerald: const Color(0xFF10B981),
    onlineText: const Color(0xFF10B981),
    shadowColor: Colors.black.withValues(alpha: 0.38),
  );

  factory LinkSendGlassColors.light() => LinkSendGlassColors(
    canvas: const Color(0xFFEFF4F9),
    ambientGlow: const Color(0xFF0F766E).withValues(alpha: 0.10),
    glassFill: Colors.white.withValues(alpha: 0.80),
    glassFillStrong: Colors.white.withValues(alpha: 0.92),
    borderColor: const Color(0xFFCBD5E1).withValues(alpha: 0.75),
    specularHighlight: Colors.white.withValues(alpha: 0.90),
    sentBubbleGradient: const [Color(0xFFCCFBF1), Color(0xFFD8F3F8)],
    sentBubbleBorder: const Color(0xFF0F766E).withValues(alpha: 0.28),
    receivedBubbleColor: Colors.white,
    accent: const Color(0xFF0F766E),
    accentSecondary: const Color(0xFF0284C7),
    onlineEmerald: const Color(0xFF10B981),
    onlineText: const Color(0xFF047857),
    shadowColor: const Color(0xFF0F172A).withValues(alpha: 0.08),
  );

  factory LinkSendGlassColors.fromColorScheme(ColorScheme scheme) {
    final isDark = scheme.brightness == Brightness.dark;
    final base = isDark ? LinkSendGlassColors.dark() : LinkSendGlassColors.light();
    final isOled = isDark && scheme.surface == Colors.black;
    return base.copyWith(
      canvas: scheme.surface,
      ambientGlow: scheme.primary.withValues(alpha: isDark ? 0.18 : 0.10),
      accent: scheme.primary,
      accentSecondary: scheme.secondary,
      sentBubbleBorder: scheme.primary.withValues(alpha: isDark ? 0.34 : 0.28),
      glassFill: isOled ? const Color(0xFF080B10).withValues(alpha: 0.84) : null,
      glassFillStrong: isOled ? const Color(0xFF05070B).withValues(alpha: 0.94) : null,
      receivedBubbleColor: isOled ? const Color(0xFF0E131D) : null,
    );
  }

  static LinkSendGlassColors of(BuildContext context) {
    final theme = Theme.of(context);
    final ext = theme.extension<LinkSendGlassColors>();
    if (ext != null) return ext;
    return theme.brightness == Brightness.dark ? LinkSendGlassColors.dark() : LinkSendGlassColors.light();
  }

  @override
  LinkSendGlassColors copyWith({
    Color? canvas,
    Color? ambientGlow,
    Color? glassFill,
    Color? glassFillStrong,
    Color? borderColor,
    Color? specularHighlight,
    List<Color>? sentBubbleGradient,
    Color? sentBubbleBorder,
    Color? receivedBubbleColor,
    Color? accent,
    Color? accentSecondary,
    Color? onlineEmerald,
    Color? onlineText,
    Color? shadowColor,
  }) {
    return LinkSendGlassColors(
      canvas: canvas ?? this.canvas,
      ambientGlow: ambientGlow ?? this.ambientGlow,
      glassFill: glassFill ?? this.glassFill,
      glassFillStrong: glassFillStrong ?? this.glassFillStrong,
      borderColor: borderColor ?? this.borderColor,
      specularHighlight: specularHighlight ?? this.specularHighlight,
      sentBubbleGradient: sentBubbleGradient ?? this.sentBubbleGradient,
      sentBubbleBorder: sentBubbleBorder ?? this.sentBubbleBorder,
      receivedBubbleColor: receivedBubbleColor ?? this.receivedBubbleColor,
      accent: accent ?? this.accent,
      accentSecondary: accentSecondary ?? this.accentSecondary,
      onlineEmerald: onlineEmerald ?? this.onlineEmerald,
      onlineText: onlineText ?? this.onlineText,
      shadowColor: shadowColor ?? this.shadowColor,
    );
  }

  @override
  LinkSendGlassColors lerp(ThemeExtension<LinkSendGlassColors>? other, double t) {
    if (other is! LinkSendGlassColors) return this;
    return LinkSendGlassColors(
      canvas: Color.lerp(canvas, other.canvas, t)!,
      ambientGlow: Color.lerp(ambientGlow, other.ambientGlow, t)!,
      glassFill: Color.lerp(glassFill, other.glassFill, t)!,
      glassFillStrong: Color.lerp(glassFillStrong, other.glassFillStrong, t)!,
      borderColor: Color.lerp(borderColor, other.borderColor, t)!,
      specularHighlight: Color.lerp(specularHighlight, other.specularHighlight, t)!,
      sentBubbleGradient: [
        Color.lerp(sentBubbleGradient.first, other.sentBubbleGradient.first, t)!,
        Color.lerp(sentBubbleGradient.last, other.sentBubbleGradient.last, t)!,
      ],
      sentBubbleBorder: Color.lerp(sentBubbleBorder, other.sentBubbleBorder, t)!,
      receivedBubbleColor: Color.lerp(receivedBubbleColor, other.receivedBubbleColor, t)!,
      accent: Color.lerp(accent, other.accent, t)!,
      accentSecondary: Color.lerp(accentSecondary, other.accentSecondary, t)!,
      onlineEmerald: Color.lerp(onlineEmerald, other.onlineEmerald, t)!,
      onlineText: Color.lerp(onlineText, other.onlineText, t)!,
      shadowColor: Color.lerp(shadowColor, other.shadowColor, t)!,
    );
  }
}

/// Liquid glass surface with optional frosted blur (keep `enableBlur: false` inside scrolling lists),
/// translucent fill, subtle top specular sheen, and crisp 1px rim border.
class LinkSendGlassSurface extends StatelessWidget {
  final Widget child;
  final BorderRadius borderRadius;
  final bool enableBlur;
  final double blurSigma;
  final Color? color;
  final Border? border;
  final EdgeInsetsGeometry? padding;
  final List<BoxShadow>? boxShadow;
  final bool showSpecularSheen;

  const LinkSendGlassSurface({
    required this.child,
    this.borderRadius = const BorderRadius.all(Radius.circular(16)),
    this.enableBlur = false,
    this.blurSigma = 16,
    this.color,
    this.border,
    this.padding,
    this.boxShadow,
    this.showSpecularSheen = true,
    super.key,
  });

  @override
  Widget build(BuildContext context) {
    final glass = LinkSendGlassColors.of(context);
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final fill = color ?? (enableBlur ? glass.glassFill : glass.glassFillStrong);

    Widget content = DecoratedBox(
      decoration: BoxDecoration(
        color: fill,
        borderRadius: borderRadius,
        border: border ?? Border.all(color: glass.borderColor, width: 1),
        gradient: showSpecularSheen
            ? LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [
                  Color.alphaBlend(
                    glass.specularHighlight.withValues(alpha: isDark ? 0.08 : 0.35),
                    fill,
                  ),
                  fill,
                ],
                stops: const [0.0, 0.32],
              )
            : null,
      ),
      child: padding != null ? Padding(padding: padding!, child: child) : child,
    );

    if (enableBlur) {
      content = ClipRRect(
        borderRadius: borderRadius,
        child: BackdropFilter(
          filter: ImageFilter.blur(sigmaX: blurSigma, sigmaY: blurSigma),
          child: content,
        ),
      );
    } else if (borderRadius != BorderRadius.zero) {
      content = ClipRRect(
        borderRadius: borderRadius,
        child: content,
      );
    }

    if (boxShadow != null && boxShadow!.isNotEmpty) {
      return DecoratedBox(
        decoration: BoxDecoration(
          borderRadius: borderRadius,
          boxShadow: boxShadow,
        ),
        child: content,
      );
    }
    return content;
  }
}

/// Lightweight press-scale feedback (0.97 on down, spring back on release).
class TactilePress extends StatefulWidget {
  final Widget child;
  final VoidCallback? onTap;
  final double scale;
  final bool enabled;

  const TactilePress({
    required this.child,
    this.onTap,
    this.scale = 0.97,
    this.enabled = true,
    super.key,
  });

  @override
  State<TactilePress> createState() => _TactilePressState();
}

class _TactilePressState extends State<TactilePress> {
  bool _pressed = false;
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    final active = widget.enabled;
    final disableAnimations = MediaQuery.disableAnimationsOf(context);
    final duration = disableAnimations
        ? Duration.zero
        : (_pressed ? const Duration(milliseconds: 90) : LinkSendMotion.fast);

    Widget interactiveChild = widget.child;
    if (widget.onTap != null) {
      final theme = Theme.of(context);
      interactiveChild = FocusableActionDetector(
        enabled: active,
        mouseCursor: active ? SystemMouseCursors.click : SystemMouseCursors.basic,
        onShowFocusHighlight: (focused) => setState(() => _focused = focused),
        actions: <Type, Action<Intent>>{
          ActivateIntent: CallbackAction<ActivateIntent>(
            onInvoke: (_) {
              if (active) widget.onTap?.call();
              return null;
            },
          ),
          ButtonActivateIntent: CallbackAction<ButtonActivateIntent>(
            onInvoke: (_) {
              if (active) widget.onTap?.call();
              return null;
            },
          ),
        },
        child: DecoratedBox(
          position: DecorationPosition.foreground,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(14),
            border: _focused ? Border.all(color: theme.colorScheme.primary, width: 2) : null,
          ),
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: active ? widget.onTap : null,
            child: widget.child,
          ),
        ),
      );
    }

    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: active ? (_) => setState(() => _pressed = true) : null,
      onPointerUp: active ? (_) => setState(() => _pressed = false) : null,
      onPointerCancel: active ? (_) => setState(() => _pressed = false) : null,
      child: AnimatedScale(
        scale: (_pressed && active && !disableAnimations) ? widget.scale : 1.0,
        duration: duration,
        curve: _pressed ? Curves.easeOut : LinkSendMotion.springOut,
        child: interactiveChild,
      ),
    );
  }
}

/// Odometer-style rolling digits with tabular figures while keeping symbols (like '%') fixed.
class NumberFlowText extends StatelessWidget {
  final String text;
  final TextStyle? style;

  const NumberFlowText(
    this.text, {
    this.style,
    super.key,
  });

  @override
  Widget build(BuildContext context) {
    final effectiveStyle = (style ?? DefaultTextStyle.of(context).style).copyWith(
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    final disableAnimations = MediaQuery.disableAnimationsOf(context);
    final duration = LinkSendMotion.effectiveDuration(context, LinkSendMotion.fast);
    final chars = text.split('');
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (int i = 0; i < chars.length; i++)
          (_isDigit(chars[i]) && !disableAnimations)
              ? ClipRect(
                  child: AnimatedSwitcher(
                    duration: duration,
                    switchInCurve: LinkSendMotion.snappy,
                    switchOutCurve: Curves.easeOut,
                    transitionBuilder: (child, animation) {
                      final offset = Tween<Offset>(
                        begin: const Offset(0, 0.55),
                        end: Offset.zero,
                      ).animate(animation);
                      return FadeTransition(
                        opacity: animation,
                        child: SlideTransition(position: offset, child: child),
                      );
                    },
                    child: Text(
                      chars[i],
                      key: ValueKey('d_${chars.length - i}_${chars[i]}'),
                      style: effectiveStyle,
                    ),
                  ),
                )
              : Text(chars[i], style: effectiveStyle),
      ],
    );
  }

  static bool _isDigit(String ch) => ch.length == 1 && ch.codeUnitAt(0) >= 48 && ch.codeUnitAt(0) <= 57;
}

/// Copy button that morphs from copy icon to emerald check mark on tap.
class MorphCopyButton extends StatefulWidget {
  final FutureOr<void> Function() onCopy;
  final double size;
  final Color? color;
  final Color? successColor;
  final String tooltip;
  final EdgeInsetsGeometry padding;
  final double? minTouchTarget;

  const MorphCopyButton({
    required this.onCopy,
    this.size = 16,
    this.color,
    this.successColor,
    this.tooltip = '复制',
    this.padding = const EdgeInsets.all(4),
    this.minTouchTarget,
    super.key,
  });

  @override
  State<MorphCopyButton> createState() => _MorphCopyButtonState();
}

class _MorphCopyButtonState extends State<MorphCopyButton> {
  bool _copied = false;
  Timer? _resetTimer;

  @override
  void dispose() {
    _resetTimer?.cancel();
    super.dispose();
  }

  Future<void> _handleTap() async {
    await widget.onCopy();
    if (!mounted) return;
    _resetTimer?.cancel();
    setState(() => _copied = true);
    _resetTimer = Timer(const Duration(milliseconds: 1500), () {
      if (mounted) {
        setState(() => _copied = false);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final glass = LinkSendGlassColors.of(context);
    final normalColor = widget.color ?? Theme.of(context).colorScheme.onSurfaceVariant;
    final doneColor = widget.successColor ?? glass.onlineText;
    final duration = LinkSendMotion.effectiveDuration(context, LinkSendMotion.medium);
    final minTarget = widget.minTouchTarget ?? (checkPlatformIsDesktop() ? 32.0 : 48.0);
    final semanticLabel = _copied ? '已复制' : widget.tooltip;

    return Semantics(
      button: true,
      liveRegion: true,
      label: semanticLabel,
      child: Tooltip(
        message: semanticLabel,
        child: InkWell(
          borderRadius: BorderRadius.circular(8),
          onTap: _handleTap,
          child: ConstrainedBox(
            constraints: BoxConstraints(minWidth: minTarget, minHeight: minTarget),
            child: Center(
              widthFactor: 1.0,
              heightFactor: 1.0,
              child: Padding(
                padding: widget.padding,
                child: AnimatedSwitcher(
                  duration: duration,
                  switchInCurve: LinkSendMotion.springOut,
                  switchOutCurve: Curves.easeOut,
                  transitionBuilder: (child, animation) => FadeTransition(
                    opacity: animation,
                    child: ScaleTransition(scale: animation, child: child),
                  ),
                  child: _copied
                      ? Icon(
                          Icons.check_rounded,
                          key: const ValueKey('copied'),
                          size: widget.size,
                          color: doneColor,
                        )
                      : Icon(
                          Icons.copy_rounded,
                          key: const ValueKey('copy'),
                          size: widget.size,
                          color: normalColor,
                        ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Animate-UI inspired 46x26 spring pill switch with track glow, keyboard focus, and >=48dp touch target.
class SpringSwitch extends StatefulWidget {
  final bool value;
  final ValueChanged<bool>? onChanged;
  final String? label;

  const SpringSwitch({
    required this.value,
    required this.onChanged,
    this.label,
    super.key,
  });

  @override
  State<SpringSwitch> createState() => _SpringSwitchState();
}

class _SpringSwitchState extends State<SpringSwitch> {
  bool _focused = false;

  void _toggle() {
    if (widget.onChanged != null) {
      widget.onChanged!(!widget.value);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final glass = LinkSendGlassColors.of(context);
    final enabled = widget.onChanged != null;
    final isDark = theme.brightness == Brightness.dark;
    final duration = LinkSendMotion.effectiveDuration(context, LinkSendMotion.medium);

    final trackColor = widget.value
        ? glass.accent.withValues(alpha: enabled ? 1.0 : 0.45)
        : (isDark ? Colors.white.withValues(alpha: 0.12) : const Color(0xFFCBD5E1));

    return Semantics(
      toggled: widget.value,
      enabled: enabled,
      button: true,
      label: widget.label,
      child: FocusableActionDetector(
        enabled: enabled,
        mouseCursor: enabled ? SystemMouseCursors.click : SystemMouseCursors.basic,
        onShowFocusHighlight: (focused) => setState(() => _focused = focused),
        actions: <Type, Action<Intent>>{
          ActivateIntent: CallbackAction<ActivateIntent>(
            onInvoke: (_) {
              _toggle();
              return null;
            },
          ),
          ButtonActivateIntent: CallbackAction<ButtonActivateIntent>(
            onInvoke: (_) {
              _toggle();
              return null;
            },
          ),
        },
        child: GestureDetector(
          onTap: enabled ? _toggle : null,
          behavior: HitTestBehavior.opaque,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
            child: Center(
              widthFactor: 1.0,
              heightFactor: 1.0,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(999),
                  border: _focused
                      ? Border.all(color: theme.colorScheme.primary, width: 2)
                      : Border.all(color: Colors.transparent, width: 2),
                ),
                child: Padding(
                  padding: const EdgeInsets.all(2),
                  child: AnimatedContainer(
                    duration: duration,
                    curve: LinkSendMotion.snappy,
                    width: 46,
                    height: 26,
                    padding: const EdgeInsets.all(3),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(999),
                      color: trackColor,
                      border: Border.all(
                        color: widget.value ? glass.accent.withValues(alpha: 0.6) : glass.borderColor,
                        width: 1,
                      ),
                      boxShadow: (widget.value && enabled)
                          ? [
                              BoxShadow(
                                color: glass.accent.withValues(alpha: 0.35),
                                blurRadius: 10,
                                offset: const Offset(0, 2),
                              ),
                            ]
                          : null,
                    ),
                    child: AnimatedAlign(
                      duration: duration,
                      curve: LinkSendMotion.springOut,
                      alignment: widget.value ? Alignment.centerRight : Alignment.centerLeft,
                      child: Container(
                        width: 18,
                        height: 18,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: widget.value && isDark ? const Color(0xFF042F2E) : Colors.white,
                          boxShadow: [
                            BoxShadow(
                              color: Colors.black.withValues(alpha: 0.22),
                              blurRadius: 4,
                              offset: const Offset(0, 1),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Sleek 5px rounded progress track with luminous gradient fill and smooth width animation.
class LiquidProgressBar extends StatelessWidget {
  final double? value;
  final double height;

  const LiquidProgressBar({
    required this.value,
    this.height = 5,
    super.key,
  });

  @override
  Widget build(BuildContext context) {
    final glass = LinkSendGlassColors.of(context);
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final trackColor = isDark ? Colors.white.withValues(alpha: 0.10) : const Color(0xFFCBD5E1).withValues(alpha: 0.65);

    if (value == null) {
      return ClipRRect(
        borderRadius: BorderRadius.circular(height),
        child: LinearProgressIndicator(
          minHeight: height,
          backgroundColor: trackColor,
          valueColor: AlwaysStoppedAnimation<Color>(glass.accent),
        ),
      );
    }

    final clamped = value!.clamp(0.0, 1.0);
    final duration = LinkSendMotion.effectiveDuration(context, LinkSendMotion.fast);
    return Container(
      height: height,
      width: double.infinity,
      decoration: BoxDecoration(
        color: trackColor,
        borderRadius: BorderRadius.circular(height),
      ),
      child: Align(
        alignment: Alignment.centerLeft,
        child: AnimatedFractionallySizedBox(
          duration: duration,
          curve: LinkSendMotion.snappy,
          widthFactor: clamped,
          heightFactor: 1,
          child: DecoratedBox(
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(height),
              gradient: LinearGradient(
                colors: [glass.accent, glass.accentSecondary],
              ),
              boxShadow: [
                BoxShadow(
                  color: glass.accent.withValues(alpha: 0.45),
                  blurRadius: 6,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Animated rounded filter pill with glass border, keyboard focus ring, semantics, and tactile press feedback.
class GlassFilterPill extends StatefulWidget {
  final Widget label;
  final bool selected;
  final VoidCallback onTap;

  const GlassFilterPill({
    required this.label,
    required this.selected,
    required this.onTap,
    super.key,
  });

  @override
  State<GlassFilterPill> createState() => _GlassFilterPillState();
}

class _GlassFilterPillState extends State<GlassFilterPill> {
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final glass = LinkSendGlassColors.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final duration = LinkSendMotion.effectiveDuration(context, LinkSendMotion.fast);
    final minHeight = checkPlatformIsDesktop() ? 32.0 : 48.0;

    return Semantics(
      button: true,
      selected: widget.selected,
      child: FocusableActionDetector(
        mouseCursor: SystemMouseCursors.click,
        onShowFocusHighlight: (focused) => setState(() => _focused = focused),
        actions: <Type, Action<Intent>>{
          ActivateIntent: CallbackAction<ActivateIntent>(
            onInvoke: (_) {
              widget.onTap();
              return null;
            },
          ),
          ButtonActivateIntent: CallbackAction<ButtonActivateIntent>(
            onInvoke: (_) {
              widget.onTap();
              return null;
            },
          ),
        },
        child: TactilePress(
          onTap: widget.onTap,
          scale: 0.95,
          child: ConstrainedBox(
            constraints: BoxConstraints(minHeight: minHeight),
            child: Center(
              widthFactor: 1.0,
              heightFactor: 1.0,
              child: AnimatedContainer(
                duration: duration,
                curve: LinkSendMotion.snappy,
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(999),
                  color: widget.selected
                      ? glass.accent.withValues(alpha: isDark ? 0.20 : 0.14)
                      : (isDark ? Colors.white.withValues(alpha: 0.05) : Colors.black.withValues(alpha: 0.04)),
                  border: Border.all(
                    color: _focused
                        ? theme.colorScheme.primary
                        : (widget.selected ? glass.accent.withValues(alpha: 0.65) : glass.borderColor),
                    width: _focused ? 2 : 1,
                  ),
                ),
                child: DefaultTextStyle(
                  style: (theme.textTheme.labelMedium ?? const TextStyle(fontSize: 12)).copyWith(
                    fontWeight: widget.selected ? FontWeight.w600 : FontWeight.w500,
                    color: widget.selected ? glass.accent : theme.colorScheme.onSurfaceVariant,
                  ),
                  child: Center(child: widget.label),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Crisp status dot with soft static emerald halo when online (zero idle ticker).
class OnlineStatusDot extends StatelessWidget {
  final bool online;
  final double size;
  final Color? borderColor;

  const OnlineStatusDot({
    required this.online,
    this.size = 10,
    this.borderColor,
    super.key,
  });

  @override
  Widget build(BuildContext context) {
    final glass = LinkSendGlassColors.of(context);
    final theme = Theme.of(context);
    final dotColor = online ? glass.onlineEmerald : theme.colorScheme.outline.withValues(alpha: 0.7);
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: dotColor,
        shape: BoxShape.circle,
        border: Border.all(
          color: borderColor ?? theme.colorScheme.surface,
          width: 2,
        ),
        boxShadow: online
            ? [
                BoxShadow(
                  color: glass.onlineEmerald.withValues(alpha: 0.55),
                  blurRadius: 6,
                ),
              ]
            : null,
      ),
    );
  }
}
