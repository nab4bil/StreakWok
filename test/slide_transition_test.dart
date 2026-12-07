import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:streakwok/core/navigation/slide_page_route.dart';
import 'package:streakwok/features/group/presentation/group_screen.dart';
import 'package:streakwok/features/history/presentation/history_screen.dart';
import 'package:streakwok/features/navigation/main_navigation_screen.dart';
import 'package:streakwok/features/profile/presentation/profile_screen.dart';

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  testWidgets('SlidePageRoute animates pushed page with SlideTransition', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: ElevatedButton(
              onPressed: () {
                Navigator.push(
                  context,
                  SlidePageRoute(
                    builder: (_) => const Scaffold(
                      body: Center(child: Text('Second Page')),
                    ),
                  ),
                );
              },
              child: const Text('Go'),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('Go'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    expect(find.byType(SlideTransition), findsWidgets);
    final midTransitionCenter = tester.getCenter(find.text('Second Page'));
    expect(midTransitionCenter.dx, greaterThan(400));

    await tester.pumpAndSettle();
    expect(tester.getCenter(find.text('Second Page')).dx, closeTo(400, 1.0));
  });

  testWidgets('MainNavigationScreen slides between tabs using PageView', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 2.625;
    addTearDown(() => tester.view.resetPhysicalSize());

    await tester.pumpWidget(
      const MaterialApp(
        home: MainNavigationScreen(
          userName: 'Tester',
          userEmail: 'tester@streakwok.id',
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byType(PageView), findsOneWidget);

    // Tap Group tab and inspect mid-slide offset before settling
    await tester.tap(find.text('Group').last);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.byType(GroupScreen), findsOneWidget);

    await tester.pumpAndSettle();

    // Tap Me tab (jumping non-adjacent tabs slides cleanly without crashing)
    await tester.tap(find.text('Me').last);
    await tester.pumpAndSettle();
    expect(find.byType(ProfileScreen), findsOneWidget);

    // Swipe right back toward Reports
    await tester.drag(find.byType(PageView), const Offset(300, 0));
    await tester.pumpAndSettle();
    expect(find.byType(HistoryScreen), findsOneWidget);
  });
}
