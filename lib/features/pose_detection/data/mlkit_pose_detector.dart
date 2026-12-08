import 'dart:async';
import 'package:google_mlkit_pose_detection/google_mlkit_pose_detection.dart';
import '../domain/mediapipe_pose_detector.dart';
import '../domain/pose_subject_tracker.dart';

/// On-device MediaPipe/BlazePose detector powered by Google ML Kit.
class MlKitPoseDetector implements MediaPipePoseDetector {
  PoseDetector? _detector;
  final PoseDetectionModel model;
  final PoseDetectionMode mode;
  final PoseSubjectTracker _subjectTracker = PoseSubjectTracker();
  final StreamController<PoseLandmarkResult> _controller =
      StreamController<PoseLandmarkResult>.broadcast();
  bool _isDisposed = false;

  MlKitPoseDetector({
    this.model = PoseDetectionModel.base,
    this.mode = PoseDetectionMode.stream,
  });

  bool get isInitialized => _detector != null && !_isDisposed;

  void resetTracking() {
    _subjectTracker.reset();
  }

  @override
  Future<void> initialize() async {
    if (_isDisposed || _detector != null) return;
    _detector = PoseDetector(
      options: PoseDetectorOptions(
        model: model,
        mode: mode,
      ),
    );
  }

  /// Runs single-frame pose inference from an [InputImage] and converts ML Kit's
  /// first detected pose into domain [PoseLandmarkResult].
  Future<PoseLandmarkResult?> detectFromInputImage(InputImage inputImage) async {
    if (_isDisposed) return null;
    if (_detector == null) {
      await initialize();
    }
    final detector = _detector;
    if (detector == null || _isDisposed) return null;

    final poses = await detector.processImage(inputImage);
    if (_isDisposed) return null;

    if (poses.isEmpty) {
      final selection = _subjectTracker.selectPrimary(const []);
      final empty = PoseLandmarkResult(
        landmarks: selection.landmarks,
        confidenceScore: selection.confidenceScore,
        detectedPersonCount: selection.detectedPersonCount,
        subjectChanged: selection.subjectChanged,
        timestamp: DateTime.now(),
      );
      if (!_controller.isClosed) _controller.add(empty);
      return empty;
    }

    final poseCandidates = <List<LandmarkPoint>>[
      for (final pose in poses)
        [
          for (final entry in pose.landmarks.entries)
            LandmarkPoint(
              id: entry.key.index,
              x: entry.value.x,
              y: entry.value.y,
              z: entry.value.z,
              visibility: entry.value.likelihood,
            ),
        ],
    ];

    final selection = _subjectTracker.selectPrimary(poseCandidates);
    final result = PoseLandmarkResult(
      landmarks: selection.landmarks,
      confidenceScore: selection.confidenceScore,
      detectedPersonCount: selection.detectedPersonCount,
      subjectChanged: selection.subjectChanged,
      timestamp: DateTime.now(),
    );

    if (!_controller.isClosed) _controller.add(result);
    return result;
  }

  @override
  Stream<PoseLandmarkResult> processFrameStream(dynamic cameraImage) {
    if (cameraImage is InputImage) {
      unawaited(detectFromInputImage(cameraImage));
    }
    return _controller.stream;
  }

  @override
  Future<void> dispose() async {
    if (_isDisposed) return;
    _isDisposed = true;
    await _detector?.close();
    _detector = null;
    await _controller.close();
  }
}
