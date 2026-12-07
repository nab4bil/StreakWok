import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:streakwok/features/auth/presentation/login_screen.dart';
import 'package:streakwok/features/dashboard/domain/workout_plan_model.dart';
import 'package:streakwok/features/dashboard/presentation/dashboard_screen.dart';
import 'package:streakwok/features/navigation/main_navigation_screen.dart';
import 'package:streakwok/features/workout_session/presentation/workout_session_screen.dart';

void main() {
  void setLandscapeViewport(WidgetTester tester, {Size size = const Size(915, 411)}) {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
  }

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  testWidgets('LoginScreen renders split layout cleanly on landscape phone viewport', (
    tester,
  ) async {
    setLandscapeViewport(tester);

    await tester.pumpWidget(
      const MaterialApp(home: LoginScreen()),
    );
    await tester.pumpAndSettle();

    expect(find.text('Real-Time Camera Validation'), findsOneWidget);
    expect(find.text('Group Workout Streak'), findsOneWidget);
    expect(find.text('Continue with Google'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('DashboardScreen renders 2-column layout without overflow on landscape', (
    tester,
  ) async {
    setLandscapeViewport(tester);

    await tester.pumpWidget(
      MaterialApp(
        home: DashboardScreen(
          userName: 'ihyal',
          hasGroup: true,
          groupName: 'Komunitas Olahraga Pagi Sangat Panjang Sekali',
          isLeader: true,
          isUserCompleted: false,
          streakDays: 5,
          onToggleWorkout: () {},
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Workout Plan'), findsOneWidget);
    expect(find.text('START'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('MainNavigationScreen tabs navigate cleanly on compact 800x360 landscape', (
    tester,
  ) async {
    setLandscapeViewport(tester, size: const Size(800, 360));

    await tester.pumpWidget(
      const MaterialApp(
        home: MainNavigationScreen(
          userName: 'Tester',
          userEmail: 'tester@streakwok.id',
        ),
      ),
    );
    await tester.pumpAndSettle();

    for (final tab in ['Group', 'Reports', 'Me', 'Plan']) {
      await tester.tap(find.text(tab).last);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets('WorkoutSessionScreen all phases render cleanly on 915x411 landscape', (
    tester,
  ) async {
    setLandscapeViewport(tester);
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

    // Countdown phase
    expect(find.text('GET READY!'), findsOneWidget);
    await tester.pump(const Duration(seconds: 4));
    await tester.pump(const Duration(milliseconds: 500));

    // Active workout phase (split landscape)
    expect(find.text('Push-up'), findsOneWidget);
    expect(find.text('AI Pose Tracker Active'), findsOneWidget);

    final repBtn = find.text('+1 Rep (Tap / Detected)');
    for (int i = 0; i < 12; i++) {
      await tester.tap(repBtn);
      await tester.pump();
    }
    await tester.pump(const Duration(milliseconds: 350));

    // Rest phase
    expect(find.text('REST INTERVAL'), findsOneWidget);
    await tester.tap(find.text('Skip Rest'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));

    // Exercise 2 -> Summary
    await tester.tap(find.text('Complete Plank'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));

    expect(find.text('Workout Completed!'), findsOneWidget);
    expect(find.text('Complete Workout'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
