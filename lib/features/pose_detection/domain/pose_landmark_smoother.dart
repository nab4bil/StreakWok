import 'dart:math' as math;
import 'dart:ui' show Size;

import 'mediapipe_pose_detector.dart';

/// Temporally stabilizes pose landmarks using a velocity-adaptive EMA filter,
/// a micro-jitter deadzone, and brief occlusion grace holds.
class PoseLandmarkSmoother {
  PoseLandmarkSmoother({
    this.minAlpha = 0.18,
    this.maxAlpha = 0.78,
    this.deadzoneNorm = 0.0022,
    this.highSpeedNorm = 0.04,
    this.trackVisibilityThreshold = 0.25,
    this.maxStaleFrames = 2,
    this.staleVisibilityDecay = 0.78,
  });

  final double minAlpha;
  final double maxAlpha;
  final double deadzoneNorm;
  final double highSpeedNorm;
  final double trackVisibilityThreshold;
  final int maxStaleFrames;
  final double staleVisibilityDecay;

  final Map<int, _SmoothedJoint> _joints = {};
  Size _lastImageSize = Size.zero;

  /// Clears all retained landmark state (e.g., on camera switch or exercise reset).
  void reset() {
    _joints.clear();
    _lastImageSize = Size.zero;
  }

  /// Smooths [result] in the coordinate space of [imageSize].
  PoseLandmarkResult smooth(
    PoseLandmarkResult result, {
    required Size imageSize,
  }) {
    if (_didImageSizeChange(imageSize)) {
      _joints.clear();
    }
    _lastImageSize = imageSize;

    if (result.landmarks.isEmpty) {
      _joints.clear();
      return PoseLandmarkResult(
        landmarks: const [],
        confidenceScore: result.confidenceScore,
        detectedPersonCount: result.detectedPersonCount,
        subjectChanged: result.subjectChanged,
        timestamp: result.timestamp,
      );
    }

    final refDiag = _referenceDiagonal(result.landmarks, imageSize);
    final seenIds = <int>{};
    final output = <LandmarkPoint>[];

    for (final raw in result.landmarks) {
      seenIds.add(raw.id);
      final prev = _joints[raw.id];

      if (raw.visibility >= trackVisibilityThreshold) {
        if (prev == null) {
          final init = _SmoothedJoint(
            x: raw.x,
            y: raw.y,
            z: raw.z,
            visibility: raw.visibility,
            staleFrames: 0,
          );
          _joints[raw.id] = init;
          output.add(init.toPoint(raw.id));
          continue;
        }

        final dx = raw.x - prev.x;
        final dy = raw.y - prev.y;
        final dist = math.sqrt(dx * dx + dy * dy);
        final normDist = dist / refDiag;

        if (normDist <= deadzoneNorm) {
          final nextVis = prev.visibility + 0.35 * (raw.visibility - prev.visibility);
          final held = _SmoothedJoint(
            x: prev.x,
            y: prev.y,
            z: prev.z,
            visibility: nextVis,
            staleFrames: 0,
          );
          _joints[raw.id] = held;
          output.add(held.toPoint(raw.id));
        } else {
          final span = math.max(highSpeedNorm - deadzoneNorm, 1e-6);
          final t = ((normDist - deadzoneNorm) / span).clamp(0.0, 1.0);
          final alpha = minAlpha + (maxAlpha - minAlpha) * t;
          final visAlpha = math.max(alpha, 0.5);

          final smoothed = _SmoothedJoint(
            x: prev.x + alpha * dx,
            y: prev.y + alpha * dy,
            z: prev.z + alpha * (raw.z - prev.z),
            visibility: prev.visibility + visAlpha * (raw.visibility - prev.visibility),
            staleFrames: 0,
          );
          _joints[raw.id] = smoothed;
          output.add(smoothed.toPoint(raw.id));
        }
      } else if (prev != null && prev.staleFrames < maxStaleFrames) {
        final nextStale = prev.staleFrames + 1;
        final decayedVis = math.max(
          raw.visibility,
          prev.visibility * staleVisibilityDecay,
        );
        final held = _SmoothedJoint(
          x: prev.x,
          y: prev.y,
          z: prev.z,
          visibility: decayedVis,
          staleFrames: nextStale,
        );
        _joints[raw.id] = held;
        output.add(held.toPoint(raw.id));
      } else {
        _joints.remove(raw.id);
        output.add(raw);
      }
    }

    // Also briefly retain previously visible joints absent from this frame's array.
    final missingIds = _joints.keys.where((id) => !seenIds.contains(id)).toList();
    for (final id in missingIds) {
      final prev = _joints[id]!;
      if (prev.staleFrames < maxStaleFrames) {
        final held = _SmoothedJoint(
          x: prev.x,
          y: prev.y,
          z: prev.z,
          visibility: prev.visibility * staleVisibilityDecay,
          staleFrames: prev.staleFrames + 1,
        );
        _joints[id] = held;
        output.add(held.toPoint(id));
      } else {
        _joints.remove(id);
      }
    }

    return PoseLandmarkResult(
      landmarks: output,
      confidenceScore: result.confidenceScore,
      detectedPersonCount: result.detectedPersonCount,
      subjectChanged: result.subjectChanged,
      timestamp: result.timestamp,
    );
  }

  bool _didImageSizeChange(Size nextSize) {
    if (_lastImageSize == Size.zero || nextSize == Size.zero) {
      return false;
    }
    return (_lastImageSize.width - nextSize.width).abs() > 0.5 ||
        (_lastImageSize.height - nextSize.height).abs() > 0.5;
  }

  double _referenceDiagonal(List<LandmarkPoint> landmarks, Size imageSize) {
    if (imageSize.width > 1.0 && imageSize.height > 1.0) {
      return math.sqrt(
        imageSize.width * imageSize.width + imageSize.height * imageSize.height,
      );
    }

    double minX = landmarks.first.x;
    double maxX = landmarks.first.x;
    double minY = landmarks.first.y;
    double maxY = landmarks.first.y;
    for (final pt in landmarks) {
      if (pt.x < minX) minX = pt.x;
      if (pt.x > maxX) maxX = pt.x;
      if (pt.y < minY) minY = pt.y;
      if (pt.y > maxY) maxY = pt.y;
    }
    final dx = maxX - minX;
    final dy = maxY - minY;
    final span = math.sqrt(dx * dx + dy * dy);
    return span > 1.0 ? span : 800.0;
  }
}

class _SmoothedJoint {
  const _SmoothedJoint({
    required this.x,
    required this.y,
    required this.z,
    required this.visibility,
    required this.staleFrames,
  });

  final double x;
  final double y;
  final double z;
  final double visibility;
  final int staleFrames;

  LandmarkPoint toPoint(int id) {
    return LandmarkPoint(
      id: id,
      x: x,
      y: y,
      z: z,
      visibility: visibility,
    );
  }
}
