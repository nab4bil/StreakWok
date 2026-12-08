import 'package:flutter/material.dart';
import '../domain/mediapipe_pose_detector.dart';

/// Draws detected BlazePose skeletal connections and joints over the camera preview.
/// Supports optional frame-to-frame interpolation via [previousLandmarks] + [progress].
class LivePoseSkeletonPainter extends CustomPainter {
  final List<LandmarkPoint> landmarks;
  final List<LandmarkPoint> previousLandmarks;
  final Animation<double>? progress;
  final Size imageSize;
  final bool mirrorHorizontally;
  final Color lineColor;
  final double minVisibility;

  const LivePoseSkeletonPainter({
    required this.landmarks,
    required this.imageSize,
    this.previousLandmarks = const [],
    this.progress,
    this.mirrorHorizontally = true,
    this.lineColor = const Color(0xFF00D09E),
    this.minVisibility = 0.30,
  }) : super(repaint: progress);

  /// Linearly interpolates between [from] and [to] at [t] in `0..1`.
  static List<LandmarkPoint> interpolateLandmarks(
    List<LandmarkPoint> from,
    List<LandmarkPoint> to,
    double t,
  ) {
    if (to.isEmpty) return const [];
    final clampedT = t.clamp(0.0, 1.0);
    if (from.isEmpty || clampedT >= 1.0) {
      return to;
    }

    final fromById = <int, LandmarkPoint>{
      for (final p in from) p.id: p,
    };

    return [
      for (final target in to)
        if (fromById[target.id] case final prev?)
          LandmarkPoint(
            id: target.id,
            x: prev.x + (target.x - prev.x) * clampedT,
            y: prev.y + (target.y - prev.y) * clampedT,
            z: prev.z + (target.z - prev.z) * clampedT,
            visibility: prev.visibility +
                (target.visibility - prev.visibility) * clampedT,
          )
        else
          target,
    ];
  }

  static const List<(int, int)> _boneConnections = [
    // Torso
    (11, 12),
    (11, 23),
    (12, 24),
    (23, 24),
    // Left Arm
    (11, 13),
    (13, 15),
    // Right Arm
    (12, 14),
    (14, 16),
    // Left Leg
    (23, 25),
    (25, 27),
    // Right Leg
    (24, 26),
    (26, 28),
  ];

  static const Set<int> _bodyJointIds = {
    0, // nose
    11, 12, 13, 14, 15, 16,
    23, 24, 25, 26, 27, 28,
  };

  @override
  void paint(Canvas canvas, Size size) {
    if (landmarks.isEmpty || imageSize.width <= 0 || imageSize.height <= 0) {
      return;
    }

    final activeLandmarks = interpolateLandmarks(
      previousLandmarks,
      landmarks,
      progress?.value ?? 1.0,
    );

    final byId = <int, LandmarkPoint>{
      for (final p in activeLandmarks)
        if (p.visibility >= minVisibility) p.id: p,
    };

    for (final (startId, endId) in _boneConnections) {
      final a = byId[startId];
      final b = byId[endId];
      if (a == null || b == null) continue;
      final conf = a.visibility < b.visibility ? a.visibility : b.visibility;
      final boneAlpha = ((conf - minVisibility) / (0.75 - minVisibility))
          .clamp(0.45, 0.92);
      final linePaint = Paint()
        ..color = lineColor.withValues(alpha: boneAlpha)
        ..strokeWidth = 3.2
        ..strokeCap = StrokeCap.round
        ..style = PaintingStyle.stroke;
      canvas.drawLine(_project(a, size), _project(b, size), linePaint);
    }

    for (final id in _bodyJointIds) {
      final p = byId[id];
      if (p == null) continue;
      final jointAlpha = ((p.visibility - minVisibility) / (0.75 - minVisibility))
          .clamp(0.50, 1.0);
      final borderPaint = Paint()
        ..color = Colors.white.withValues(alpha: jointAlpha)
        ..style = PaintingStyle.fill;
      final jointPaint = Paint()
        ..color = lineColor.withValues(alpha: jointAlpha)
        ..style = PaintingStyle.fill;
      final offset = _project(p, size);
      canvas.drawCircle(offset, 5.5, borderPaint);
      canvas.drawCircle(offset, 3.8, jointPaint);
    }
  }

  Offset _project(LandmarkPoint p, Size canvasSize) {
    final nx = (p.x / imageSize.width).clamp(0.0, 1.0);
    final ny = (p.y / imageSize.height).clamp(0.0, 1.0);
    final dx = mirrorHorizontally
        ? (1.0 - nx) * canvasSize.width
        : nx * canvasSize.width;
    final dy = ny * canvasSize.height;
    return Offset(dx, dy);
  }

  @override
  bool shouldRepaint(covariant LivePoseSkeletonPainter oldDelegate) {
    return oldDelegate.landmarks != landmarks ||
        oldDelegate.previousLandmarks != previousLandmarks ||
        oldDelegate.progress != progress ||
        oldDelegate.imageSize != imageSize ||
        oldDelegate.mirrorHorizontally != mirrorHorizontally ||
        oldDelegate.lineColor != lineColor ||
        oldDelegate.minVisibility != minVisibility;
  }
}
