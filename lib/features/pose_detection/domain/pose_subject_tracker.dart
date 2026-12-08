import 'dart:math' as math;
import 'dart:ui' show Offset;

import 'mediapipe_pose_detector.dart';

class TrackedPoseSelection {
  const TrackedPoseSelection({
    required this.landmarks,
    required this.confidenceScore,
    required this.detectedPersonCount,
    this.subjectChanged = false,
  });

  final List<LandmarkPoint> landmarks;
  final double confidenceScore;
  final int detectedPersonCount;
  final bool subjectChanged;
}

/// Locks pose selection onto a single primary user when multiple people enter
/// the camera frame so background passers-by do not hijack skeletal tracking.
class PoseSubjectTracker {
  PoseSubjectTracker({
    this.maxMissFramesBeforeUnlock = 5,
    this.maxNormalizedJump = 0.28,
  });

  final int maxMissFramesBeforeUnlock;
  final double maxNormalizedJump;

  Offset? _lockedCenter;
  double? _lockedScale;
  int _missFrames = 0;

  void reset() {
    _lockedCenter = null;
    _lockedScale = null;
    _missFrames = 0;
  }

  /// Selects the most consistent primary person from [poses].
  TrackedPoseSelection selectPrimary(List<List<LandmarkPoint>> poses) {
    if (poses.isEmpty) {
      _missFrames++;
      if (_missFrames > maxMissFramesBeforeUnlock) {
        reset();
      }
      return const TrackedPoseSelection(
        landmarks: [],
        confidenceScore: 0.0,
        detectedPersonCount: 0,
      );
    }

    final summaries = [
      for (final pts in poses)
        if (pts.isNotEmpty) _summarize(pts),
    ];
    if (summaries.isEmpty) {
      return const TrackedPoseSelection(
        landmarks: [],
        confidenceScore: 0.0,
        detectedPersonCount: 0,
      );
    }

    _missFrames = 0;

    if (_lockedCenter == null) {
      final best = _pickLargestClearPose(summaries);
      _lockOnto(best);
      return TrackedPoseSelection(
        landmarks: best.landmarks,
        confidenceScore: best.avgConfidence,
        detectedPersonCount: summaries.length,
        subjectChanged: false,
      );
    }

    _PoseSummary? bestMatch;
    double bestScore = double.infinity;
    final refSpan = math.max(_lockedScale ?? 80.0, 40.0);

    for (final candidate in summaries) {
      final centerDist = (candidate.center - _lockedCenter!).distance;
      final normDist = centerDist / refSpan;
      final scaleRatio = candidate.scale / refSpan;
      final scalePenalty = (scaleRatio - 1.0).abs();

      // Penalize low confidence candidates slightly while heavily favoring spatial continuity.
      final score = normDist + (scalePenalty * 0.45) - (candidate.avgConfidence * 0.12);
      if (score < bestScore) {
        bestScore = score;
        bestMatch = candidate;
      }
    }

    final chosen = bestMatch!;
    final distRatio = (chosen.center - _lockedCenter!).distance / math.max(refSpan, 120.0);
    final sizeJumped =
        chosen.scale < refSpan * 0.42 || chosen.scale > refSpan * 2.2;
    final switched =
        distRatio > (maxNormalizedJump * 4.5) || (summaries.length > 1 && sizeJumped && distRatio > 0.65);

    _lockOnto(chosen);

    return TrackedPoseSelection(
      landmarks: chosen.landmarks,
      confidenceScore: chosen.avgConfidence,
      detectedPersonCount: summaries.length,
      subjectChanged: switched,
    );
  }

  void _lockOnto(_PoseSummary s) {
    if (_lockedCenter == null) {
      _lockedCenter = s.center;
      _lockedScale = s.scale;
    } else {
      // Smooth lock anchor gently so walking/squatting updates naturally without snapping.
      _lockedCenter = Offset(
        _lockedCenter!.dx * 0.6 + s.center.dx * 0.4,
        _lockedCenter!.dy * 0.6 + s.center.dy * 0.4,
      );
      _lockedScale = (_lockedScale! * 0.65) + (s.scale * 0.35);
    }
  }

  _PoseSummary _pickLargestClearPose(List<_PoseSummary> candidates) {
    var best = candidates.first;
    var bestRank = best.scale * (0.4 + best.avgConfidence);
    for (final c in candidates.skip(1)) {
      final rank = c.scale * (0.4 + c.avgConfidence);
      if (rank > bestRank) {
        bestRank = rank;
        best = c;
      }
    }
    return best;
  }

  _PoseSummary _summarize(List<LandmarkPoint> pts) {
    double minX = double.infinity;
    double maxX = double.negativeInfinity;
    double minY = double.infinity;
    double maxY = double.negativeInfinity;
    double torsoSumX = 0.0;
    double torsoSumY = 0.0;
    int torsoCount = 0;
    double visSum = 0.0;

    for (final p in pts) {
      visSum += p.visibility;
      if (p.visibility >= 0.20) {
        if (p.x < minX) minX = p.x;
        if (p.x > maxX) maxX = p.x;
        if (p.y < minY) minY = p.y;
        if (p.y > maxY) maxY = p.y;
        // Prefer core torso landmarks (shoulders 11,12 & hips 23,24) for stable anchor.
        if (p.id == 11 || p.id == 12 || p.id == 23 || p.id == 24) {
          torsoSumX += p.x;
          torsoSumY += p.y;
          torsoCount++;
        }
      }
    }

    if (minX == double.infinity) {
      minX = pts.first.x;
      maxX = pts.first.x;
      minY = pts.first.y;
      maxY = pts.first.y;
    }

    final dx = (maxX - minX).abs();
    final dy = (maxY - minY).abs();
    final scale = math.sqrt(dx * dx + dy * dy);
    final center = torsoCount > 0
        ? Offset(torsoSumX / torsoCount, torsoSumY / torsoCount)
        : Offset((minX + maxX) * 0.5, (minY + maxY) * 0.5);

    return _PoseSummary(
      landmarks: pts,
      center: center,
      scale: math.max(scale, 1.0),
      avgConfidence: pts.isEmpty ? 0.0 : visSum / pts.length,
    );
  }
}

class _PoseSummary {
  const _PoseSummary({
    required this.landmarks,
    required this.center,
    required this.scale,
    required this.avgConfidence,
  });

  final List<LandmarkPoint> landmarks;
  final Offset center;
  final double scale;
  final double avgConfidence;
}
