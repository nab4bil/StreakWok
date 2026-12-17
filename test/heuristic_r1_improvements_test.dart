import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:streakwok/core/services/camera_permission_helper.dart';
import 'package:streakwok/core/utils/group_validation.dart';
import 'package:streakwok/features/dashboard/domain/workout_plan_model.dart';
import 'package:streakwok/features/dashboard/presentation/dashboard_screen.dart';
import 'package:streakwok/features/group/presentation/group_screen.dart';
import 'package:streakwok/features/pose_detection/domain/exercise_pose_analyzer.dart';
import 'package:streakwok/features/pose_detection/domain/mediapipe_pose_detector.dart';
import 'package:streakwok/features/profile/presentation/profile_screen.dart';
import 'package:streakwok/features/workout_session/presentation/workout_session_screen.dart';

void main() {
  group('Heuristic R1 - Pose Tracking Status & Workout Controls', () {
    test('ExercisePoseAnalyzer reports honest noPerson, poorFramingOrLighting, and bodyDetected states', () {
      final analyzer = ExercisePoseAnalyzer(exerciseName: 'Squat');
      final now = DateTime(2026, 12, 17, 10, 0);

      final noPerson = analyzer.analyze(
        PoseLandmarkResult(
          landmarks: const [],
          confidenceScore: 0.0,
          detectedPersonCount: 0,
          timestamp: now,
        ),
        now: now,
      );
      expect(noPerson.trackingStatus, PoseTrackingStatus.noPerson);

      // Only shoulders visible -> body cut off / poor framing
      final cutOff = analyzer.analyze(
        PoseLandmarkResult(
          landmarks: [
            LandmarkPoint(id: 11, x: 200, y: 100, z: 0, visibility: 0.9),
            LandmarkPoint(id: 12, x: 240, y: 100, z: 0, visibility: 0.9),
          ],
          confidenceScore: 0.9,
          detectedPersonCount: 1,
          timestamp: now.add(const Duration(milliseconds: 100)),
        ),
        now: now.add(const Duration(milliseconds: 100)),
      );
      expect(cutOff.trackingStatus, PoseTrackingStatus.poorFramingOrLighting);

      // Full upright side body visible -> bodyDetected
      final fullBody = analyzer.analyze(
        PoseLandmarkResult(
          landmarks: [
            LandmarkPoint(id: 11, x: 200, y: 100, z: 0, visibility: 0.95),
            LandmarkPoint(id: 23, x: 200, y: 200, z: 0, visibility: 0.95),
            LandmarkPoint(id: 25, x: 200, y: 300, z: 0, visibility: 0.95),
            LandmarkPoint(id: 27, x: 200, y: 400, z: 0, visibility: 0.95),
          ],
          confidenceScore: 0.95,
          detectedPersonCount: 1,
          timestamp: now.add(const Duration(milliseconds: 200)),
        ),
        now: now.add(const Duration(milliseconds: 200)),
      );
      expect(fullBody.trackingStatus, PoseTrackingStatus.bodyDetected);
    });

    testWidgets('Permanent camera permission denial displays Open App Settings button and invokes native settings', (tester) async {
      const cameraChannel = MethodChannel('plugins.flutter.io/camera');
      bool settingsOpened = false;

      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(cameraChannel, (call) async {
        if (call.method == 'availableCameras') {
          throw PlatformException(
            code: 'CameraAccessDenied',
            message: 'Permission denied permanently',
          );
        }
        return null;
      });
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(CameraPermissionHelper.channel, (call) async {
        if (call.method == 'checkCameraPermissionState') {
          return 'permanentlyDenied';
        }
        if (call.method == 'openAppSettings') {
          settingsOpened = true;
          return true;
        }
        return true;
      });
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(cameraChannel, null);
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(CameraPermissionHelper.channel, null);
      });

      const plan = WorkoutDayPlan(
        dayNumber: 1,
        isRestDay: false,
        category: 'Upper & Core',
        exerciseNames: ['Push-up'],
      );

      await tester.pumpWidget(
        const MaterialApp(
          home: WorkoutSessionScreen(
            dayPlan: plan,
            userName: 'Tester',
            enableLiveCamera: true,
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      expect(find.text('Camera Permission Blocked'), findsOneWidget);
      expect(find.byKey(const Key('open_app_settings_btn')), findsOneWidget);

      await tester.tap(find.byKey(const Key('open_app_settings_btn')));
      await tester.pump();
      expect(settingsOpened, isTrue);
    });

    testWidgets('Fallback dialog lets user skip an exercise with confirmation, and ? button opens Help & FAQ', (tester) async {
      const plan = WorkoutDayPlan(
        dayNumber: 1,
        isRestDay: false,
        category: 'Upper & Core',
        exerciseNames: ['Push-up', 'Plank'],
      );

      await tester.pumpWidget(
        const MaterialApp(
          home: WorkoutSessionScreen(
            dayPlan: plan,
            userName: 'Tester',
            enableLiveCamera: false,
          ),
        ),
      );
      await tester.pump(const Duration(seconds: 4));
      await tester.pump(const Duration(milliseconds: 500));

      // Tap Help icon (?) -> navigates to Help & FAQ
      await tester.tap(find.byKey(const Key('workout_help_btn')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text('Help & FAQ'), findsOneWidget);
      expect(find.text('Camera & Framing Guide'), findsOneWidget);

      // Navigate back to active workout
      await tester.pageBack();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      // Open fallback dialog and skip exercise 1 -> enters Rest Interval before Plank
      await tester.tap(find.byKey(const Key('workout_fallback_btn')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byKey(const Key('workout_fallback_dialog')), findsOneWidget);
      expect(find.byKey(const Key('confirm_manual_mode_btn')), findsOneWidget);
      expect(find.byKey(const Key('confirm_skip_exercise_btn')), findsOneWidget);

      await tester.tap(find.byKey(const Key('confirm_skip_exercise_btn')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      expect(find.text('REST INTERVAL'), findsOneWidget);
      expect(find.text('Plank'), findsOneWidget);
    });
  });

  group('Heuristic R1 - Dashboard Streak Status, Member Badges & Full List Modal', () {
    testWidgets('Dashboard shows explicit streak status, Done/Not yet badges, and opens full member sheet on tap', (tester) async {
      final members = [
        GroupMemberItem(
          id: '1',
          initials: 'AL',
          name: 'Alex',
          role: 'Leader',
          isLeader: true,
          isDone: true,
        ),
        GroupMemberItem(
          id: '2',
          initials: 'BR',
          name: 'Budi',
          role: 'Member',
          isLeader: false,
          isDone: false,
        ),
        GroupMemberItem(
          id: '3',
          initials: 'CI',
          name: 'Cici',
          role: 'Member',
          isLeader: false,
          isDone: true,
        ),
        GroupMemberItem(
          id: '4',
          initials: 'DI',
          name: 'Dina',
          role: 'Member',
          isLeader: false,
          isDone: false,
        ),
      ];

      await tester.pumpWidget(
        MaterialApp(
          home: DashboardScreen(
            userName: 'Alex',
            hasGroup: true,
            groupName: 'Morning Squad',
            isLeader: true,
            isUserCompleted: true,
            streakDays: 7,
            groupMembers: members,
            isGroupStreakLit: false,
            isPastDeadline: false,
            isRestoreDeadlineExpired: false,
            onToggleWorkout: () {},
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Explicit status text + Done / Not yet badges + overflow tap prompt
      expect(find.text('Streak: Waiting on teammates'), findsOneWidget);
      expect(find.text('Done'), findsWidgets);
      expect(find.text('Not yet'), findsWidgets);
      expect(find.text('+1 more • Tap to see all'), findsOneWidget);

      // Tap member list area -> opens full member sheet displaying 4th member Dina
      await tester.tap(find.byKey(const Key('dashboard_members_tap_area')));
      await tester.pumpAndSettle();
      expect(find.text('2 of 4 finished today'), findsOneWidget);
      expect(find.text('Dina'), findsOneWidget);

      // Close sheet and tap ? streak help icon -> opens Help & FAQ
      Navigator.of(tester.element(find.text('Dina'))).pop();
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('dashboard_streak_help_btn')));
      await tester.pumpAndSettle();
      expect(find.text('Help & FAQ'), findsOneWidget);
      expect(find.text('Streak & Group Rules'), findsOneWidget);
    });
  });

  group('Heuristic R1 - Group Validation, Rules Summary & Profile Cleanliness', () {
    test('GroupInputValidator enforces 7-character WOK-123 code and rejects legacy debug presets', () {
      expect(GroupInputValidator.validateInviteCode('WOK-123'), isNull);
      expect(GroupInputValidator.validateInviteCode('wok-905'), isNull);
      expect(GroupInputValidator.validateInviteCode('FULL99'), isNotNull);
      expect(GroupInputValidator.validateInviteCode('WAIT07'), isNotNull);
      expect(GroupInputValidator.validateInviteCode('WOK123'), isNotNull);
      expect(GroupInputValidator.validateGroupName('A'), isNotNull);
      expect(GroupInputValidator.validateGroupName('Morning Squad'), isNull);
    });

    testWidgets('GroupScreen displays upfront streak rules near Restore Streak button and explicit status banner', (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: GroupScreen(
              userName: 'Alex',
              hasGroup: true,
              groupName: 'Morning Squad',
              isLeader: true,
              isUserCompleted: true,
              isPastDeadline: true,
              initialRestoresLeft: 2,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('group_streak_status_banner')), findsOneWidget);
      expect(find.text('Streak: Needs Restore'), findsOneWidget);
      expect(find.byKey(const Key('restore_rules_summary_box')), findsOneWidget);
      expect(find.textContaining('Restore before 1:00 PM'), findsOneWidget);
      expect(find.textContaining('2/3 monthly saves left'), findsOneWidget);
    });

    testWidgets('ProfileScreen moves technical engine info to About App and exposes Help & FAQ', (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: ProfileScreen(
            userName: 'Alex',
            userEmail: 'alex@example.com',
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Technical jargon removed from main Profile screen
      expect(find.text('Preferences & Engine'), findsNothing);
      expect(find.text('MediaPipe Native Engine'), findsNothing);
      expect(find.text('1.0.0 (IPPL Milestone)'), findsNothing);

      // Help & FAQ works
      expect(find.byKey(const Key('profile_help_faq_btn')), findsOneWidget);
      await tester.tap(find.byKey(const Key('profile_help_faq_btn')));
      await tester.pumpAndSettle();
      expect(find.text('Help & FAQ'), findsOneWidget);
      await tester.pageBack();
      await tester.pumpAndSettle();

      // About StreakWok works
      final aboutBtn = find.byKey(const Key('profile_about_app_btn'));
      expect(aboutBtn, findsOneWidget);
      await tester.ensureVisible(aboutBtn);
      await tester.pumpAndSettle();
      await tester.tap(aboutBtn);
      await tester.pumpAndSettle();
      expect(find.text('About StreakWok'), findsOneWidget);
      expect(find.text('Version 1.0.0'), findsOneWidget);
    });
  });
}
