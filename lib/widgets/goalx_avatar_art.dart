import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

/// Decorative intent is supplied by the caller, never inferred from copy.
enum GoalXAvatarMood {
  inviting,
  attentive,
  accountSelection,
  searching,
  resting,
  pleased
}

/// Bundled character art. Two brief acting cycles settle into a resting frame.
/// No network, interaction, finance state or accessibility meaning lives here.
class GoalXAvatarArt extends StatefulWidget {
  const GoalXAvatarArt({
    super.key,
    required this.mood,
    this.size = const Size(144, 96),
    this.animate = false,
    this.painterKey = const ValueKey('goalx-avatar-art'),
  });

  final GoalXAvatarMood mood;
  final Size size;
  final bool animate;
  final Key painterKey;

  @override
  State<GoalXAvatarArt> createState() => _GoalXAvatarArtState();
}

class _GoalXAvatarArtState extends State<GoalXAvatarArt>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  late final AnimationController _controller;
  final _scrollPositions = <ScrollPosition>{};
  Animation<double>? _routeAnimation;
  ImageStream? _stream;
  late final ImageStreamListener _listener;
  ImageInfo? _image;
  bool _visible = false;
  bool _scheduled = false;
  bool _foreground = true;
  bool _motionConsumed = false;
  bool _loadedAtlas = false;
  bool _pendingAtlas = false;
  String? _resolvedAsset;

  // Asset layout is kept alongside the reviewed character asset manifest.
  static const _columns = 4;
  static const _rows = 4;
  static const _frames = 16;
  static const _cycles = 2;
  static const _frameDuration = Duration(milliseconds: 100);

  String get _atlasAsset => widget.mood == GoalXAvatarMood.pleased ||
          widget.mood == GoalXAvatarMood.accountSelection ||
          widget.mood == GoalXAvatarMood.inviting
      ? 'assets/images/goalx_avatar_friendly_v1.webp'
      : 'assets/images/goalx_avatar_neutral_v1.webp';

  String get _stillAsset => switch (widget.mood) {
        GoalXAvatarMood.inviting ||
        GoalXAvatarMood.accountSelection =>
          'assets/images/goalx_avatar_friendly_still_v1.webp',
        GoalXAvatarMood.attentive ||
        GoalXAvatarMood.searching =>
          'assets/images/goalx_avatar_neutral_still_v1.webp',
        GoalXAvatarMood.resting =>
          'assets/images/goalx_avatar_archive_still_v1.webp',
        GoalXAvatarMood.pleased =>
          'assets/images/goalx_avatar_completion_still_v1.webp',
      };

  bool get _wantAtlas =>
      widget.animate &&
      !_reduced &&
      _visible &&
      _foreground &&
      (ModalRoute.of(context)?.isCurrent ?? true) &&
      TickerMode.valuesOf(context).enabled &&
      _controller.value < 1;

  List<int> get _sequence => switch (widget.mood) {
        GoalXAvatarMood.accountSelection => const [
            2,
            2,
            3,
            3,
            4,
            4,
            5,
            5,
            4,
            4,
            3,
            3,
            4,
            4,
            5,
            5
          ],
        GoalXAvatarMood.inviting => const [
            4,
            4,
            5,
            5,
            6,
            6,
            7,
            7,
            6,
            6,
            5,
            5,
            4,
            4,
            5,
            5
          ],
        GoalXAvatarMood.attentive => const [
            2,
            2,
            2,
            3,
            3,
            3,
            2,
            2,
            1,
            1,
            1,
            2,
            2,
            2,
            2,
            2
          ],
        GoalXAvatarMood.searching => const [
            1,
            1,
            2,
            2,
            3,
            3,
            3,
            2,
            2,
            1,
            1,
            1,
            2,
            2,
            2,
            2
          ],
        GoalXAvatarMood.resting => const [
            14,
            14,
            14,
            15,
            15,
            15,
            14,
            14,
            14,
            14,
            14,
            15,
            15,
            14,
            14,
            14
          ],
        GoalXAvatarMood.pleased => const [
            7,
            7,
            8,
            8,
            9,
            9,
            10,
            10,
            11,
            11,
            10,
            10,
            9,
            9,
            8,
            8
          ],
      };

  int get _restingFrame => switch (widget.mood) {
        GoalXAvatarMood.inviting || GoalXAvatarMood.accountSelection => 5,
        GoalXAvatarMood.attentive || GoalXAvatarMood.searching => 2,
        GoalXAvatarMood.resting => 14,
        GoalXAvatarMood.pleased => 11,
      };

  @override
  void initState() {
    super.initState();
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    _foreground = lifecycle == null || lifecycle == AppLifecycleState.resumed;
    _controller = AnimationController(
      vsync: this,
      duration: _frameDuration * (_frames * _cycles),
    );
    _listener = ImageStreamListener((info, synchronousCall) {
      if (!mounted) {
        info.dispose();
        return;
      }
      final previous = _image;
      setState(() {
        _image = info;
        _loadedAtlas = _pendingAtlas;
      });
      previous?.dispose();
      _sync();
    }, onError: (Object error, StackTrace? stack) {
      // Decoration never blocks the existing state text or action.
      _controller.stop();
      // Keep the aligned still if an optional acting atlas fails to load.
    });
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _resolveImage();
    final positions = <ScrollPosition>{};
    context.visitAncestorElements((element) {
      if (element is StatefulElement && element.state is ScrollableState) {
        positions.add((element.state as ScrollableState).position);
      }
      return true;
    });
    for (final position in _scrollPositions.difference(positions)) {
      position.removeListener(_scheduleVisibilityCheck);
    }
    for (final position in positions.difference(_scrollPositions)) {
      position.addListener(_scheduleVisibilityCheck);
    }
    _scrollPositions
      ..clear()
      ..addAll(positions);
    final animation = ModalRoute.of(context)?.animation;
    if (animation != _routeAnimation) {
      _routeAnimation?.removeListener(_scheduleVisibilityCheck);
      _routeAnimation = animation;
      animation?.addListener(_scheduleVisibilityCheck);
    }
    _sync();
    _scheduleVisibilityCheck();
  }

  void _resolveImage() {
    final atlas = _loadedAtlas || _wantAtlas;
    final asset = atlas ? _atlasAsset : _stillAsset;
    if (_resolvedAsset == asset) return;
    _stream?.removeListener(_listener);
    _resolvedAsset = asset;
    _pendingAtlas = atlas;
    final stream =
        AssetImage(asset).resolve(createLocalImageConfiguration(context));
    _stream = stream;
    stream.addListener(_listener);
  }

  @override
  void didUpdateWidget(covariant GoalXAvatarArt oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.mood != widget.mood) {
      _stream?.removeListener(_listener);
      _stream = null;
      _resolvedAsset = null;
      _image?.dispose();
      _image = null;
      _loadedAtlas = false;
      _motionConsumed = false;
      _controller.reset();
      _resolveImage();
    } else if (!oldWidget.animate && widget.animate && !_motionConsumed) {
      _controller.reset();
    }
    _sync();
    _scheduleVisibilityCheck();
  }

  bool get _reduced {
    final features =
        WidgetsBinding.instance.platformDispatcher.accessibilityFeatures;
    return (MediaQuery.maybeDisableAnimationsOf(context) ?? false) ||
        features.disableAnimations ||
        features.reduceMotion;
  }

  void _sync() {
    _resolveImage();
    if (!widget.animate || _reduced) {
      if (_reduced) _motionConsumed = true;
      _controller.stop();
      _controller.value = 1;
    } else if (!_loadedAtlas ||
        !_visible ||
        !_foreground ||
        !(ModalRoute.of(context)?.isCurrent ?? true) ||
        !TickerMode.valuesOf(context).enabled) {
      _controller.stop();
    } else if (_controller.value < 1 && !_controller.isAnimating) {
      _motionConsumed = true;
      _controller.forward();
    }
  }

  @override
  void didChangeAccessibilityFeatures() {
    if (mounted) _sync();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = state == AppLifecycleState.resumed;
    if (mounted) _sync();
  }

  void _scheduleVisibilityCheck() {
    if (_scheduled) return;
    _scheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scheduled = false;
      if (!mounted) return;
      _visible = _isInViewport();
      _sync();
    });
  }

  Rect _bounds(RenderBox box) => MatrixUtils.transformRect(
      box.getTransformTo(null), Offset.zero & box.size);

  bool _isInViewport() {
    final box = context.findRenderObject();
    if (box is! RenderBox ||
        !box.attached ||
        !box.hasSize ||
        box.size.isEmpty) {
      return false;
    }
    final media = MediaQuery.of(context);
    var viewport = Rect.fromLTWH(
        0,
        0,
        media.size.width,
        (media.size.height - media.viewInsets.bottom)
            .clamp(0.0, double.infinity));
    final art = _bounds(box);
    var visible = art.overlaps(viewport);
    context.visitAncestorElements((element) {
      if (!visible) return false;
      final widget = element.widget;
      if ((widget is Offstage && widget.offstage) ||
          (widget is SliverOffstage && widget.offstage)) {
        visible = false;
        return false;
      }
      final render =
          element is RenderObjectElement ? element.renderObject : null;
      if (render is RenderAbstractViewport && render is RenderBox) {
        final viewportBox = render as RenderBox;
        if (viewportBox.hasSize) {
          viewport = viewport.intersect(_bounds(viewportBox));
          visible = art.overlaps(viewport);
        }
      }
      return visible;
    });
    return visible;
  }

  @override
  Widget build(BuildContext context) {
    _scheduleVisibilityCheck();
    return ExcludeSemantics(
      child: IgnorePointer(
        child: RepaintBoundary(
          child: SizedBox.fromSize(
            size: widget.size,
            child: CustomPaint(
              key: widget.painterKey,
              painter: GoalXAvatarPainter(
                image: _image?.image,
                animation: _controller,
                columns: _loadedAtlas ? _columns : 1,
                rows: _loadedAtlas ? _rows : 1,
                frameSequence: _loadedAtlas ? _sequence : const [0],
                cycles: _cycles,
                restingFrame: _loadedAtlas ? _restingFrame : 0,
              ),
            ),
          ),
        ),
      ),
    );
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    for (final position in _scrollPositions) {
      position.removeListener(_scheduleVisibilityCheck);
    }
    _routeAnimation?.removeListener(_scheduleVisibilityCheck);
    _stream?.removeListener(_listener);
    _image?.dispose();
    _controller.dispose();
    super.dispose();
  }
}

class GoalXAvatarPainter extends CustomPainter {
  GoalXAvatarPainter(
      {required this.image,
      required this.animation,
      required this.columns,
      required this.rows,
      required this.frameSequence,
      required this.cycles,
      required this.restingFrame})
      : super(repaint: animation);

  final ui.Image? image;
  final Animation<double> animation;
  final int columns;
  final int rows;
  final List<int> frameSequence;
  final int cycles;
  final int restingFrame;

  int get frame => animation.value >= 1
      ? restingFrame
      : frameSequence[
          (animation.value * frameSequence.length * cycles).floor() %
              frameSequence.length];

  @override
  void paint(Canvas canvas, Size size) {
    final image = this.image;
    if (image == null) return;
    final width = image.width / columns, height = image.height / rows;
    final source = Rect.fromLTWH(
        (frame % columns) * width, (frame ~/ columns) * height, width, height);
    final fit = applyBoxFit(BoxFit.contain, Size(width, height), size);
    final target =
        Alignment.center.inscribe(fit.destination, Offset.zero & size);
    canvas.drawImageRect(
        image, source, target, Paint()..filterQuality = FilterQuality.medium);
  }

  @override
  bool shouldRepaint(covariant GoalXAvatarPainter old) =>
      image != old.image ||
      animation != old.animation ||
      columns != old.columns ||
      rows != old.rows ||
      frameSequence != old.frameSequence ||
      cycles != old.cycles ||
      restingFrame != old.restingFrame;
}
