import 'dart:async';
import 'dart:io';
import 'package:camera/camera.dart';
import 'package:flutter/foundation.dart' show kDebugMode;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:lottie/lottie.dart';
import '../../../core/constants/app_colors.dart';
import '../../../core/navigation/slide_page_route.dart';
import '../../dashboard/domain/workout_plan_model.dart';
import '../../pose_detection/data/camera_image_converter.dart';
import '../../pose_detection/data/mlkit_pose_detector.dart';
import '../../pose_detection/domain/exercise_pose_analyzer.dart';
import '../../pose_detection/domain/mediapipe_pose_detector.dart';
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
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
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

  // Real Camera + ML Kit Pose Detection State (UC-09)
  _CameraPipelineState _cameraState = _CameraPipelineState.initializing;
  List<CameraDescription> _cameras = const [];
  int _selectedCameraIndex = 0;
  CameraController? _cameraController;
  MlKitPoseDetector? _poseDetector;
  late final ExercisePoseAnalyzer _poseAnalyzer;
  bool _isProcessingFrame = false;
  bool _isDisposed = false;
  DateTime _lastProcessedFrameAt = DateTime.fromMillisecondsSinceEpoch(0);
  DateTime? _lastPlankHoldAt;
  List<LandmarkPoint> _latestLandmarks = const [];
  Size _latestImageSize = Size.zero;
  String _poseFeedback = 'Show full body in camera view';
  bool _isHoldingPlankForm = false;
  bool _showDebugManualControls = false;
  double? _primaryAngle;

  bool get _hasFreshPlankHold {
    if (!_isHoldingPlankForm || _lastPlankHoldAt == null) return false;
    return DateTime.now().difference(_lastPlankHoldAt!) <=
        const Duration(milliseconds: 1200);
  }

  bool get _shouldShowManualActionButton =>
      _cameraState == _CameraPipelineState.fallbackSimulation ||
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

    if (widget.initialExerciseIndex > 0 &&
        widget.initialExerciseIndex < _exercises.length) {
      _currentExerciseIndex = widget.initialExerciseIndex;
    }
    _currentSet = widget.initialSetIndex.clamp(1, _totalSets);
    _totalElapsedSeconds = widget.initialElapsedSeconds;
    _sessionTotalReps = widget.initialTotalReps;
    _restSecondsRemaining = _defaultRestSeconds;

    _poseAnalyzer = ExercisePoseAnalyzer(exerciseName: _currentExerciseName);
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
    _pulseController.dispose();
    unawaited(_disposeCameraPipeline());
    super.dispose();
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
      final cameras = _cameras.isNotEmpty ? _cameras : await availableCameras();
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
        final frontIdx = cameras.indexWhere(
          (c) => c.lensDirection == CameraLensDirection.front,
        );
        _selectedCameraIndex = frontIdx >= 0 ? frontIdx : 0;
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
      });
    } on CameraException catch (e) {
      if (_isDisposed || !mounted) return;
      final code = e.code.toLowerCase();
      if (code.contains('accessdenied') || code.contains('permission')) {
        setState(() {
          _cameraState = _CameraPipelineState.permissionDenied;
        });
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
    setState(() {
      _latestLandmarks = const [];
      _isHoldingPlankForm = false;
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
    if (now.difference(_lastProcessedFrameAt).inMilliseconds < 65) {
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

      final analysis = _poseAnalyzer.analyze(poseResult, now: now);

      setState(() {
        _latestLandmarks = poseResult.landmarks;
        _latestImageSize = converted.uprightImageSize;
        _poseFeedback = analysis.feedbackMessage;
        _isHoldingPlankForm = analysis.isHoldingForm;
        _lastPlankHoldAt = analysis.isHoldingForm ? now : null;
        _primaryAngle = analysis.primaryAngle;
      });

      if (analysis.repIncremented && !_isTimedExercise) {
        HapticFeedback.lightImpact();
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
        unawaited(_pauseCameraPreviewSafely());
      }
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
    } else if (name.contains('squat') || name.contains('sit-up') || name.contains('leg raises')) {
      _isTimedExercise = false;
      _targetReps = 15;
    } else {
      _isTimedExercise = false;
      _targetReps = 12;
    }
    _currentReps = 0;
    _latestLandmarks = const [];
    _isHoldingPlankForm = false;
    _lastPlankHoldAt = null;
    _primaryAngle = null;
    _poseFeedback = ExercisePoseAnalyzer.initialPromptFor(_currentExerciseName);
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
      unawaited(_pauseCameraPreviewSafely());
    } else {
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

  // UC-09 Exception Flow: Camera denied or unavailable on device
  Widget _buildCameraPermissionDeniedView({bool isUnavailable = false}) {
    return Center(
      key: ValueKey(
        isUnavailable ? 'camera_unavailable_view' : 'camera_permission_denied_view',
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 24),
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
                isUnavailable ? 'Kamera Tidak Tersedia' : 'Akses Kamera Diperlukan',
                textAlign: TextAlign.center,
                style: const TextStyle(
                  fontSize: 19,
                  fontWeight: FontWeight.w800,
                  color: AppColors.textMain,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                isUnavailable
                    ? 'Kamera diperlukan untuk validasi pose latihan. Pastikan tidak dipakai aplikasi lain lalu coba lagi.'
                    : 'Izinkan akses kamera untuk memulai latihan.',
                textAlign: TextAlign.center,
                style: const TextStyle(
                  fontSize: 13,
                  color: AppColors.textMuted,
                  height: 1.4,
                ),
              ),
              const SizedBox(height: 22),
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
                    isUnavailable ? 'Coba Lagi' : 'Izinkan Akses Kamera',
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
                  'Kembali',
                  style: TextStyle(
                    color: AppColors.textMuted,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ],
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
      child: FittedBox(
        fit: BoxFit.cover,
        clipBehavior: Clip.hardEdge,
        child: SizedBox(
          width: uprightPreview.width,
          height: uprightPreview.height,
          child: CameraPreview(
            controller,
            child: CustomPaint(
              painter: LivePoseSkeletonPainter(
                landmarks: _latestLandmarks,
                imageSize: _latestImageSize == Size.zero
                    ? uprightPreview
                    : _latestImageSize,
                mirrorHorizontally: isFrontCamera,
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

  // 1. COUNTDOWN PHASE (Light Theme sesuai SDD with Animated Preview)
  Widget _buildCountdownPhase() {
    final lottieAsset = _getExerciseLottieAsset(_currentExerciseName);

    return Stack(
      key: const ValueKey('countdown_view'),
      children: [
        Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 20),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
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
                const SizedBox(height: 18),
                Container(
                  width: 120,
                  height: 120,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: Colors.white,
                    border: Border.all(color: AppColors.primary, width: 2.5),
                  ),
                  alignment: Alignment.center,
                  child: Text(
                    '$_countdownSeconds',
                    style: const TextStyle(
                      fontSize: 54,
                      fontWeight: FontWeight.w900,
                      color: AppColors.primary,
                    ),
                  ),
                ),
                const SizedBox(height: 18),
                const Text(
                  'Starting with:',
                  style: TextStyle(fontSize: 13, color: AppColors.textMuted, fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 4),
                Text(
                  _currentExerciseName,
                  style: const TextStyle(
                    fontSize: 20,
                    fontWeight: FontWeight.w800,
                    color: AppColors.textMain,
                  ),
                ),
                const SizedBox(height: 8),
                _buildCameraGuideBadge(_currentExerciseName),
                const SizedBox(height: 12),

                // Enlarged borderless Lottie animation
                SizedBox(
                  height: 200,
                  child: lottieAsset != null
                      ? Lottie.asset(
                          lottieAsset,
                          fit: BoxFit.contain,
                          repeat: true,
                          errorBuilder: (context, error, stackTrace) => Center(
                            child: Icon(_getExerciseIcon(_currentExerciseName), size: 56, color: AppColors.primary),
                          ),
                        )
                      : Center(
                          child: Icon(_getExerciseIcon(_currentExerciseName), size: 56, color: AppColors.primary),
                        ),
                ),
              ],
            ),
          ),
        ),
        if (_isPaused) _buildPauseOverlay(),
      ],
    );
  }

  // 2. ACTIVE WORKOUT PHASE (Clean Light Theme per SDD AppColors)
  Widget _buildActiveWorkoutPhase() {
    return Stack(
      key: const ValueKey('active_workout_view'),
      children: [
        Column(
          children: [
            // TOP BAR: Navigation, Progress, Pause & Cancel
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
              decoration: const BoxDecoration(
                color: AppColors.background,
                border: Border(bottom: BorderSide(color: Color(0xFFEEF2F0))),
              ),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  IconButton(
                    onPressed: _showExitOptionsDialog,
                    icon: const Icon(Icons.arrow_back_rounded, color: AppColors.textMain, size: 24),
                    tooltip: 'Back',
                  ),
                  Column(
                    children: [
                      Text(
                        'Day ${widget.dayPlan.dayNumber} • ${widget.dayPlan.category}',
                        style: const TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w800,
                          color: AppColors.textMain,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        _totalSets > 1
                            ? 'Set $_currentSet/$_totalSets • Exercise ${_currentExerciseIndex + 1} of ${_exercises.length}'
                            : 'Exercise ${_currentExerciseIndex + 1} of ${_exercises.length}',
                        style: const TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: AppColors.textMuted,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(width: 48),
                ],
              ),
            ),

            // LIVE CAMERA / POSE TRACKING VIEWPORT (Clean Canvas Card)
            Expanded(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(18, 14, 18, 14),
                child: Container(
                  width: double.infinity,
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

                        // AI Tracker Status Pill (Top Left inside viewport)
                        Positioned(
                          top: 14,
                          left: 14,
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              GestureDetector(
                                key: const Key('ai_tracker_debug_toggle'),
                                onTap: _toggleDebugManualControls,
                                child: Container(
                                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                                  decoration: BoxDecoration(
                                    color: _showDebugManualControls && kDebugMode
                                        ? const Color(0xFFFEF3C7)
                                        : const Color(0xFFE8F9F3),
                                    borderRadius: BorderRadius.circular(20),
                                    border: Border.all(
                                      color: _showDebugManualControls && kDebugMode
                                          ? const Color(0xFFF59E0B)
                                          : const Color(0xFFBCEBDC),
                                    ),
                                  ),
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Container(
                                        width: 8,
                                        height: 8,
                                        decoration: BoxDecoration(
                                          color: _showDebugManualControls && kDebugMode
                                              ? const Color(0xFFD97706)
                                              : AppColors.primary,
                                          shape: BoxShape.circle,
                                        ),
                                      ),
                                      const SizedBox(width: 6),
                                      Text(
                                        _showDebugManualControls && kDebugMode
                                            ? 'AI Pose Tracker Active (Debug)'
                                            : 'AI Pose Tracker Active',
                                        style: TextStyle(
                                          color: _showDebugManualControls && kDebugMode
                                              ? const Color(0xFFB45309)
                                              : const Color(0xFF007A58),
                                          fontSize: 11,
                                          fontWeight: FontWeight.w700,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                              const SizedBox(height: 6),
                              _buildCameraGuideBadge(_currentExerciseName, compact: true),
                              if (_cameraState == _CameraPipelineState.active) ...[
                                const SizedBox(height: 6),
                                Container(
                                  constraints: const BoxConstraints(maxWidth: 215),
                                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                                  decoration: BoxDecoration(
                                    color: Colors.white.withValues(alpha: 0.9),
                                    borderRadius: BorderRadius.circular(14),
                                    border: Border.all(color: AppColors.border),
                                  ),
                                  child: Text(
                                    _primaryAngle != null
                                        ? '$_poseFeedback (${_primaryAngle!.round()}°)'
                                        : _poseFeedback,
                                    style: TextStyle(
                                      color: _isHoldingPlankForm
                                          ? const Color(0xFF007A58)
                                          : AppColors.textMain,
                                      fontSize: 11,
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),

                        // Stopwatch Duration & Camera Switch (Top Right inside viewport)
                        Positioned(
                          top: 14,
                          right: 14,
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              if (_cameraState == _CameraPipelineState.active &&
                                  _cameras.length > 1) ...[
                                GestureDetector(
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
                                const SizedBox(width: 6),
                              ],
                              Container(
                                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                                decoration: BoxDecoration(
                                  color: Colors.white.withValues(alpha: 0.92),
                                  borderRadius: BorderRadius.circular(20),
                                  border: Border.all(color: AppColors.border),
                                ),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    const Icon(Icons.timer_outlined, color: AppColors.textMain, size: 14),
                                    const SizedBox(width: 4),
                                    Text(
                                      _formatDuration(_totalElapsedSeconds),
                                      style: const TextStyle(
                                        color: AppColors.textMain,
                                        fontSize: 12,
                                        fontWeight: FontWeight.w700,
                                        fontFeatures: [FontFeature.tabularFigures()],
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                        ),

                        // Center Exercise Name & Big Rep Counter Card
                        Positioned(
                          bottom: 16,
                          left: 16,
                          right: 16,
                          child: Container(
                            padding: const EdgeInsets.symmetric(vertical: 16, horizontal: 16),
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
                                  style: const TextStyle(
                                    color: AppColors.textMain,
                                    fontSize: 20,
                                    fontWeight: FontWeight.w800,
                                  ),
                                ),
                                const SizedBox(height: 6),
                                if (_isTimedExercise) ...[
                                  Row(
                                    mainAxisAlignment: MainAxisAlignment.center,
                                    children: [
                                      Text(
                                        '${_timedSecondsRemaining}s',
                                        style: TextStyle(
                                          color: _cameraState == _CameraPipelineState.active &&
                                                  !_isHoldingPlankForm
                                              ? const Color(0xFFD97706)
                                              : AppColors.primary,
                                          fontSize: 36,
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
                                            ? 'HOLDING • Timer running'
                                            : 'PAUSED • Hold valid plank form',
                                        style: TextStyle(
                                          color: _isHoldingPlankForm
                                              ? const Color(0xFF007A58)
                                              : const Color(0xFFB45309),
                                          fontSize: 11,
                                          fontWeight: FontWeight.w700,
                                        ),
                                      ),
                                    ),
                                  ],
                                ]
                                else
                                  Row(
                                    mainAxisAlignment: MainAxisAlignment.center,
                                    children: [
                                      Text(
                                        '$_currentReps',
                                        style: const TextStyle(
                                          color: AppColors.primary,
                                          fontSize: 40,
                                          fontWeight: FontWeight.w900,
                                        ),
                                      ),
                                      const SizedBox(width: 8),
                                      Text(
                                        '/ $_targetReps Reps',
                                        style: const TextStyle(
                                          color: AppColors.textMuted,
                                          fontSize: 16,
                                          fontWeight: FontWeight.w700,
                                        ),
                                      ),
                                    ],
                                  ),
                              ],
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),

            // INTERACTIVE ACTION / FALLBACK BUTTON (Headless tests or explicit Debug toggle)
            if (_shouldShowManualActionButton)
              Padding(
                padding: const EdgeInsets.fromLTRB(18, 0, 18, 16),
                child: SizedBox(
                  width: double.infinity,
                  height: 52,
                  child: ElevatedButton.icon(
                    onPressed: _incrementRep,
                    icon: Icon(
                      _isTimedExercise ? Icons.fast_forward_rounded : Icons.add_circle_outline_rounded,
                      size: 20,
                    ),
                    label: Text(
                      _cameraState == _CameraPipelineState.fallbackSimulation
                          ? (_isTimedExercise
                              ? 'Complete Plank'
                              : '+1 Rep (Tap / Detected)')
                          : (_isTimedExercise
                              ? 'Complete Plank (Debug)'
                              : 'Manual +1 Rep (Debug)'),
                      style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w800),
                    ),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: AppColors.primary,
                      foregroundColor: Colors.white,
                      elevation: 0,
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
                    ),
                  ),
                ),
              )
            else
              const SizedBox(height: 14),
          ],
        ),

        // UC-10: PAUSE OVERLAY (Modal Light Theme)
        if (_isPaused) _buildPauseOverlay(),
      ],
    );
  }

  // UC-10: Reusable Pause Overlay Modal
  Widget _buildPauseOverlay() {
    return Container(
      color: Colors.black.withOpacity(0.4),
      child: Center(
        child: Container(
          margin: const EdgeInsets.all(28),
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
        Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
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
                const SizedBox(height: 16),

                // Circular Timer
                Container(
                  width: 120,
                  height: 120,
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
                        '$_restSecondsRemaining',
                        style: const TextStyle(
                          fontSize: 42,
                          fontWeight: FontWeight.w900,
                          color: AppColors.primary,
                          height: 1.1,
                        ),
                      ),
                      const Text(
                        'SECONDS',
                        style: TextStyle(
                          fontSize: 10,
                          fontWeight: FontWeight.w700,
                          letterSpacing: 1.2,
                          color: AppColors.textMuted,
                        ),
                      ),
                    ],
                  ),
                ),

                const SizedBox(height: 18),
                const Text(
                  'Next Up:',
                  style: TextStyle(fontSize: 13, color: AppColors.textMuted, fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 4),
                Text(
                  nextExercise,
                  style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w800, color: AppColors.textMain),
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
                const SizedBox(height: 12),

                // Enlarged borderless Lottie animation
                SizedBox(
                  height: 200,
                  child: lottieAsset != null
                      ? Lottie.asset(
                          lottieAsset,
                          fit: BoxFit.contain,
                          repeat: true,
                          errorBuilder: (context, error, stackTrace) => Center(
                            child: Icon(_getExerciseIcon(nextExercise), size: 56, color: AppColors.primary),
                          ),
                        )
                      : Center(
                          child: Icon(_getExerciseIcon(nextExercise), size: 56, color: AppColors.primary),
                        ),
                ),

                const SizedBox(height: 24),

                // Balanced Side-by-Side Action Buttons (Clean, equal width, no redundant icon)
                Row(
                  children: [
                    // +20s Button (Left side, equal width, clean text, no duplicate icon)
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
                            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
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
                    // Skip Rest Button (Right side, equal width, solid emerald, balanced)
                    Expanded(
                      child: SizedBox(
                        height: 50,
                        child: ElevatedButton(
                          onPressed: _skipRest,
                          style: ElevatedButton.styleFrom(
                            backgroundColor: AppColors.primary,
                            foregroundColor: Colors.white,
                            elevation: 0,
                            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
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
                ),
              ],
            ),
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
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 24),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            // Celebration Flame Badge
            Container(
              width: 90,
              height: 90,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: const Color(0xFFFFF3ED),
                border: Border.all(color: const Color(0xFFFFD7C2), width: 2),
              ),
              child: const Icon(Icons.local_fire_department_rounded, size: 52, color: AppColors.flameRed),
            ),
            const SizedBox(height: 20),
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
              style: const TextStyle(fontSize: 13, color: AppColors.textMuted),
            ),

            const SizedBox(height: 28),

            // Performance Metrics Card (Without calorie estimation per user request)
            Container(
              padding: const EdgeInsets.symmetric(vertical: 20, horizontal: 16),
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
                  Container(width: 1, height: 40, color: const Color(0xFFEEF2F0)),
                  _buildSummaryMetric(
                    icon: Icons.fitness_center_rounded,
                    label: 'Exercises',
                    value: '${_exercises.length * _totalSets}',
                  ),
                  Container(width: 1, height: 40, color: const Color(0xFFEEF2F0)),
                  _buildSummaryMetric(
                    icon: Icons.whatshot_rounded,
                    label: 'Streak Status',
                    value: '+1 Day',
                    valueColor: AppColors.primary,
                  ),
                ],
              ),
            ),

            const SizedBox(height: 32),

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
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
                  elevation: 0,
                ),
                child: const Text(
                  'Complete Workout',
                  style: TextStyle(fontSize: 15, fontWeight: FontWeight.w800),
                ),
              ),
            ),
          ],
        ),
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

    final cx = size.width / 2;
    final cy = size.height * 0.45;

    // Simulated skeletal landmarks
    final head = Offset(cx, cy - 60);
    final neck = Offset(cx, cy - 30);
    final leftShoulder = Offset(cx - 40, cy - 20);
    final rightShoulder = Offset(cx + 40, cy - 20);
    final leftElbow = Offset(cx - 65, cy + 10);
    final rightElbow = Offset(cx + 65, cy + 10);
    final leftWrist = Offset(cx - 75, cy + 35);
    final rightWrist = Offset(cx + 75, cy + 35);

    final midHip = Offset(cx, cy + 50);
    final leftHip = Offset(cx - 28, cy + 50);
    final rightHip = Offset(cx + 28, cy + 50);
    final leftKnee = Offset(cx - 32, cy + 110);
    final rightKnee = Offset(cx + 32, cy + 110);
    final leftAnkle = Offset(cx - 35, cy + 160);
    final rightAnkle = Offset(cx + 35, cy + 160);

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
