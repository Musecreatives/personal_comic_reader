import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';

import 'design_tokens.dart';
import 'motion.dart';

/// The logo mark: a hanko-red square stamped with 読 (the design system "Seal").
/// Tilted 4° from 48px up; smaller seals sit straight.
class BrandSeal extends StatelessWidget {
  const BrandSeal({super.key, this.size = 48});

  final double size;

  @override
  Widget build(BuildContext context) {
    final seal = Container(
      width: size,
      height: size,
      color: AppColors.seal,
      alignment: Alignment.center,
      child: Text('読',
          style: GoogleFonts.delaGothicOne(
              fontSize: size * 0.62, height: 1, color: AppColors.onSeal)),
    );
    return Semantics(
      label: 'Shaddai Reader',
      image: true,
      child: ExcludeSemantics(
        child: size >= 48 ? Transform.rotate(angle: -4 * math.pi / 180, child: seal) : seal,
      ),
    );
  }
}

/// An empty screen (the design system "Empty states"): a 2px-framed block on
/// screentone, 空 in hanko red, a heading, one line of help and [action].
class EmptyState extends StatelessWidget {
  const EmptyState({super.key, required this.title, required this.message, this.action});

  final String title;
  final String message;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420),
          child: DecoratedBox(
            decoration: BoxDecoration(
              border: Border.all(color: AppColors.text, width: 2),
            ),
            child: CustomPaint(
              painter: Screentone(AppColors.text.withValues(alpha: 0.12)),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(24, 28, 24, 24),
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                  ExcludeSemantics(
                    child: Text('空',
                        style: GoogleFonts.delaGothicOne(
                            fontSize: 64, height: 1, color: AppColors.sealText)),
                  ),
                  const SizedBox(height: 16),
                  Text(title, textAlign: TextAlign.center, style: AppText.heading(size: 18)),
                  const SizedBox(height: 6),
                  Text(message,
                      textAlign: TextAlign.center,
                      style: AppText.body(size: 13, color: AppColors.text60)),
                  if (action != null) ...[const SizedBox(height: 18), action!],
                ]),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 1.2px dots on an 8px grid (the design system "Screentone").
class Screentone extends CustomPainter {
  Screentone(this.color);

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final p = Paint()..color = color;
    for (var y = 4.0; y < size.height; y += 8) {
      for (var x = 4.0; x < size.width; x += 8) {
        canvas.drawCircle(Offset(x, y), 1.2, p);
      }
    }
  }

  @override
  bool shouldRepaint(Screentone old) => old.color != color;
}

/// Plays the logo once per launch over [child] (the design system "Logo motion"):
/// three panels ink in, right first, each naming the app in its script, then
/// close into one seal that presses 読 as "Shaddai Reader" lands. 2.4s, then
/// fades away. With reduced motion the finished logo stands still while the app
/// loads, and is gone as soon as it has.
class LaunchSplash extends StatefulWidget {
  const LaunchSplash({super.key, required this.child, this.hold = false, this.note});

  final Widget child;

  /// While the app is still loading: plays the logo and then stays on it.
  /// The next [LaunchSplash], without this, carries on from there.
  final bool hold;

  /// A line at the bottom, for when loading takes unusually long.
  final String? note;

  // The app subtree is rebuilt under a new key on every appearance change,
  // so progress lives here: a rebuilt splash resumes where the last one
  // stopped, and once it has finished it never shows again. Progress only
  // moves on drawn frames, so a slow first frame doesn't eat the animation
  // (a wall clock did, in debug builds and behind the system splash).
  static double _progress = 0;

  @visibleForTesting
  static void reset() => _progress = 0;

  /// Widget tests never report a drawn frame, so they stand in for it here;
  /// otherwise the animation wouldn't play in them at all.
  @visibleForTesting
  static Future<void>? firstFrame;

  @override
  State<LaunchSplash> createState() => _LaunchSplashState();
}

class _LaunchSplashState extends State<LaunchSplash> with SingleTickerProviderStateMixin {
  late final AnimationController _c =
      AnimationController(vsync: this, duration: const Duration(milliseconds: 2700));
  /// The logo is complete; the fade to the app begins here.
  static const _landed = 2400 / 2700;

  bool _show = true;
  bool _started = false;
  bool _fontsReady = true;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_show || _started) return;
    if (widget.hold && Motion.reduced(context)) {
      _started = true;
      _c.value = _landed;
      // Shown complete at once, so its fonts must be in first: on the web 読
      // was a missing-character box until then.
      _fontsReady = false;
      GoogleFonts.pendingFonts([GoogleFonts.delaGothicOne(), GoogleFonts.zenKakuGothicNew(fontWeight: FontWeight.w900)])
          .then<void>((_) {}, onError: (_) {})
          .whenComplete(() {
        if (mounted) setState(() => _fontsReady = true);
      });
      return;
    }
    if (LaunchSplash._progress >= 1 || Motion.reduced(context)) {
      LaunchSplash._progress = 1;
      _show = false;
      return;
    }
    _started = true;
    _c.value = LaunchSplash._progress;
    _c.addListener(() => LaunchSplash._progress = _c.value);
    // Start once the first frame is on screen: Android holds its own launch
    // screen until then, and the animation used to play out behind it.
    (LaunchSplash.firstFrame ?? WidgetsBinding.instance.waitUntilFirstFrameRasterized).then((_) {
      if (!mounted) return;
      if (widget.hold) {
        _c.animateTo(_landed);
        return;
      }
      _c.forward().whenComplete(() {
        if (mounted) setState(() => _show = false);
      });
    });
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  // Eased 0..1 progress between [a] and [b] milliseconds on the 2.7s clock.
  double _at(double a, double b) =>
      Curves.easeOutCubic.transform(((_c.value * 2700 - a) / (b - a)).clamp(0.0, 1.0));

  @override
  Widget build(BuildContext context) {
    if (!_show) return widget.child;
    return Stack(children: [
      widget.child,
      Positioned.fill(
        child: AnimatedBuilder(
          animation: _c,
          builder: (context, _) => Opacity(
            opacity: 1 - _at(2400, 2700),
            // A Material surface: the splash sits above every page, and text
            // without one is drawn with the debug yellow underline.
            child: Material(
              color: AppColors.page,
              child: !_fontsReady
                  ? null
                  : Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                      _mark(),
                      const SizedBox(height: 30),
                      SizedBox(height: 46, child: _wordmark()),
                    ]),
            ),
          ),
        ),
      ),
      if (widget.note case final note?)
        Positioned(
          left: 24,
          right: 24,
          bottom: 48,
          child: SafeArea(
            child: Material(
              type: MaterialType.transparency,
              child: Semantics(
                liveRegion: true,
                child: Text(note,
                    textAlign: TextAlign.center,
                    style: AppText.body(size: 14, color: AppColors.text60)),
              ),
            ),
          ),
        ),
    ]);
  }

  Widget _mark() {
    const s = 136.0;
    final ink = AppColors.text;
    final closed = _at(720, 1020); // gutters close into one seal
    final press = _at(1020, 1400); // 読 presses in
    Widget panel(double from, Widget child) => Opacity(
          opacity: _at(from, from + 240) * (1 - closed),
          child: child,
        );
    Widget outlined(String g, TextStyle style, double size) => Container(
          decoration: BoxDecoration(border: Border.all(color: ink, width: 3)),
          alignment: Alignment.center,
          child: Text(g, style: style.copyWith(fontSize: size, height: 1, color: ink)),
        );
    return Transform.rotate(
      angle: -4 * math.pi / 180 * closed,
      child: SizedBox(
        width: s,
        height: s,
        child: Stack(children: [
          // Right panel: the seal's first half, 読 in Japanese.
          Positioned(
            left: s * 0.52, right: 0, top: 0, bottom: 0,
            child: panel(0, Container(
              color: AppColors.seal,
              alignment: Alignment.center,
              child: Text('読',
                  style: GoogleFonts.delaGothicOne(fontSize: s * 0.3, color: AppColors.onSeal)),
            )),
          ),
          Positioned(
            left: 0, top: 0, width: s * 0.48, height: s * 0.48,
            child: panel(240, outlined('읽', GoogleFonts.blackHanSans(), s * 0.24)),
          ),
          Positioned(
            left: 0, bottom: 0, width: s * 0.48, height: s * 0.48,
            child: panel(480, outlined('读', GoogleFonts.maShanZheng(), s * 0.28)),
          ),
          // The closed seal, pressing 読 (scale 1.7 to 1, a 12° turn). Clipped
          // to the seal: at 1.7x the glyph is wider than the block and spilled
          // past its edges, where a stamp never prints.
          Opacity(
            opacity: closed,
            child: Container(
              clipBehavior: Clip.hardEdge,
              decoration: BoxDecoration(color: AppColors.seal),
              alignment: Alignment.center,
              child: Opacity(
                opacity: press,
                child: Transform.rotate(
                  angle: -12 * math.pi / 180 * (1 - press),
                  child: Transform.scale(
                    scale: 1.7 - 0.7 * press,
                    child: Text('読',
                        style: GoogleFonts.delaGothicOne(
                            fontSize: s * 0.62, height: 1, color: AppColors.onSeal)),
                  ),
                ),
              ),
            ),
          ),
        ]),
      ),
    );
  }

  Widget _wordmark() {
    final ms = _c.value * 2700;
    final (text, style) = ms < 240
        ? ('シャダイ リーダー', GoogleFonts.delaGothicOne(fontSize: 29))
        : ms < 480
            ? ('샤다이 리더', GoogleFonts.blackHanSans(fontSize: 35))
            : ms < 1400
                ? ('沙代阅读', GoogleFonts.maShanZheng(fontSize: 40))
                : ('Shaddai Reader',
                    GoogleFonts.zenKakuGothicNew(
                        fontSize: 34, fontWeight: FontWeight.w900, letterSpacing: -1.2));
    return Center(
      child: AnimatedSwitcher(
        duration: const Duration(milliseconds: 160),
        child: Text(text, key: ValueKey(text), style: style.copyWith(color: AppColors.text)),
      ),
    );
  }
}
