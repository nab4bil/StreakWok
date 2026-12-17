import 'dart:async';
import 'dart:io';
import 'package:audioplayers/audioplayers.dart';
import 'package:camera/camera.dart';
import 'package:flutter/foundation.dart' show kDebugMode;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:lottie/lottie.dart';
import '../../../core/constants/app_colors.dart';
import '../../../core/navigation/slide_page_route.dart';
import '../../../core/services/camera_permission_helper.dart';
import '../../dashboard/domain/workout_plan_model.dart';
import '../../help/presentation/help_faq_screen.dart';
import '../../pose_detection/data/camera_image_converter.dart';
import '../../pose_detection/data/mlkit_pose_detector.dart';
import '../../pose_detection/domain/exercise_pose_analyzer.dart';
import '../../pose_detection/domain/mediapipe_pose_detector.dart';
import '../../pose_detection/domain/pose_landmark_smoother.dart';
import '../../pose_detection/presentation/live_pose_skeleton_painter.dart';

enum WorkoutSessionPhase {
  countdown,
  active,
  rest,
  summary,
}

enum WorkoutSessionExitAction {
  keepExercising,
  doItLater,
  quit,
  completed,
}

class WorkoutSessionResult {
  final WorkoutSessionExitAction action;
  final int dayNumber;
  final int exerciseIndex;
  final int setIndex;
  final int durationSeconds;
  final int totalReps;

  const WorkoutSessionResult({
    required this.action,
    required this.dayNumber,
    this.exerciseIndex = 0,
    this.setIndex = 1,
    this.durationSeconds = 0,
    this.totalReps = 0,
  });
}

class WorkoutSessionScreen extends StatefulWidget {
  final WorkoutDayPlan dayPlan;
  final VoidCallback? onSessionCompleted;
  final String userName;
  final int initialExerciseIndex;
  final int initialSetIndex;
  final int initialElapsedSeconds;
  final int initialTotalReps;
  final String? difficulty;
  final bool? enableLiveCamera;

  const WorkoutSessionScreen({
    super.key,
    required this.dayPlan,
    this.onSessionCompleted,
    this.userName = 'User',
    this.initialExerciseIndex = 0,
    this.initialSetIndex = 1,
    this.initialElapsedSeconds = 0,
    this.initialTotalReps = 0,
    this.difficulty,
    this.enableLiveCamera,
  });

  /// Returns at most one primary front camera and one primary back camera
  /// (front first so sessions default to selfie tracking when available).
  static List<CameraDescription> selectPrimaryCameras(
    List<CameraDescription> rawCameras,
  ) {
    if (rawCameras.isEmpty) return const [];
    CameraDescription? primaryFront;
    CameraDescription? primaryBack;
    for (final camera in rawCameras) {
      if (camera.lensDirection == CameraLensDirection.front &&
          primaryFront == null) {
        primaryFront = camera;
      } else if (camera.lensDirection == CameraLensDirection.back &&
          primaryBack == null) {
        primaryBack = camera;
      }
    }
    final filtered = <CameraDescription>[
      if (primaryFront != null) primaryFront,
      if (primaryBack != null) primaryBack,
    ];
    return filtered.isNotEmpty ? filtered : [rawCameras.first];
  }

  @override
  State<WorkoutSessionScreen> createState() => _WorkoutSessionScreenState();
}

enum _CameraPipelineState {
  initializing,
  active,
  permissionDenied,
  cameraUnavailable,
  fallbackSimulation,
}

class _WorkoutSessionScreenState extends State<WorkoutSessionScreen>
    with TickerProviderStateMixin, WidgetsBindingObserver {
  WorkoutSessionPhase _phase = WorkoutSessionPhase.countdown;

  // Countdown state
  int _countdownSeconds = 3;
  Timer? _countdownTimer;

  // Global Workout Timer
  int _totalElapsedSeconds = 0;
  Timer? _workoutTimer;

  // Current Exercise & Set State
  int _currentExerciseIndex = 0;
  int _currentSet = 1;
  int _currentReps = 0;
  int _targetReps = 12;
  bool _isTimedExercise = false;
  int _timedSecondsRemaining = 30;
  int _sessionTotalReps = 0;

  WorkoutDifficultySpec? get _difficultySpec => widget.difficulty != null
      ? WorkoutDifficultySpec.fromLabel(widget.difficulty)
      : null;

  int get _totalSets => _difficultySpec?.sets ?? 1;
  int get _defaultRestSeconds => _difficultySpec?.restSeconds ?? 20;
  int get _plankDurationSeconds => _difficultySpec?.plankSeconds ?? 30;

  // Rest Interval State
  int _restSecondsRemaining = 20;
  Timer? _restTimer;

  // Pause State (UC-10)
  bool _isPaused = false;
  bool _isCancelDialogOpen = false;

  // Workout Background Music State
  AudioPlayer? _bgmPlayer;
  bool _isBgmMuted = false;
  bool _hasBgmStarted = false;

  // Real Camera + ML Kit Pose Detection State (UC-09)
  _CameraPipelineState _cameraState = _CameraPipelineState.initializing;
  List<CameraDescription> _cameras = const [];
  int _selectedCameraIndex = 0;
  CameraController? _cameraController;
  MlKitPoseDetector? _poseDetector;
  late final ExercisePoseAnalyzer _poseAnalyzer;
  late final PoseLandmarkSmoother _landmarkSmoother;
  bool _isProcessingFrame = false;
  bool _isDisposed = false;
  DateTime _lastProcessedFrameAt = DateTime.fromMillisecondsSinceEpoch(0);
  DateTime? _lastPlankHoldAt;
  List<LandmarkPoint> _previousLandmarks = const [];
  List<LandmarkPoint> _latestLandmarks = const [];
  Size _latestImageSize = Size.zero;
  String _poseFeedback = 'Show full body in camera view';
  ExerciseStage _poseStage = ExerciseStage.waitingForPose;
  PoseTrackingStatus _trackingStatus = PoseTrackingStatus.noPerson;
  int _untrackedPoseSeconds = 0;
  bool _isCameraPermanentlyDenied = false;
  bool _isManualFallbackEnabled = false;
  bool _repJustCountedFlash = false;
  Timer? _repFlashTimer;
  bool _isHoldingPlankForm = false;
  bool _multiplePeopleDetected = false;
  bool _showDebugManualControls = false;
  double? _primaryAngle;

  bool get _hasFreshPlankHold {
    if (!_isHoldingPlankForm || _lastPlankHoldAt == null) return false;
    return DateTime.now().difference(_lastPlankHoldAt!) <=
        const Duration(milliseconds: 1200);
  }

  bool get _shouldShowManualActionButton =>
      _cameraState == _CameraPipelineState.fallbackSimulation ||
      _isManualFallbackEnabled ||
      (kDebugMode &&
          _showDebugManualControls &&
          _cameraState == _CameraPipelineState.active);

  void _toggleDebugManualControls() {
    if (!kDebugMode || _cameraState != _CameraPipelineState.active) return;
    HapticFeedback.selectionClick();
    setState(() {
      _showDebugManualControls = !_showDebugManualControls;
    });
  }

  late AnimationController _pulseController;
  late AnimationController _skeletonAnimController;

  CameraDescription? get _activeCamera =>
      (_cameras.isNotEmpty && _selectedCameraIndex < _cameras.length)
          ? _cameras[_selectedCameraIndex]
          : null;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _pulseController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1500),
    )..repeat(reverse: true);
    _skeletonAnimController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 55),
    )..value = 1.0;

    if (widget.initialExerciseIndex > 0 &&
        widget.initialExerciseIndex < _exercises.length) {
      _currentExerciseIndex = widget.initialExerciseIndex;
    }
    _currentSet = widget.initialSetIndex.clamp(1, _totalSets);
    _totalElapsedSeconds = widget.initialElapsedSeconds;
    _sessionTotalReps = widget.initialTotalReps;
    _restSecondsRemaining = _defaultRestSeconds;

    _poseAnalyzer = ExercisePoseAnalyzer(exerciseName: _currentExerciseName);
    _landmarkSmoother = PoseLandmarkSmoother();
    _poseFeedback = ExercisePoseAnalyzer.initialPromptFor(_currentExerciseName);
    _initCamera(fromInitState: true);
    _startInitialCountdown();
  }

  @override
  void dispose() {
    _isDisposed = true;
    WidgetsBinding.instance.removeObserver(this);
    _countdownTimer?.cancel();
    _workoutTimer?.cancel();
    _restTimer?.cancel();
    _repFlashTimer?.cancel();
    _pulseController.dispose();
    _skeletonAnimController.dispose();
    unawaited(_disposeBgmSafely());
    unawaited(_disposeCameraPipeline());
    super.dispose();
  }

  bool get _canUseAudioPlayer =>
      !Platform.environment.containsKey('FLUTTER_TEST') &&
      (Platform.isAndroid || Platform.isIOS || Platform.isWindows || Platform.isMacOS);

  Future<void> _startBgmSafely() async {
    if (_isDisposed || !_canUseAudioPlayer) return;
    try {
      final player = _bgmPlayer ??= AudioPlayer();
      await player.setReleaseMode(ReleaseMode.loop);
      await player.setVolume(_isBgmMuted ? 0.0 : 0.75);
      if (!_hasBgmStarted) {
        _hasBgmStarted = true;
        await player.play(AssetSource('audio/dont_worry.mp3'));
      } else if (!_isPaused) {
        await player.resume();
      }
    } catch (_) {}
  }

  Future<void> _pauseBgmSafely() async {
    try {
      await _bgmPlayer?.pause();
    } catch (_) {}
  }

  Future<void> _resumeBgmSafely() async {
    if (_isDisposed || !_hasBgmStarted) return;
    try {
      await _bgmPlayer?.resume();
    } catch (_) {}
  }

  Future<void> _stopBgmSafely() async {
    _hasBgmStarted = false;
    try {
      await _bgmPlayer?.stop();
    } catch (_) {}
  }

  Future<void> _disposeBgmSafely() async {
    _hasBgmStarted = false;
    final player = _bgmPlayer;
    _bgmPlayer = null;
    if (player == null) return;
    try {
      await player.stop();
      await player.dispose();
    } catch (_) {}
  }

  void _toggleBgmMute() {
    HapticFeedback.selectionClick();
    setState(() {
      _isBgmMuted = !_isBgmMuted;
    });
    if (_canUseAudioPlayer) {
      unawaited(() async {
        try {
          await _bgmPlayer?.setVolume(_isBgmMuted ? 0.0 : 0.75);
        } catch (_) {}
      }());
    }
  }

  Future<void> _initCamera({int? cameraIndexOverride, bool fromInitState = false}) async {
    if (_isDisposed) return;

    final useLiveCamera =
        widget.enableLiveCamera ?? (Platform.isAndroid || Platform.isIOS);
    if (!useLiveCamera) {
      if (fromInitState) {
        _cameraState = _CameraPipelineState.fallbackSimulation;
      } else if (mounted) {
        setState(() {
          _cameraState = _CameraPipelineState.fallbackSimulation;
        });
      }
      return;
    }

    if (fromInitState) {
      _cameraState = _CameraPipelineState.initializing;
    } else if (mounted) {
      setState(() {
        _cameraState = _CameraPipelineState.initializing;
      });
    }

    try {
      unawaited(CameraPermissionHelper.markCameraRequested());
      final cameras = _cameras.isNotEmpty
          ? _cameras
          : WorkoutSessionScreen.selectPrimaryCameras(await availableCameras());
      if (_isDisposed || !mounted) return;

      if (cameras.isEmpty) {
        setState(() {
          _cameraState = _CameraPipelineState.cameraUnavailable;
        });
        return;
      }

      _cameras = cameras;
      if (cameraIndexOverride != null &&
          cameraIndexOverride >= 0 &&
          cameraIndexOverride < cameras.length) {
        _selectedCameraIndex = cameraIndexOverride;
      } else {
        _selectedCameraIndex = 0;
      }

      await _disposeCameraOnly();

      final controller = CameraController(
        _cameras[_selectedCameraIndex],
        ResolutionPreset.medium,
        enableAudio: false,
        imageFormatGroup:
            Platform.isAndroid ? ImageFormatGroup.nv21 : ImageFormatGroup.bgra8888,
      );

      await controller.initialize();
      if (_isDisposed || !mounted) {
        await controller.dispose();
        return;
      }

      _poseDetector ??= MlKitPoseDetector();
      await _poseDetector!.initialize();

      await controller.startImageStream(_onCameraFrame);
      if (_isDisposed || !mounted) {
        await controller.stopImageStream();
        await controller.dispose();
        return;
      }

      setState(() {
        _cameraController = controller;
        _cameraState = _CameraPipelineState.active;
        _isCameraPermanentlyDenied = false;
        _trackingStatus = PoseTrackingStatus.noPerson;
        _untrackedPoseSeconds = 0;
      });
    } on CameraException catch (e) {
      if (_isDisposed || !mounted) return;
      final code = e.code.toLowerCase();
      if (code.contains('accessdenied') || code.contains('permission')) {
        setState(() {
          _cameraState = _CameraPipelineState.permissionDenied;
        });
        final permState =
            await CameraPermissionHelper.checkCameraPermissionState();
        if (_isDisposed || !mounted) return;
        final isPermanent =
            permState == CameraPermissionState.permanentlyDenied;
        if (isPermanent != _isCameraPermanentlyDenied) {
          setState(() {
            _isCameraPermanentlyDenied = isPermanent;
          });
        }
      } else {
        setState(() {
          _cameraState = _CameraPipelineState.cameraUnavailable;
        });
      }
    } on MissingPluginException {
      if (_isDisposed || !mounted) return;
      setState(() {
        _cameraState = _CameraPipelineState.cameraUnavailable;
      });
    } catch (_) {
      if (_isDisposed || !mounted) return;
      setState(() {
        _cameraState = _CameraPipelineState.cameraUnavailable;
      });
    }
  }

  Future<void> _switchCamera() async {
    if (_cameras.length < 2 || _cameraState == _CameraPipelineState.initializing) {
      return;
    }
    final nextIndex = (_selectedCameraIndex + 1) % _cameras.length;
    _poseDetector?.resetTracking();
    _landmarkSmoother.reset();
    _poseAnalyzer.resetSessionState();
    _repFlashTimer?.cancel();
    _skeletonAnimController.value = 1.0;
    setState(() {
      _previousLandmarks = const [];
      _latestLandmarks = const [];
      _latestImageSize = Size.zero;
      _poseStage = ExerciseStage.waitingForPose;
      _trackingStatus = PoseTrackingStatus.noPerson;
      _untrackedPoseSeconds = 0;
      _repJustCountedFlash = false;
      _isHoldingPlankForm = false;
      _multiplePeopleDetected = false;
      _lastPlankHoldAt = null;
      _primaryAngle = null;
      _poseFeedback = ExercisePoseAnalyzer.initialPromptFor(_currentExerciseName);
    });
    await _initCamera(cameraIndexOverride: nextIndex);
  }

  Future<void> _disposeCameraOnly() async {
    final controller = _cameraController;
    _cameraController = null;
    if (controller != null) {
      try {
        if (controller.value.isStreamingImages) {
          await controller.stopImageStream();
        }
      } catch (_) {}
      try {
        await controller.dispose();
      } catch (_) {}
    }
  }

  Future<void> _disposeCameraPipeline() async {
    await _disposeCameraOnly();
    final detector = _poseDetector;
    _poseDetector = null;
    if (detector != null) {
      try {
        await detector.dispose();
      } catch (_) {}
    }
  }

  Future<void> _onCameraFrame(CameraImage image) async {
    if (_isDisposed ||
        !mounted ||
        _phase != WorkoutSessionPhase.active ||
        _isPaused ||
        _isCancelDialogOpen ||
        _isProcessingFrame) {
      return;
    }

    final now = DateTime.now();
    if (now.difference(_lastProcessedFrameAt).inMilliseconds < 40) {
      return;
    }

    final activeCamera = _activeCamera;
    final controller = _cameraController;
    final detector = _poseDetector;
    if (activeCamera == null || controller == null || detector == null) return;

    _isProcessingFrame = true;
    _lastProcessedFrameAt = now;

    try {
      final converted = CameraImageConverter.convert(
        image: image,
        camera: activeCamera,
        deviceOrientation: controller.value.deviceOrientation,
      );
      if (converted == null) return;

      final poseResult = await detector.detectFromInputImage(converted.inputImage);
      if (_isDisposed ||
          !mounted ||
          poseResult == null ||
          _phase != WorkoutSessionPhase.active ||
          _isPaused) {
        return;
      }

      if (poseResult.subjectChanged) {
        _landmarkSmoother.reset();
        _poseAnalyzer.resetSessionState();
      }

      final smoothedResult = _landmarkSmoother.smooth(
        poseResult,
        imageSize: converted.uprightImageSize,
      );
      final analysis = _poseAnalyzer.analyze(smoothedResult, now: now);

      final hadLandmarks = _latestLandmarks.isNotEmpty;
      final hasLandmarks = smoothedResult.landmarks.isNotEmpty;
      final nextPrevious = (hadLandmarks && hasLandmarks)
          ? LivePoseSkeletonPainter.interpolateLandmarks(
              _previousLandmarks,
              _latestLandmarks,
              _skeletonAnimController.value,
            )
          : smoothedResult.landmarks;

      setState(() {
        _previousLandmarks = nextPrevious;
        _latestLandmarks = smoothedResult.landmarks;
        _latestImageSize = converted.uprightImageSize;
        _poseFeedback = analysis.feedbackMessage;
        _poseStage = analysis.stage;
        _trackingStatus = analysis.trackingStatus;
        if (analysis.trackingStatus == PoseTrackingStatus.bodyDetected) {
          _untrackedPoseSeconds = 0;
        }
        _isHoldingPlankForm = analysis.isHoldingForm;
        _multiplePeopleDetected = poseResult.detectedPersonCount > 1;
        _lastPlankHoldAt = analysis.isHoldingForm ? now : null;
        _primaryAngle = analysis.primaryAngle;
      });

      if (hadLandmarks && hasLandmarks) {
        _skeletonAnimController.forward(from: 0.0);
      } else {
        _skeletonAnimController.value = 1.0;
      }

      if (analysis.repIncremented && !_isTimedExercise) {
        HapticFeedback.lightImpact();
        _triggerRepCountedFlash();
        _incrementRep();
      }
    } catch (_) {
      // Skip malformed frames safely without interrupting the stream.
    } finally {
      _isProcessingFrame = false;
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    super.didChangeAppLifecycleState(state);
    if (state == AppLifecycleState.resumed &&
        _cameraState == _CameraPipelineState.permissionDenied) {
      unawaited(_recheckPermissionAfterResume());
      return;
    }
    if (state == AppLifecycleState.inactive ||
        state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden) {
      if (_cameraState == _CameraPipelineState.initializing) {
        return;
      }
      if (!_isPaused &&
          !_isCancelDialogOpen &&
          (_phase == WorkoutSessionPhase.active ||
              _phase == WorkoutSessionPhase.rest ||
              _phase == WorkoutSessionPhase.countdown)) {
        setState(() {
          _isPaused = true;
        });
        unawaited(_pauseBgmSafely());
        unawaited(_pauseCameraPreviewSafely());
      }
    }
  }

  Future<void> _recheckPermissionAfterResume() async {
    final permState = await CameraPermissionHelper.checkCameraPermissionState();
    if (_isDisposed || !mounted) return;
    if (permState == CameraPermissionState.granted) {
      await _initCamera();
    }
  }

  Future<void> _pauseCameraPreviewSafely() async {
    try {
      if (_cameraController != null && _cameraController!.value.isInitialized) {
        await _cameraController!.pausePreview();
      }
    } catch (_) {}
  }

  Future<void> _resumeCameraPreviewSafely() async {
    try {
      if (_cameraController != null && _cameraController!.value.isInitialized) {
        await _cameraController!.resumePreview();
      }
    } catch (_) {}
  }

  List<String> get _exercises {
    if (widget.dayPlan.exerciseNames.isEmpty) {
      return ['Full Body Stretch', 'Core Warm-up'];
    }
    return widget.dayPlan.exerciseNames;
  }

  String get _currentExerciseName => _exercises[_currentExerciseIndex];

  void _setupTargetForCurrentExercise() {
    final name = _currentExerciseName.toLowerCase();
    if (name.contains('plank')) {
      _isTimedExercise = true;
      _timedSecondsRemaining = _plankDurationSeconds;
      _targetReps = _plankDurationSeconds;
    } else if (_difficultySpec != null) {
      _isTimedExercise = false;
      _targetReps = _difficultySpec!.targetRepsForExercise(_currentExerciseName);
    } else if (name.contains('lunge')) {
      _isTimedExercise = false;
      _targetReps = 24;
    } else if (name.contains('squat') || name.contains('sit-up') || name.contains('leg raises')) {
      _isTimedExercise = false;
      _targetReps = 15;
    } else {
      _isTimedExercise = false;
      _targetReps = 12;
    }
    _currentReps = 0;
    _previousLandmarks = const [];
    _latestLandmarks = const [];
    _poseStage = ExerciseStage.waitingForPose;
    _trackingStatus = PoseTrackingStatus.noPerson;
    _untrackedPoseSeconds = 0;
    _isManualFallbackEnabled = false;
    _repJustCountedFlash = false;
    _repFlashTimer?.cancel();
    _isHoldingPlankForm = false;
    _multiplePeopleDetected = false;
    _lastPlankHoldAt = null;
    _primaryAngle = null;
    _poseFeedback = ExercisePoseAnalyzer.initialPromptFor(_currentExerciseName);
    _poseDetector?.resetTracking();
    _landmarkSmoother.reset();
    _skeletonAnimController.value = 1.0;
    _poseAnalyzer.resetForExercise(_currentExerciseName);
  }

  void _startInitialCountdown() {
    setState(() {
      _phase = WorkoutSessionPhase.countdown;
      _countdownSeconds = 3;
    });

    _countdownTimer?.cancel();
    _countdownTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (_cameraState == _CameraPipelineState.permissionDenied ||
          _cameraState == _CameraPipelineState.cameraUnavailable) {
        return;
      }
      if (!_isPaused && !_isCancelDialogOpen) {
        if (_countdownSeconds > 1) {
          setState(() {
            _countdownSeconds--;
          });
        } else {
          if (_cameraState == _CameraPipelineState.initializing) {
            return;
          }
          timer.cancel();
          _startWorkout();
        }
      }
    });
  }

  void _startWorkout() {
    _setupTargetForCurrentExercise();
    setState(() {
      _phase = WorkoutSessionPhase.active;
      _isPaused = false;
    });

    _startGlobalTimer();
    unawaited(_startBgmSafely());
  }

  void _startGlobalTimer() {
    _workoutTimer?.cancel();
    _workoutTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (_cameraState == _CameraPipelineState.permissionDenied ||
          _cameraState == _CameraPipelineState.cameraUnavailable) {
        return;
      }
      if (!_isPaused && !_isCancelDialogOpen) {
        setState(() {
          _totalElapsedSeconds++;
          if (_phase == WorkoutSessionPhase.active &&
              _cameraState == _CameraPipelineState.active) {
            if (_trackingStatus != PoseTrackingStatus.bodyDetected) {
              _untrackedPoseSeconds++;
            } else {
              _untrackedPoseSeconds = 0;
            }
          }
          final isPlankHoldingLive = _hasFreshPlankHold;
          if (_cameraState == _CameraPipelineState.active &&
              _isHoldingPlankForm &&
              !isPlankHoldingLive) {
            _isHoldingPlankForm = false;
            _lastPlankHoldAt = null;
          }
          final shouldTickPlank = _isTimedExercise &&
              _timedSecondsRemaining > 0 &&
              (_cameraState == _CameraPipelineState.fallbackSimulation ||
                  (_cameraState == _CameraPipelineState.active &&
                      isPlankHoldingLive));
          if (shouldTickPlank) {
            _timedSecondsRemaining--;
            _currentReps = _plankDurationSeconds - _timedSecondsRemaining;
            if (_timedSecondsRemaining == 0) {
              _onCompleteCurrentExercise();
            }
          }
        });
      }
    });
  }

  // UC-10: Menunda Workout (Pause)
  void _togglePause() {
    setState(() {
      _isPaused = !_isPaused;
    });
    if (_isPaused) {
      unawaited(_pauseBgmSafely());
      unawaited(_pauseCameraPreviewSafely());
    } else {
      unawaited(_resumeBgmSafely());
      unawaited(_resumeCameraPreviewSafely());
    }
  }

  // UC-10 & UC-11: Exit Options Dialog (Keep Exercising / Do It Later / Quit Workout)
  void _showExitOptionsDialog() async {
    if (_isCancelDialogOpen) return;

    setState(() {
      _isCancelDialogOpen = true;
    });

    final selectedAction = await showDialog<WorkoutSessionExitAction>(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: Colors.white,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(20),
          side: const BorderSide(color: AppColors.border, width: 1.5),
        ),
        titlePadding: const EdgeInsets.fromLTRB(24, 24, 24, 12),
        contentPadding: const EdgeInsets.symmetric(horizontal: 24),
        actionsPadding: const EdgeInsets.fromLTRB(24, 20, 24, 20),
        title: const Row(
          children: [
            Icon(Icons.pause_circle_outline_rounded, color: AppColors.primary, size: 26),
            SizedBox(width: 8),
            Text(
              'Workout Options',
              style: TextStyle(fontWeight: FontWeight.w800, color: AppColors.textMain, fontSize: 18),
            ),
          ],
        ),
        content: const Text(
          'Do you want to continue exercising, pause and do it later, or quit and reset progress?',
          style: TextStyle(fontSize: 13, color: AppColors.textMuted, height: 1.4),
        ),
        actions: [
          Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              // 1. Keep Exercising (Primary action, dismisses dialog)
              SizedBox(
                width: double.infinity,
                height: 48,
                child: ElevatedButton(
                  onPressed: () {
                    Navigator.of(dialogContext).pop(WorkoutSessionExitAction.keepExercising);
                  },
                  style: ElevatedButton.styleFrom(
                    backgroundColor: AppColors.primary,
                    foregroundColor: Colors.white,
                    elevation: 0,
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                  ),
                  child: const Text('Keep Exercising', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 15)),
                ),
              ),
              const SizedBox(height: 10),

              // 2. Do It Later (UC-10: Menunda Workout, saves exercise index and returns to dashboard)
              SizedBox(
                width: double.infinity,
                height: 48,
                child: OutlinedButton(
                  onPressed: () {
                    Navigator.of(dialogContext).pop(WorkoutSessionExitAction.doItLater);
                  },
                  style: OutlinedButton.styleFrom(
                    backgroundColor: const Color(0xFFE8F9F3),
                    foregroundColor: const Color(0xFF007A58),
                    side: const BorderSide(color: Color(0xFFBCEBDC), width: 1.5),
                    elevation: 0,
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                  ),
                  child: const Text('Do It Later', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 15)),
                ),
              ),
              const SizedBox(height: 10),

              // 3. Quit Workout (UC-11: Membatalkan Workout, resets progress to start)
              TextButton(
                onPressed: () {
                  Navigator.of(dialogContext).pop(WorkoutSessionExitAction.quit);
                },
                child: const Text(
                  'Quit Workout',
                  style: TextStyle(color: Color(0xFFEF4444), fontWeight: FontWeight.w700, fontSize: 13),
                ),
              ),
            ],
          ),
        ],
      ),
    );

    if (!mounted) return;
    setState(() {
      _isCancelDialogOpen = false;
    });

    if (selectedAction == WorkoutSessionExitAction.doItLater) {
      _countdownTimer?.cancel();
      _workoutTimer?.cancel();
      _restTimer?.cancel();
      unawaited(_stopBgmSafely());
      await _disposeCameraPipeline();
      if (!mounted) return;
      Navigator.of(context).pop(
        WorkoutSessionResult(
          action: WorkoutSessionExitAction.doItLater,
          dayNumber: widget.dayPlan.dayNumber,
          exerciseIndex: _currentExerciseIndex,
          setIndex: _currentSet,
          durationSeconds: _totalElapsedSeconds,
          totalReps: _sessionTotalReps,
        ),
      );
    } else if (selectedAction == WorkoutSessionExitAction.quit) {
      _countdownTimer?.cancel();
      _workoutTimer?.cancel();
      _restTimer?.cancel();
      unawaited(_stopBgmSafely());
      await _disposeCameraPipeline();
      if (!mounted) return;
      Navigator.of(context).pop(
        WorkoutSessionResult(
          action: WorkoutSessionExitAction.quit,
          dayNumber: widget.dayPlan.dayNumber,
          exerciseIndex: 0,
        ),
      );
    }
  }

  // Increment rep (called automatically by ML Kit pose analyzer or manual fallback)
  void _incrementRep() {
    if (_isPaused || _isCancelDialogOpen || _phase != WorkoutSessionPhase.active) return;

    if (_isTimedExercise) {
      setState(() {
        _timedSecondsRemaining = 0;
        _currentReps = _targetReps;
      });
      _onCompleteCurrentExercise();
      return;
    }

    setState(() {
      if (_currentReps < _targetReps) {
        _currentReps++;
      }
    });

    if (_currentReps >= _targetReps) {
      _onCompleteCurrentExercise();
    }
  }

  void _onCompleteCurrentExercise() {
    if (!_isTimedExercise) {
      _sessionTotalReps += _currentReps;
    }
    final hasMoreExercises = _currentExerciseIndex < _exercises.length - 1;
    final hasMoreSets = _currentSet < _totalSets;
    if (hasMoreExercises || hasMoreSets) {
      setState(() {
        _phase = WorkoutSessionPhase.rest;
        _restSecondsRemaining = _defaultRestSeconds;
      });
      _startRestTimer();
    } else {
      setState(() {
        _phase = WorkoutSessionPhase.summary;
      });
      _workoutTimer?.cancel();
      unawaited(_stopBgmSafely());
      unawaited(_disposeCameraPipeline());
    }
  }

  void _startRestTimer() {
    _restTimer?.cancel();
    _restTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (!_isPaused && !_isCancelDialogOpen) {
        if (_restSecondsRemaining > 1) {
          setState(() {
            _restSecondsRemaining--;
          });
        } else {
          timer.cancel();
          _advanceToNextExercise();
        }
      }
    });
  }

  void _addRestTime(int seconds) {
    setState(() {
      _restSecondsRemaining += seconds;
    });
  }

  void _skipRest() {
    _restTimer?.cancel();
    _advanceToNextExercise();
  }

  void _advanceToNextExercise() {
    setState(() {
      if (_currentExerciseIndex + 1 < _exercises.length) {
        _currentExerciseIndex++;
      } else if (_currentSet < _totalSets) {
        _currentSet++;
        _currentExerciseIndex = 0;
      }
      _setupTargetForCurrentExercise();
      _phase = WorkoutSessionPhase.active;
    });
  }

  String _formatDuration(int seconds) {
    final m = seconds ~/ 60;
    final s = seconds % 60;
    return '${m.toString().padLeft(2, '0')}:${s.toString().padLeft(2, '0')}';
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: _phase == WorkoutSessionPhase.summary,
      onPopInvokedWithResult: (didPop, result) {
        if (didPop) return;
        _showExitOptionsDialog();
      },
      child: Scaffold(
        backgroundColor: AppColors.background,
        body: SafeArea(
          child: ClipRect(
            child: Builder(
              builder: (context) {
                final currentBody = _buildBodyForCurrentPhase();
                final activeKey = currentBody.key!;
                return AnimatedSwitcher(
                  duration: SlidePageTransitions.defaultDuration,
                  transitionBuilder: (child, animation) {
                    return SlidePageTransitions
                        .buildDirectionalSwitcherTransition(
                      child: child,
                      animation: animation,
                      activeKey: activeKey,
                    );
                  },
                  child: currentBody,
                );
              },
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildBodyForCurrentPhase() {
    if (_cameraState == _CameraPipelineState.permissionDenied ||
        _cameraState == _CameraPipelineState.cameraUnavailable) {
      return _buildCameraPermissionDeniedView(
        isUnavailable: _cameraState == _CameraPipelineState.cameraUnavailable,
      );
    }
    switch (_phase) {
      case WorkoutSessionPhase.countdown:
        return _buildCountdownPhase();
      case WorkoutSessionPhase.active:
        return _buildActiveWorkoutPhase();
      case WorkoutSessionPhase.rest:
        return _buildRestPhase();
      case WorkoutSessionPhase.summary:
        return _buildSummaryPhase();
    }
  }

  // UC-09 Exception Flow: Camera denied (temporary vs permanent) or unavailable
  Widget _buildCameraPermissionDeniedView({bool isUnavailable = false}) {
    final bool isPermanent = !isUnavailable && _isCameraPermanentlyDenied;
    final String titleText = isUnavailable
        ? 'Camera Unavailable'
        : (isPermanent ? 'Camera Permission Blocked' : 'Camera Access Needed');
    final String bodyText = isUnavailable
        ? 'We need your camera to track your workout form. Make sure no other app is using it, then try again.'
        : (isPermanent
            ? 'Camera access is blocked in your phone settings. Open App Settings > Permissions > Camera, turn it on, then head back here.'
            : 'Allow camera access so StreakWok can count your reps in real time.');

    return Center(
      key: ValueKey(
        isUnavailable ? 'camera_unavailable_view' : 'camera_permission_denied_view',
      ),
      child: SingleChildScrollView(
        padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 460),
          child: Container(
            padding: const EdgeInsets.all(24),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(24),
              border: Border.all(color: AppColors.border, width: 1.5),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 68,
                  height: 68,
                  decoration: const BoxDecoration(
                    color: Color(0xFFFEF2F2),
                    shape: BoxShape.circle,
                  ),
                  child: const Icon(
                    Icons.videocam_off_rounded,
                    color: Color(0xFFEF4444),
                    size: 34,
                  ),
                ),
                const SizedBox(height: 18),
                Text(
                  titleText,
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    fontSize: 19,
                    fontWeight: FontWeight.w800,
                    color: AppColors.textMain,
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  bodyText,
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    fontSize: 14,
                    color: AppColors.textMuted,
                    height: 1.45,
                  ),
                ),
                const SizedBox(height: 22),
                if (isPermanent) ...[
                  SizedBox(
                    width: double.infinity,
                    height: 48,
                    child: ElevatedButton.icon(
                      key: const Key('open_app_settings_btn'),
                      onPressed: () => CameraPermissionHelper.openAppSettings(),
                      icon: const Icon(Icons.settings_outlined, size: 18),
                      label: const Text(
                        'Open App Settings',
                        style: TextStyle(fontWeight: FontWeight.w800, fontSize: 15),
                      ),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: AppColors.primary,
                        foregroundColor: Colors.white,
                        elevation: 0,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(14),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: 10),
                  SizedBox(
                    width: double.infinity,
                    height: 46,
                    child: OutlinedButton(
                      key: const Key('retry_camera_permission_btn'),
                      onPressed: () => _initCamera(),
                      style: OutlinedButton.styleFrom(
                        foregroundColor: AppColors.textMain,
                        side: const BorderSide(color: AppColors.border, width: 1.5),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(14),
                        ),
                      ),
                      child: const Text(
                        'Try Again',
                        style: TextStyle(fontWeight: FontWeight.w700, fontSize: 14),
                      ),
                    ),
                  ),
                ] else
                  SizedBox(
                    width: double.infinity,
                    height: 48,
                    child: ElevatedButton(
                      key: const Key('retry_camera_permission_btn'),
                      onPressed: () => _initCamera(),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: AppColors.primary,
                        foregroundColor: Colors.white,
                        elevation: 0,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(14),
                        ),
                      ),
                      child: Text(
                        isUnavailable ? 'Try Again' : 'Allow Camera Access',
                        style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 15),
                      ),
                    ),
                  ),
                const SizedBox(height: 8),
                TextButton(
                  onPressed: () async {
                    _countdownTimer?.cancel();
                    _workoutTimer?.cancel();
                    _restTimer?.cancel();
                    await _disposeCameraPipeline();
                    if (!mounted) return;
                    Navigator.of(context).pop(
                      WorkoutSessionResult(
                        action: WorkoutSessionExitAction.quit,
                        dayNumber: widget.dayPlan.dayNumber,
                        exerciseIndex: 0,
                      ),
                    );
                  },
                  child: const Text(
                    'Go Back',
                    style: TextStyle(
                      color: AppColors.textMuted,
                      fontWeight: FontWeight.w700,
                      fontSize: 14,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildLiveCameraFeed() {
    final controller = _cameraController!;
    final rawPreview = controller.value.previewSize ?? const Size(640, 480);
    final orientation = controller.value.deviceOrientation;
    final isLandscape = orientation == DeviceOrientation.landscapeLeft ||
        orientation == DeviceOrientation.landscapeRight;
    final uprightPreview = isLandscape
        ? rawPreview
        : Size(rawPreview.height, rawPreview.width);

    final isFrontCamera =
        _activeCamera?.lensDirection == CameraLensDirection.front;

    return Positioned.fill(
      child: ColoredBox(
        color: Colors.black,
        child: FittedBox(
          fit: BoxFit.contain,
          clipBehavior: Clip.hardEdge,
          child: SizedBox(
            width: uprightPreview.width,
            height: uprightPreview.height,
            child: CameraPreview(
              controller,
              child: CustomPaint(
                painter: LivePoseSkeletonPainter(
                  landmarks: _latestLandmarks,
                  previousLandmarks: _previousLandmarks,
                  progress: _skeletonAnimController,
                  imageSize: _latestImageSize == Size.zero
                      ? uprightPreview
                      : _latestImageSize,
                  mirrorHorizontally: isFrontCamera,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildCameraGuideBadge(String exerciseName, {bool compact = false}) {
    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: compact ? 10 : 12,
        vertical: compact ? 5 : 6,
      ),
      decoration: BoxDecoration(
        color: compact
            ? Colors.white.withValues(alpha: 0.92)
            : const Color(0xFFE8F9F3),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(
          color: compact ? AppColors.border : const Color(0xFFBCEBDC),
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            Icons.accessibility_new_rounded,
            size: compact ? 13 : 15,
            color: const Color(0xFF007A58),
          ),
          const SizedBox(width: 5),
          Text(
            ExercisePoseAnalyzer.cameraGuideFor(exerciseName),
            style: TextStyle(
              color: const Color(0xFF007A58),
              fontSize: compact ? 11 : 12,
              fontWeight: FontWeight.w700,
            ),
          ),
        ],
      ),
    );
  }

  bool _isLandscapeLayout(BoxConstraints constraints) =>
      constraints.maxWidth > constraints.maxHeight && constraints.maxWidth >= 560;

  Widget _buildCircleTimerBadge({
    required int seconds,
    required double diameter,
    required double fontSize,
    String? subtitle,
  }) {
    return Container(
      width: diameter,
      height: diameter,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: Colors.white,
        border: Border.all(color: AppColors.primary, width: 2.5),
      ),
      alignment: Alignment.center,
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Text(
            '$seconds',
            style: TextStyle(
              fontSize: fontSize,
              fontWeight: FontWeight.w900,
              color: AppColors.primary,
              height: subtitle != null ? 1.1 : 1.0,
            ),
          ),
          if (subtitle != null)
            Text(
              subtitle,
              style: const TextStyle(
                fontSize: 10,
                fontWeight: FontWeight.w700,
                letterSpacing: 1.2,
                color: AppColors.textMuted,
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildPhaseLottiePreview(
    String exerciseName,
    String? lottieAsset, {
    double height = 200,
  }) {
    return SizedBox(
      height: height,
      child: lottieAsset != null
          ? Lottie.asset(
              lottieAsset,
              fit: BoxFit.contain,
              repeat: true,
              errorBuilder: (context, error, stackTrace) => Center(
                child: Icon(
                  _getExerciseIcon(exerciseName),
                  size: 56,
                  color: AppColors.primary,
                ),
              ),
            )
          : Center(
              child: Icon(
                _getExerciseIcon(exerciseName),
                size: 56,
                color: AppColors.primary,
              ),
            ),
    );
  }

  // 1. COUNTDOWN PHASE (Light Theme sesuai SDD with Animated Preview)
  Widget _buildCountdownPhase() {
    final lottieAsset = _getExerciseLottieAsset(_currentExerciseName);

    return Stack(
      key: const ValueKey('countdown_view'),
      children: [
        LayoutBuilder(
          builder: (context, constraints) {
            final isLandscape = _isLandscapeLayout(constraints);
            final headerInfo = Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Text(
                  'GET READY!',
                  style: TextStyle(
                    fontSize: 14,
                    letterSpacing: 2,
                    fontWeight: FontWeight.w800,
                    color: AppColors.textMuted,
                  ),
                ),
                SizedBox(height: isLandscape ? 12 : 18),
                _buildCircleTimerBadge(
                  seconds: _countdownSeconds,
                  diameter: isLandscape ? 102 : 120,
                  fontSize: isLandscape ? 46 : 54,
                ),
                SizedBox(height: isLandscape ? 12 : 18),
                const Text(
                  'Starting with:',
                  style: TextStyle(
                    fontSize: 13,
                    color: AppColors.textMuted,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  _currentExerciseName,
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    fontSize: 20,
                    fontWeight: FontWeight.w800,
                    color: AppColors.textMain,
                  ),
                ),
                const SizedBox(height: 8),
                _buildCameraGuideBadge(_currentExerciseName),
              ],
            );

            final lottiePreview = _buildPhaseLottiePreview(
              _currentExerciseName,
              lottieAsset,
              height: isLandscape ? 170 : 200,
            );

            return Center(
              child: SingleChildScrollView(
                padding: EdgeInsets.symmetric(
                  horizontal: 24,
                  vertical: isLandscape ? 12 : 20,
                ),
                child: ConstrainedBox(
                  constraints: BoxConstraints(
                    maxWidth: isLandscape ? 780 : 480,
                  ),
                  child: isLandscape
                      ? Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          crossAxisAlignment: CrossAxisAlignment.center,
                          children: [
                            Expanded(child: headerInfo),
                            const SizedBox(width: 24),
                            Expanded(child: lottiePreview),
                          ],
                        )
                      : Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            headerInfo,
                            const SizedBox(height: 12),
                            lottiePreview,
                          ],
                        ),
                ),
              ),
            );
          },
        ),
        if (_isPaused) _buildPauseOverlay(),
      ],
    );
  }

  Future<void> _openCameraHelp() async {
    final wasPaused = _isPaused;
    if (!wasPaused && _phase == WorkoutSessionPhase.active) {
      setState(() => _isPaused = true);
      unawaited(_pauseBgmSafely());
      unawaited(_pauseCameraPreviewSafely());
    }
    await Navigator.of(context).push(
      SlidePageRoute(
        builder: (_) => const HelpFaqScreen(initialSection: HelpFaqSection.camera),
      ),
    );
    if (!mounted || _isDisposed) return;
    if (!wasPaused && _isPaused) {
      setState(() => _isPaused = false);
      unawaited(_resumeBgmSafely());
      unawaited(_resumeCameraPreviewSafely());
    }
  }

  Future<void> _showFallbackOptionsDialog() async {
    if (_isCancelDialogOpen || _phase != WorkoutSessionPhase.active) return;
    setState(() => _isCancelDialogOpen = true);

    final choice = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        key: const Key('workout_fallback_dialog'),
        backgroundColor: Colors.white,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(20),
          side: const BorderSide(color: AppColors.border, width: 1.5),
        ),
        title: const Row(
          children: [
            Icon(Icons.support_rounded, color: AppColors.primary, size: 24),
            SizedBox(width: 8),
            Expanded(
              child: Text(
                'Trouble with tracking?',
                style: TextStyle(
                  fontWeight: FontWeight.w800,
                  color: AppColors.textMain,
                  fontSize: 18,
                ),
              ),
            ),
          ],
        ),
        content: Text(
          'If lighting or room space makes it hard to track $_currentExerciseName, you can count reps manually or skip to the next exercise.',
          style: const TextStyle(
            fontSize: 14,
            color: AppColors.textMuted,
            height: 1.45,
          ),
        ),
        actions: [
          Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              SizedBox(
                width: double.infinity,
                height: 46,
                child: ElevatedButton.icon(
                  key: const Key('confirm_manual_mode_btn'),
                  onPressed: () => Navigator.of(dialogContext).pop('manual'),
                  icon: const Icon(Icons.touch_app_rounded, size: 18),
                  label: Text(
                    _isManualFallbackEnabled
                        ? 'Keep Manual Controls On'
                        : 'Log Reps Manually',
                    style: const TextStyle(
                      fontWeight: FontWeight.w800,
                      fontSize: 14,
                    ),
                  ),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: AppColors.primary,
                    foregroundColor: Colors.white,
                    elevation: 0,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(14),
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 10),
              SizedBox(
                width: double.infinity,
                height: 46,
                child: OutlinedButton.icon(
                  key: const Key('confirm_skip_exercise_btn'),
                  onPressed: () => Navigator.of(dialogContext).pop('skip'),
                  icon: const Icon(Icons.skip_next_rounded, size: 18),
                  label: const Text(
                    'Skip Exercise',
                    style: TextStyle(
                      fontWeight: FontWeight.w800,
                      fontSize: 14,
                    ),
                  ),
                  style: OutlinedButton.styleFrom(
                    backgroundColor: const Color(0xFFFFF7ED),
                    foregroundColor: const Color(0xFFC2410C),
                    side: const BorderSide(color: Color(0xFFFED7AA), width: 1.5),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(14),
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 6),
              TextButton(
                onPressed: () => Navigator.of(dialogContext).pop(null),
                child: const Text(
                  'Keep Using Camera',
                  style: TextStyle(
                    color: AppColors.textMuted,
                    fontWeight: FontWeight.w700,
                    fontSize: 14,
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );

    if (!mounted || _isDisposed) return;
    setState(() => _isCancelDialogOpen = false);

    if (choice == 'manual') {
      setState(() => _isManualFallbackEnabled = true);
    } else if (choice == 'skip') {
      final skippedName = _currentExerciseName;
      _onCompleteCurrentExercise();
      if (mounted) {
        ScaffoldMessenger.of(context)
          ..clearSnackBars()
          ..showSnackBar(
            SnackBar(
              content: Text('Skipped $skippedName'),
              backgroundColor: const Color(0xFF1A1D1E),
              behavior: SnackBarBehavior.floating,
              duration: const Duration(seconds: 2),
            ),
          );
      }
    }
  }

  Widget _buildSessionHeaderBar({bool compact = false}) {
    final progressLabel = _totalSets > 1
        ? 'Set $_currentSet/$_totalSets • Exercise ${_currentExerciseIndex + 1} of ${_exercises.length}'
        : 'Exercise ${_currentExerciseIndex + 1} of ${_exercises.length}';

    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: compact ? 8 : 12,
        vertical: compact ? 6 : 10,
      ),
      decoration: const BoxDecoration(
        color: AppColors.background,
        border: Border(bottom: BorderSide(color: Color(0xFFEEF2F0))),
      ),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          IconButton(
            onPressed: _showExitOptionsDialog,
            icon: const Icon(
              Icons.arrow_back_rounded,
              color: AppColors.textMain,
              size: 24,
            ),
            tooltip: 'Back',
          ),
          Expanded(
            child: Column(
              crossAxisAlignment: compact
                  ? CrossAxisAlignment.start
                  : CrossAxisAlignment.center,
              children: [
                Text(
                  'Day ${widget.dayPlan.dayNumber} • ${widget.dayPlan.category}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: compact ? 14 : 15,
                    fontWeight: FontWeight.w800,
                    color: AppColors.textMain,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  progressLabel,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: AppColors.textMuted,
                  ),
                ),
              ],
            ),
          ),
          IconButton(
            key: const Key('workout_help_btn'),
            onPressed: _openCameraHelp,
            tooltip: 'Camera Help',
            icon: const Icon(
              Icons.help_outline_rounded,
              color: AppColors.textMuted,
              size: 22,
            ),
          ),
          _buildAudioToggleButton(),
          IconButton(
            key: const Key('workout_pause_btn'),
            onPressed: _togglePause,
            tooltip: 'Pause',
            icon: const Icon(
              Icons.pause_circle_outline_rounded,
              color: AppColors.textMain,
              size: 25,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildAudioToggleButton() {
    return IconButton(
      key: const Key('workout_audio_mute_btn'),
      onPressed: _toggleBgmMute,
      tooltip: _isBgmMuted ? 'Unmute Music' : 'Mute Music',
      icon: Icon(
        _isBgmMuted ? Icons.volume_off_rounded : Icons.volume_up_rounded,
        color: _isBgmMuted ? AppColors.textMuted : AppColors.primary,
        size: 23,
      ),
    );
  }

  ({String label, Color bgColor, Color borderColor, Color dotColor, Color textColor})
      _resolveCameraStatusBadge() {
    if (_cameraState == _CameraPipelineState.initializing) {
      return (
        label: 'Loading camera...',
        bgColor: const Color(0xFFF3F4F6),
        borderColor: const Color(0xFFD1D5DB),
        dotColor: const Color(0xFF6B7280),
        textColor: const Color(0xFF374151),
      );
    }
    if (_cameraState == _CameraPipelineState.fallbackSimulation) {
      return (
        label: 'Practice mode',
        bgColor: const Color(0xFFE8F9F3),
        borderColor: const Color(0xFFBCEBDC),
        dotColor: AppColors.primary,
        textColor: const Color(0xFF007A58),
      );
    }
    switch (_trackingStatus) {
      case PoseTrackingStatus.noPerson:
        return (
          label: 'No one in frame',
          bgColor: const Color(0xFFFEF2F2),
          borderColor: const Color(0xFFFCA5A5),
          dotColor: const Color(0xFFEF4444),
          textColor: const Color(0xFFB91C1C),
        );
      case PoseTrackingStatus.poorFramingOrLighting:
        return (
          label: 'Low light / body cut off',
          bgColor: const Color(0xFFFFFBEB),
          borderColor: const Color(0xFFFCD34D),
          dotColor: const Color(0xFFD97706),
          textColor: const Color(0xFF92400E),
        );
      case PoseTrackingStatus.bodyDetected:
        return (
          label: _showDebugManualControls && kDebugMode
              ? 'Body detected (Debug)'
              : 'Body detected',
          bgColor: const Color(0xFFE8F9F3),
          borderColor: const Color(0xFFBCEBDC),
          dotColor: AppColors.primary,
          textColor: const Color(0xFF007A58),
        );
    }
  }

  Widget _buildAiStatusPill() {
    final status = _resolveCameraStatusBadge();
    return GestureDetector(
      key: const Key('ai_tracker_debug_toggle'),
      onTap: _toggleDebugManualControls,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
        decoration: BoxDecoration(
          color: status.bgColor.withValues(alpha: 0.95),
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: status.borderColor, width: 1.2),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 9,
              height: 9,
              decoration: BoxDecoration(
                color: status.dotColor,
                shape: BoxShape.circle,
              ),
            ),
            const SizedBox(width: 7),
            Flexible(
              child: Text(
                status.label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: status.textColor,
                  fontSize: 14,
                  fontWeight: FontWeight.w800,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildFramingGuidanceBanner() {
    return Container(
      key: const Key('framing_guidance_banner'),
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: const Color(0xFFFFFBEB).withValues(alpha: 0.96),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: const Color(0xFFF59E0B), width: 1.4),
      ),
      child: const Row(
        children: [
          Icon(
            Icons.wb_sunny_outlined,
            color: Color(0xFFB45309),
            size: 20,
          ),
          SizedBox(width: 10),
          Expanded(
            child: Text(
              'Step back so your full body fits in frame and make sure the lighting is bright enough.',
              style: TextStyle(
                color: Color(0xFF92400E),
                fontSize: 14,
                fontWeight: FontWeight.w700,
                height: 1.3,
              ),
            ),
          ),
        ],
      ),
    );
  }

  void _triggerRepCountedFlash() {
    _repFlashTimer?.cancel();
    if (!mounted || _isDisposed) return;
    setState(() {
      _repJustCountedFlash = true;
    });
    _repFlashTimer = Timer(const Duration(milliseconds: 550), () {
      if (!mounted || _isDisposed) return;
      setState(() {
        _repJustCountedFlash = false;
      });
    });
  }

  Widget _buildPoseFeedbackPill({double maxWidth = 260}) {
    final bool isTargetReached = _repJustCountedFlash ||
        _poseStage == ExerciseStage.activePhase ||
        _poseStage == ExerciseStage.holdGood ||
        _isHoldingPlankForm;
    final bool showRawAngle =
        kDebugMode && _showDebugManualControls && _primaryAngle != null;

    final pill = AnimatedContainer(
      key: const Key('pose_feedback_pill'),
      duration: const Duration(milliseconds: 140),
      curve: Curves.easeOut,
      constraints: BoxConstraints(maxWidth: maxWidth),
      padding: EdgeInsets.symmetric(
        horizontal: isTargetReached ? 14 : 12,
        vertical: isTargetReached ? 8 : 7,
      ),
      decoration: BoxDecoration(
        color: isTargetReached
            ? const Color(0xFF00C48C)
            : const Color(0xFFF4F7F5),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: isTargetReached ? const Color(0xFF008F67) : AppColors.border,
          width: isTargetReached ? 2.0 : 1.0,
        ),
        boxShadow: isTargetReached
            ? [
                BoxShadow(
                  color: const Color(0xFF00D09E).withValues(alpha: 0.35),
                  blurRadius: 8,
                  offset: const Offset(0, 2),
                ),
              ]
            : null,
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (isTargetReached) ...[
            const Icon(
              Icons.check_circle_rounded,
              color: Colors.white,
              size: 18,
            ),
            const SizedBox(width: 6),
          ],
          Flexible(
            child: Text(
              showRawAngle
                  ? '$_poseFeedback (${_primaryAngle!.round()}°)'
                  : _poseFeedback,
              textAlign: TextAlign.center,
              style: TextStyle(
                color: isTargetReached ? Colors.white : AppColors.textMain,
                fontSize: 14.5,
                fontWeight: FontWeight.w800,
              ),
            ),
          ),
        ],
      ),
    );

    if (!_multiplePeopleDetected) return pill;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.center,
      mainAxisSize: MainAxisSize.min,
      children: [
        pill,
        const SizedBox(height: 6),
        Container(
          constraints: BoxConstraints(maxWidth: maxWidth),
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
          decoration: BoxDecoration(
            color: const Color(0xFFFFFBEB).withValues(alpha: 0.95),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: const Color(0xFFF59E0B)),
          ),
          child: const Text(
            'More than 1 person in view • Tracking you',
            style: TextStyle(
              color: Color(0xFF92400E),
              fontSize: 13,
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
      ],
    );
  }

  Widget? _buildSwitchCameraButton() {
    if (_cameraState != _CameraPipelineState.active || _cameras.length <= 1) {
      return null;
    }
    return Tooltip(
      message: _activeCamera?.lensDirection == CameraLensDirection.front
          ? 'Switch to back camera'
          : 'Switch to front camera',
      child: GestureDetector(
        key: const Key('switch_camera_btn'),
        onTap: _switchCamera,
        child: Container(
          padding: const EdgeInsets.all(7),
          decoration: BoxDecoration(
            color: Colors.white.withValues(alpha: 0.92),
            shape: BoxShape.circle,
            border: Border.all(color: AppColors.border),
          ),
          child: const Icon(
            Icons.cameraswitch_rounded,
            color: AppColors.textMain,
            size: 16,
          ),
        ),
      ),
    );
  }

  Widget _buildStopwatchPill() {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 7),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.94),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: AppColors.border),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(Icons.timer_outlined, color: AppColors.textMain, size: 16),
          const SizedBox(width: 5),
          Text(
            _formatDuration(_totalElapsedSeconds),
            style: const TextStyle(
              color: AppColors.textMain,
              fontSize: 14,
              fontWeight: FontWeight.w800,
              fontFeatures: [FontFeature.tabularFigures()],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildExerciseCounterCard({
    bool compact = false,
    bool showPoseFeedback = false,
  }) {
    return Container(
      width: double.infinity,
      padding: EdgeInsets.symmetric(
        vertical: compact ? 12 : 16,
        horizontal: compact ? 12 : 16,
      ),
      decoration: BoxDecoration(
        color: _cameraState == _CameraPipelineState.active
            ? Colors.white.withValues(alpha: 0.92)
            : const Color(0xFFFAFCFB),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: AppColors.border),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            _currentExerciseName,
            textAlign: TextAlign.center,
            style: TextStyle(
              color: AppColors.textMain,
              fontSize: compact ? 18 : 20,
              fontWeight: FontWeight.w800,
            ),
          ),
          const SizedBox(height: 6),
          if (_isTimedExercise) ...[
            FittedBox(
              fit: BoxFit.scaleDown,
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Text(
                    '${_timedSecondsRemaining}s',
                    style: TextStyle(
                      color: _cameraState == _CameraPipelineState.active &&
                              !_isHoldingPlankForm
                          ? const Color(0xFFD97706)
                          : AppColors.primary,
                      fontSize: compact ? 32 : 36,
                      fontWeight: FontWeight.w900,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    '/ ${_plankDurationSeconds}s remaining',
                    style: const TextStyle(
                      color: AppColors.textMuted,
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ),
            ),
            if (_cameraState == _CameraPipelineState.active) ...[
              const SizedBox(height: 6),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                decoration: BoxDecoration(
                  color: _isHoldingPlankForm
                      ? const Color(0xFFE8F9F3)
                      : const Color(0xFFFEF3C7),
                  borderRadius: BorderRadius.circular(14),
                ),
                child: Text(
                  _isHoldingPlankForm
                      ? 'Holding • Timer running'
                      : 'Hold plank position to start timer',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    color: _isHoldingPlankForm
                        ? const Color(0xFF007A58)
                        : const Color(0xFFB45309),
                    fontSize: 14,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ],
          ] else
            FittedBox(
              fit: BoxFit.scaleDown,
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Text(
                    '$_currentReps',
                    style: TextStyle(
                      color: AppColors.primary,
                      fontSize: compact ? 34 : 40,
                      fontWeight: FontWeight.w900,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    _currentExerciseName.toLowerCase().contains('lunge')
                        ? '/ $_targetReps Reps (${_targetReps ~/ 2}/leg)'
                        : '/ $_targetReps Reps',
                    style: const TextStyle(
                      color: AppColors.textMuted,
                      fontSize: 16,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ],
              ),
            ),
          if (showPoseFeedback && _cameraState == _CameraPipelineState.active) ...[
            const SizedBox(height: 8),
            _buildPoseFeedbackPill(maxWidth: double.infinity),
          ],
        ],
      ),
    );
  }

  Widget _buildCameraViewport({required bool showOverlayControls}) {
    final switchBtn = _buildSwitchCameraButton();

    return Container(
      width: double.infinity,
      height: double.infinity,
      decoration: BoxDecoration(
        color: _cameraState == _CameraPipelineState.active
            ? const Color(0xFF0F172A)
            : Colors.white,
        borderRadius: BorderRadius.circular(24),
        border: Border.all(
          color: AppColors.border,
          width: 1.5,
        ),
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(22.5),
        child: Stack(
          children: [
            if (_cameraState == _CameraPipelineState.active &&
                _cameraController != null &&
                _cameraController!.value.isInitialized)
              _buildLiveCameraFeed()
            else ...[
              // Fallback Simulation Canvas (headless tests / no camera)
              Center(
                child: Icon(
                  _getExerciseIcon(_currentExerciseName),
                  size: 160,
                  color: const Color(0xFFF4F7F5),
                ),
              ),
              AnimatedBuilder(
                animation: _pulseController,
                builder: (context, child) {
                  return CustomPaint(
                    size: Size.infinite,
                    painter: _PoseSkeletonPainter(
                      pulseFactor: _pulseController.value,
                      exerciseName: _currentExerciseName,
                    ),
                  );
                },
              ),
            ],

            // Top Overlay Row: Honest real-time status on left, controls on right (no stacking/overlap)
            Positioned(
              top: 12,
              left: 12,
              right: 12,
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Flexible(child: _buildAiStatusPill()),
                  if (showOverlayControls) ...[
                    const SizedBox(width: 8),
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (switchBtn != null) ...[
                          switchBtn,
                          const SizedBox(width: 6),
                        ],
                        _buildStopwatchPill(),
                      ],
                    ),
                  ],
                ],
              ),
            ),

            if (showOverlayControls)
              Positioned(
                bottom: 14,
                left: 14,
                right: 14,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (_cameraState == _CameraPipelineState.active &&
                        _untrackedPoseSeconds >= 4) ...[
                      _buildFramingGuidanceBanner(),
                      const SizedBox(height: 8),
                    ],
                    _buildExerciseCounterCard(
                      showPoseFeedback:
                          _cameraState == _CameraPipelineState.active,
                    ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildFallbackTriggerButton({EdgeInsetsGeometry? padding}) {
    return Padding(
      padding: padding ?? const EdgeInsets.fromLTRB(18, 0, 18, 12),
      child: SizedBox(
        width: double.infinity,
        height: 44,
        child: OutlinedButton.icon(
          key: const Key('workout_fallback_btn'),
          onPressed: _showFallbackOptionsDialog,
          icon: const Icon(Icons.tune_rounded, size: 18),
          label: const Text(
            'Camera trouble? Log manually or skip',
            style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700),
          ),
          style: OutlinedButton.styleFrom(
            foregroundColor: AppColors.textMain,
            backgroundColor: Colors.white,
            side: const BorderSide(color: AppColors.border, width: 1.5),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(14),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildManualActionButton({EdgeInsetsGeometry? padding}) {
    final String labelText;
    if (_cameraState == _CameraPipelineState.fallbackSimulation) {
      labelText = _isTimedExercise ? 'Complete Plank' : '+1 Rep (Tap / Detected)';
    } else if (_isManualFallbackEnabled) {
      labelText = _isTimedExercise ? 'Complete Plank (Manual)' : '+1 Rep (Manual)';
    } else {
      labelText = _isTimedExercise ? 'Complete Plank (Debug)' : 'Manual +1 Rep (Debug)';
    }

    return Padding(
      padding: padding ?? const EdgeInsets.fromLTRB(18, 0, 18, 12),
      child: SizedBox(
        width: double.infinity,
        height: 50,
        child: ElevatedButton.icon(
          onPressed: _incrementRep,
          icon: Icon(
            _isTimedExercise
                ? Icons.fast_forward_rounded
                : Icons.add_circle_outline_rounded,
            size: 20,
          ),
          label: FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(
              labelText,
              style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w800),
            ),
          ),
          style: ElevatedButton.styleFrom(
            backgroundColor: AppColors.primary,
            foregroundColor: Colors.white,
            elevation: 0,
            padding: const EdgeInsets.symmetric(horizontal: 12),
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          ),
        ),
      ),
    );
  }

  // 2. ACTIVE WORKOUT PHASE (Clean Light Theme per SDD AppColors)
  Widget _buildActiveWorkoutPhase() {
    return Stack(
      key: const ValueKey('active_workout_view'),
      children: [
        LayoutBuilder(
          builder: (context, constraints) {
            if (_isLandscapeLayout(constraints)) {
              final switchBtn = _buildSwitchCameraButton();
              return Padding(
                padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Expanded(
                      flex: 13,
                      child: _buildCameraViewport(showOverlayControls: false),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      flex: 9,
                      child: Container(
                        decoration: BoxDecoration(
                          color: Colors.white,
                          borderRadius: BorderRadius.circular(24),
                          border: Border.all(
                            color: AppColors.border,
                            width: 1.5,
                          ),
                        ),
                        child: Column(
                          children: [
                            _buildSessionHeaderBar(compact: true),
                            Expanded(
                              child: Center(
                                child: SingleChildScrollView(
                                  padding: const EdgeInsets.all(12),
                                  child: Column(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Row(
                                        mainAxisAlignment:
                                            MainAxisAlignment.spaceBetween,
                                        children: [
                                          _buildStopwatchPill(),
                                          if (switchBtn != null) switchBtn,
                                        ],
                                      ),
                                      const SizedBox(height: 10),
                                      _buildExerciseCounterCard(
                                        compact: true,
                                        showPoseFeedback: true,
                                      ),
                                      if (_cameraState ==
                                              _CameraPipelineState.active &&
                                          _untrackedPoseSeconds >= 4) ...[
                                        const SizedBox(height: 8),
                                        _buildFramingGuidanceBanner(),
                                      ],
                                      if (_shouldShowManualActionButton) ...[
                                        const SizedBox(height: 10),
                                        _buildManualActionButton(
                                          padding: EdgeInsets.zero,
                                        ),
                                      ],
                                      if (_cameraState ==
                                              _CameraPipelineState.active ||
                                          _cameraState ==
                                              _CameraPipelineState
                                                  .fallbackSimulation) ...[
                                        const SizedBox(height: 8),
                                        _buildFallbackTriggerButton(
                                          padding: EdgeInsets.zero,
                                        ),
                                      ],
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              );
            }

            return Column(
              children: [
                _buildSessionHeaderBar(),
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(18, 12, 18, 12),
                    child: _buildCameraViewport(showOverlayControls: true),
                  ),
                ),
                if (_shouldShowManualActionButton)
                  _buildManualActionButton(),
                if (_cameraState == _CameraPipelineState.active ||
                    _cameraState == _CameraPipelineState.fallbackSimulation)
                  _buildFallbackTriggerButton()
                else if (!_shouldShowManualActionButton)
                  const SizedBox(height: 14),
              ],
            );
          },
        ),

        // UC-10: PAUSE OVERLAY (Modal Light Theme)
        if (_isPaused) _buildPauseOverlay(),
      ],
    );
  }

  // UC-10: Reusable Pause Overlay Modal
  Widget _buildPauseOverlay() {
    return Container(
      color: Colors.black.withValues(alpha: 0.4),
      child: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(20),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 420),
            child: Container(
              margin: const EdgeInsets.all(8),
              padding: const EdgeInsets.all(24),
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(22),
            border: Border.all(color: AppColors.border, width: 1.5),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 64,
                height: 64,
                decoration: const BoxDecoration(
                  color: Color(0xFFE8F9F3),
                  shape: BoxShape.circle,
                ),
                child: const Icon(Icons.pause_rounded, color: AppColors.primary, size: 36),
              ),
              const SizedBox(height: 16),
              const Text(
                'Workout Paused',
                style: TextStyle(
                  fontSize: 20,
                  fontWeight: FontWeight.w800,
                  color: AppColors.textMain,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                'Take a breath. Timer is paused at ${_formatDuration(_totalElapsedSeconds)}.',
                textAlign: TextAlign.center,
                style: const TextStyle(fontSize: 13, color: AppColors.textMuted),
              ),
              const SizedBox(height: 24),
              SizedBox(
                width: double.infinity,
                height: 46,
                child: ElevatedButton(
                  onPressed: _togglePause,
                  style: ElevatedButton.styleFrom(
                    backgroundColor: AppColors.primary,
                    foregroundColor: Colors.white,
                    elevation: 0,
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                  ),
                  child: const Text('Resume Workout', style: TextStyle(fontWeight: FontWeight.w800)),
                ),
              ),
              const SizedBox(height: 10),
              TextButton(
                onPressed: _showExitOptionsDialog,
                child: const Text('Quit or Do It Later', style: TextStyle(color: Color(0xFFEF4444), fontWeight: FontWeight.w700)),
              ),
                  ],
                ),
              ),
            ),
          ),
        ),
    );
  }

  Widget _buildRestActionButtons() {
    return Row(
      children: [
        Expanded(
          child: SizedBox(
            height: 50,
            child: OutlinedButton(
              onPressed: () {
                HapticFeedback.selectionClick();
                _addRestTime(20);
              },
              style: OutlinedButton.styleFrom(
                foregroundColor: const Color(0xFF007A58),
                backgroundColor: const Color(0xFFE8F9F3),
                side: const BorderSide(color: Color(0xFFBCEBDC), width: 1.5),
                elevation: 0,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(16),
                ),
              ),
              child: const Text(
                '+20s',
                style: TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w800,
                  color: Color(0xFF007A58),
                ),
              ),
            ),
          ),
        ),
        const SizedBox(width: 14),
        Expanded(
          child: SizedBox(
            height: 50,
            child: ElevatedButton(
              onPressed: _skipRest,
              style: ElevatedButton.styleFrom(
                backgroundColor: AppColors.primary,
                foregroundColor: Colors.white,
                elevation: 0,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(16),
                ),
              ),
              child: const Text(
                'Skip Rest',
                style: TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w800,
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  // 3. REST INTERVAL PHASE (Clean Light Theme per SDD with Animated Preview)
  Widget _buildRestPhase() {
    final bool isNextNewSet = _currentExerciseIndex + 1 >= _exercises.length;
    final nextExercise = !isNextNewSet
        ? _exercises[_currentExerciseIndex + 1]
        : (_currentSet < _totalSets ? _exercises.first : 'Final stretch');
    final nextSetNumber = isNextNewSet ? _currentSet + 1 : _currentSet;
    final lottieAsset = _getExerciseLottieAsset(nextExercise);

    return Stack(
      key: const ValueKey('rest_view'),
      children: [
        LayoutBuilder(
          builder: (context, constraints) {
            final isLandscape = _isLandscapeLayout(constraints);
            final restInfo = Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Text(
                  'REST INTERVAL',
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w800,
                    letterSpacing: 2,
                    color: AppColors.textMuted,
                  ),
                ),
                SizedBox(height: isLandscape ? 12 : 16),
                _buildCircleTimerBadge(
                  seconds: _restSecondsRemaining,
                  diameter: isLandscape ? 104 : 120,
                  fontSize: isLandscape ? 36 : 42,
                  subtitle: 'SECONDS',
                ),
                SizedBox(height: isLandscape ? 12 : 18),
                const Text(
                  'Next Up:',
                  style: TextStyle(
                    fontSize: 13,
                    color: AppColors.textMuted,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  nextExercise,
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    fontSize: 20,
                    fontWeight: FontWeight.w800,
                    color: AppColors.textMain,
                  ),
                ),
                if (_totalSets > 1) ...[
                  const SizedBox(height: 4),
                  Text(
                    'Set $nextSetNumber of $_totalSets',
                    style: const TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                      color: AppColors.primary,
                    ),
                  ),
                ],
                if (nextExercise != 'Final stretch') ...[
                  const SizedBox(height: 8),
                  _buildCameraGuideBadge(nextExercise),
                ],
              ],
            );

            final lottiePreview = _buildPhaseLottiePreview(
              nextExercise,
              lottieAsset,
              height: isLandscape ? 155 : 200,
            );
            final actionButtons = _buildRestActionButtons();

            return Center(
              child: SingleChildScrollView(
                padding: EdgeInsets.symmetric(
                  horizontal: 24,
                  vertical: isLandscape ? 12 : 16,
                ),
                child: ConstrainedBox(
                  constraints: BoxConstraints(
                    maxWidth: isLandscape ? 820 : 480,
                  ),
                  child: isLandscape
                      ? Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          crossAxisAlignment: CrossAxisAlignment.center,
                          children: [
                            Expanded(child: restInfo),
                            const SizedBox(width: 24),
                            Expanded(
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  lottiePreview,
                                  const SizedBox(height: 16),
                                  actionButtons,
                                ],
                              ),
                            ),
                          ],
                        )
                      : Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            restInfo,
                            const SizedBox(height: 12),
                            lottiePreview,
                            const SizedBox(height: 24),
                            actionButtons,
                          ],
                        ),
                ),
              ),
            );
          },
        ),
        Positioned(
          top: 8,
          right: 12,
          child: Material(
            color: Colors.white.withValues(alpha: 0.9),
            shape: const CircleBorder(),
            child: _buildAudioToggleButton(),
          ),
        ),
        if (_isPaused) _buildPauseOverlay(),
      ],
    );
  }

  // 4. SUMMARY PHASE (Clean Light Theme per SDD, without Calorie Estimation)
  Widget _buildSummaryPhase() {
    return Center(
      key: const ValueKey('summary_view'),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final isLandscape = _isLandscapeLayout(constraints);
          return SingleChildScrollView(
            padding: EdgeInsets.symmetric(
              horizontal: 24,
              vertical: isLandscape ? 14 : 20,
            ),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 520),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: isLandscape ? 72 : 90,
                    height: isLandscape ? 72 : 90,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: const Color(0xFFFFF3ED),
                      border: Border.all(
                        color: const Color(0xFFFFD7C2),
                        width: 2,
                      ),
                    ),
                    child: Icon(
                      Icons.local_fire_department_rounded,
                      size: isLandscape ? 42 : 52,
                      color: AppColors.flameRed,
                    ),
                  ),
                  SizedBox(height: isLandscape ? 12 : 20),
                  const Text(
                    'Workout Completed!',
                    style: TextStyle(
                      fontSize: 24,
                      fontWeight: FontWeight.w900,
                      color: AppColors.textMain,
                      letterSpacing: -0.4,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    'Great job, ${widget.userName}! Day ${widget.dayPlan.dayNumber} is officially done.',
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                      fontSize: 13,
                      color: AppColors.textMuted,
                    ),
                  ),
                  SizedBox(height: isLandscape ? 18 : 28),
                  Container(
                    padding: EdgeInsets.symmetric(
                      vertical: isLandscape ? 14 : 20,
                      horizontal: 16,
                    ),
                    decoration: BoxDecoration(
                      color: Colors.white,
                      borderRadius: BorderRadius.circular(20),
                      border: Border.all(color: AppColors.border, width: 1.5),
                    ),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.spaceAround,
                      children: [
                        _buildSummaryMetric(
                          icon: Icons.timer_outlined,
                          label: 'Total Time',
                          value: _formatDuration(_totalElapsedSeconds),
                        ),
                        Container(
                          width: 1,
                          height: 40,
                          color: const Color(0xFFEEF2F0),
                        ),
                        _buildSummaryMetric(
                          icon: Icons.fitness_center_rounded,
                          label: 'Exercises',
                          value: '${_exercises.length * _totalSets}',
                        ),
                        Container(
                          width: 1,
                          height: 40,
                          color: const Color(0xFFEEF2F0),
                        ),
                        _buildSummaryMetric(
                          icon: Icons.whatshot_rounded,
                          label: 'Streak Status',
                          value: '+1 Day',
                          valueColor: AppColors.primary,
                        ),
                      ],
                    ),
                  ),
                  SizedBox(height: isLandscape ? 20 : 32),
                  SizedBox(
                    width: double.infinity,
                    height: 52,
                    child: ElevatedButton(
                      onPressed: () {
                        widget.onSessionCompleted?.call();
                        Navigator.pop(
                          context,
                          WorkoutSessionResult(
                            action: WorkoutSessionExitAction.completed,
                            dayNumber: widget.dayPlan.dayNumber,
                            durationSeconds: _totalElapsedSeconds,
                            totalReps: _sessionTotalReps,
                          ),
                        );
                      },
                      style: ElevatedButton.styleFrom(
                        backgroundColor: AppColors.primary,
                        foregroundColor: Colors.white,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(16),
                        ),
                        elevation: 0,
                      ),
                      child: const Text(
                        'Complete Workout',
                        style: TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _buildSummaryMetric({
    required IconData icon,
    required String label,
    required String value,
    Color? valueColor,
  }) {
    return Column(
      children: [
        Icon(icon, color: AppColors.primary, size: 20),
        const SizedBox(height: 6),
        Text(
          value,
          style: TextStyle(
            fontSize: 17,
            fontWeight: FontWeight.w900,
            color: valueColor ?? AppColors.textMain,
          ),
        ),
        const SizedBox(height: 2),
        Text(
          label,
          style: const TextStyle(
            fontSize: 11,
            fontWeight: FontWeight.w600,
            color: AppColors.textMuted,
          ),
        ),
      ],
    );
  }

  IconData _getExerciseIcon(String name) {
    final lower = name.toLowerCase();
    if (lower.contains('push-up') || lower.contains('pushup')) return Icons.fitness_center_rounded;
    if (lower.contains('squat')) return Icons.accessibility_new_rounded;
    if (lower.contains('sit-up') || lower.contains('situp') || lower.contains('crunch')) {
      return Icons.airline_seat_recline_extra_rounded;
    }
    if (lower.contains('plank')) return Icons.horizontal_rule_rounded;
    if (lower.contains('lunge')) return Icons.directions_walk_rounded;
    if (lower.contains('leg')) return Icons.sports_gymnastics_rounded;
    return Icons.directions_run_rounded;
  }

  String? _getExerciseLottieAsset(String name) {
    final lower = name.toLowerCase();
    if (lower.contains('push-up') || lower.contains('pushup')) {
      return 'assets/animations/pushup.json';
    }
    if (lower.contains('squat')) {
      return 'assets/animations/squat.json';
    }
    if (lower.contains('sit-up') || lower.contains('situp') || lower.contains('crunch')) {
      return 'assets/animations/situp.json';
    }
    if (lower.contains('plank')) {
      return 'assets/animations/plank.json';
    }
    if (lower.contains('lunge')) {
      return 'assets/animations/lunges.json';
    }
    if (lower.contains('leg')) {
      return 'assets/animations/leg_raises.json';
    }
    return null;
  }
}

/// Custom painter to simulate skeletal landmark nodes in light theme
class _PoseSkeletonPainter extends CustomPainter {
  final double pulseFactor;
  final String exerciseName;

  _PoseSkeletonPainter({
    required this.pulseFactor,
    required this.exerciseName,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final paintLine = Paint()
      ..color = const Color(0xFF00D09E)
      ..strokeWidth = 2.0
      ..style = PaintingStyle.stroke;

    final paintNode = Paint()
      ..color = const Color(0xFF00A87A)
      ..style = PaintingStyle.fill;

    final scale = (size.height / 320).clamp(0.65, 1.0);
    final cx = size.width / 2;
    final cy = size.height * 0.45;

    // Simulated skeletal landmarks
    final head = Offset(cx, cy - 60 * scale);
    final neck = Offset(cx, cy - 30 * scale);
    final leftShoulder = Offset(cx - 40 * scale, cy - 20 * scale);
    final rightShoulder = Offset(cx + 40 * scale, cy - 20 * scale);
    final leftElbow = Offset(cx - 65 * scale, cy + 10 * scale);
    final rightElbow = Offset(cx + 65 * scale, cy + 10 * scale);
    final leftWrist = Offset(cx - 75 * scale, cy + 35 * scale);
    final rightWrist = Offset(cx + 75 * scale, cy + 35 * scale);

    final midHip = Offset(cx, cy + 50 * scale);
    final leftHip = Offset(cx - 28 * scale, cy + 50 * scale);
    final rightHip = Offset(cx + 28 * scale, cy + 50 * scale);
    final leftKnee = Offset(cx - 32 * scale, cy + 110 * scale);
    final rightKnee = Offset(cx + 32 * scale, cy + 110 * scale);
    final leftAnkle = Offset(cx - 35 * scale, cy + 160 * scale);
    final rightAnkle = Offset(cx + 35 * scale, cy + 160 * scale);

    // Draw torso & limbs
    canvas.drawLine(head, neck, paintLine);
    canvas.drawLine(leftShoulder, rightShoulder, paintLine);
    canvas.drawLine(neck, midHip, paintLine);
    canvas.drawLine(leftShoulder, leftElbow, paintLine);
    canvas.drawLine(leftElbow, leftWrist, paintLine);
    canvas.drawLine(rightShoulder, rightElbow, paintLine);
    canvas.drawLine(rightElbow, rightWrist, paintLine);

    canvas.drawLine(leftHip, leftKnee, paintLine);
    canvas.drawLine(leftKnee, leftAnkle, paintLine);
    canvas.drawLine(rightHip, rightKnee, paintLine);
    canvas.drawLine(rightKnee, rightAnkle, paintLine);

    // Draw landmark joints
    final points = [
      head, neck, leftShoulder, rightShoulder,
      leftElbow, rightElbow, leftWrist, rightWrist,
      leftHip, rightHip, leftKnee, rightKnee, leftAnkle, rightAnkle,
    ];

    for (final p in points) {
      canvas.drawCircle(p, 4.0, paintNode);
    }
  }

  @override
  bool shouldRepaint(covariant _PoseSkeletonPainter oldDelegate) {
    return oldDelegate.pulseFactor != pulseFactor || oldDelegate.exerciseName != exerciseName;
  }
}
