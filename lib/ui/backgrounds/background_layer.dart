import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import 'background_store.dart';

/// Picks which background a page shows, e.g. `(store) => store.home`.
typedef BackgroundResolver = BackgroundSpec Function(BackgroundStore store);

/// Paints the background chosen by [resolve] behind [child] (normally a
/// Scaffold) and rebuilds whenever the [BackgroundStore] changes.
class BackgroundScope extends StatelessWidget {
  const BackgroundScope({super.key, required this.resolve, required this.child});

  final BackgroundResolver resolve;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final store = BackgroundStore.of(context);
    return ListenableBuilder(
      listenable: store,
      builder: (context, child) =>
          BackgroundLayer(spec: resolve(store), child: child!),
      child: child,
    );
  }
}

/// Paints [spec] behind [child].
///
/// When a custom background is set, the theme below is adjusted so a
/// Scaffold is transparent and app bars / navigation bars become
/// semi-transparent surfaces that stay readable in light and dark mode.
/// The widget tree shape never changes between "none" and a custom
/// background, so the child keeps its state when the user switches.
class BackgroundLayer extends StatelessWidget {
  const BackgroundLayer({super.key, required this.spec, required this.child});

  final BackgroundSpec spec;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final base = Theme.of(context);
    final custom = !spec.isNone;
    return Theme(
      data: custom ? backgroundOverlayTheme(base) : base,
      child: Stack(
        fit: StackFit.expand,
        children: [
          Positioned.fill(
            child: custom ? BackgroundFill(spec: spec) : const SizedBox.shrink(),
          ),
          child,
        ],
      ),
    );
  }
}

/// Theme used on top of a custom background.
ThemeData backgroundOverlayTheme(ThemeData base) {
  final scheme = base.colorScheme;
  return base.copyWith(
    scaffoldBackgroundColor: Colors.transparent,
    appBarTheme: base.appBarTheme.copyWith(
      backgroundColor: scheme.surface.withValues(alpha: 0.72),
      surfaceTintColor: Colors.transparent,
      scrolledUnderElevation: 0,
    ),
    navigationBarTheme: base.navigationBarTheme.copyWith(
      backgroundColor: scheme.surfaceContainer.withValues(alpha: 0.88),
      surfaceTintColor: Colors.transparent,
    ),
  );
}

/// Just the painted background (color, gradient or photo plus the
/// readability overlay), sized to its parent. Also used for previews.
class BackgroundFill extends StatelessWidget {
  const BackgroundFill({super.key, required this.spec});

  final BackgroundSpec spec;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final surface = ColoredBox(color: scheme.surface);

    final Widget paint;
    switch (spec.kind) {
      case BackgroundKind.none:
        return surface;
      case BackgroundKind.color:
        paint = ColoredBox(color: Color(spec.colors.first));
      case BackgroundKind.gradient:
        paint = DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [Color(spec.colors[0]), Color(spec.colors[1])],
            ),
          ),
        );
      case BackgroundKind.photo:
        paint = _PhotoFill(spec: spec, fallback: surface);
    }

    return Stack(
      fit: StackFit.expand,
      children: [
        paint,
        if (spec.dim > 0)
          ColoredBox(color: scheme.surface.withValues(alpha: spec.dim)),
      ],
    );
  }
}

class _PhotoFill extends StatelessWidget {
  const _PhotoFill({required this.spec, required this.fallback});

  final BackgroundSpec spec;
  final Widget fallback;

  @override
  Widget build(BuildContext context) {
    final name = spec.photo;
    if (name == null) return fallback;
    final file = BackgroundStore.of(context).photoFile(name);
    final mq = MediaQuery.of(context);
    final dpr = mq.devicePixelRatio;
    final screenLongest = math.max(1.0, mq.size.longestSide);

    return LayoutBuilder(
      builder: (context, constraints) {
        // Decode at roughly the displayed size (previews stay small), in
        // 256px steps so small layout changes don't trigger a re-decode.
        final w = constraints.hasBoundedWidth ? constraints.maxWidth : 0.0;
        final h = constraints.hasBoundedHeight ? constraints.maxHeight : 0.0;
        var longest = math.max(w, h);
        if (longest <= 0) longest = screenLongest;
        final px = (longest * dpr).clamp(64.0, 2048.0);
        final cacheWidth = ((px / 256).ceil() * 256).clamp(256, 2048).toInt();

        Widget image = Image.file(
          file,
          fit: BoxFit.cover,
          width: double.infinity,
          height: double.infinity,
          cacheWidth: cacheWidth,
          gaplessPlayback: true,
          errorBuilder: (context, error, stackTrace) => fallback,
        );

        if (spec.blur > 0) {
          // Scale blur so small previews look like the full-screen result.
          final sigma = spec.blur * (longest / screenLongest).clamp(0.05, 1.0);
          image = ClipRect(
            child: ImageFiltered(
              imageFilter: ui.ImageFilter.blur(
                sigmaX: sigma,
                sigmaY: sigma,
                tileMode: ui.TileMode.clamp,
              ),
              child: image,
            ),
          );
        }
        return image;
      },
    );
  }
}
