import 'dart:io';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:streakwok/core/services/firebase_sync_service.dart';
import 'package:streakwok/core/services/user_progress_service.dart';
import 'package:streakwok/features/dashboard/presentation/dashboard_screen.dart';
import 'package:streakwok/features/group/presentation/group_screen.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('Cloud Sync Serialization & Daily Reset', () {
    test('UserAccountProgress.toMap and fromMap roundtrip preserves all fields', () {
      final createdAt = DateTime(2026, 11, 20, 9, 0);
      final cooldownEnd = DateTime(2026, 12, 3, 12, 0);
      final historyEntry = WorkoutHistoryEntry(
        dayNumber: 3,
        category: 'Upper & Core',
        exerciseNames: const ['Push-up', 'Plank'],
        completedAt: DateTime(2026, 11, 25, 19, 30),
        durationSeconds: 240,
        totalReps: 32,
      );

      final original = UserAccountProgress(
        accountKey: 'nabil_gmail_com',
        currentActiveDay: 4,
        streakDays: 3,
        isUserCompleted: true,
        hasGroup: true,
        groupName: 'gerup ketat',
        isLeader: true,
        inviteCode: 'WOK-512',
        memberCount: 2,
        maxMembers: 10,
        isPro: true,
        restoresLeft: 4,
        cooldownUntil: cooldownEnd,
        workoutHistory: [historyEntry],
        workoutDifficulty: 'Advanced',
        groupCreatedAt: createdAt,
        lastQuotaResetMonth: '2026-11',
        lastCompletedDate: '2026-11-25',
      );

      final map = original.toMap(username: 'nabil', email: 'nabil@gmail.com');
      expect(map['username'], 'nabil');
      expect(map['email'], 'nabil@gmail.com');

      final decoded = UserAccountProgress.fromMap('nabil_gmail_com', map);
      expect(decoded.currentActiveDay, 4);
      expect(decoded.streakDays, 3);
      expect(decoded.isUserCompleted, isTrue);
      expect(decoded.hasGroup, isTrue);
      expect(decoded.groupName, 'gerup ketat');
      expect(decoded.isLeader, isTrue);
      expect(decoded.inviteCode, 'WOK-512');
      expect(decoded.memberCount, 2);
      expect(decoded.maxMembers, 10);
      expect(decoded.isPro, isTrue);
      expect(decoded.restoresLeft, 4);
      expect(decoded.cooldownUntil, cooldownEnd);
      expect(decoded.workoutDifficulty, 'Advanced');
      expect(decoded.groupCreatedAt, createdAt);
      expect(decoded.lastQuotaResetMonth, '2026-11');
      expect(decoded.lastCompletedDate, '2026-11-25');
      expect(decoded.workoutHistory.length, 1);
      expect(decoded.workoutHistory.first.totalReps, 32);
    });

    test('syncForDate resets solo user daily completion when calendar date changes', () {
      const yesterdayCompleted = UserAccountProgress(
        accountKey: 'solo_user',
        currentActiveDay: 3,
        streakDays: 2,
        personalStreakDays: 2,
        isUserCompleted: true,
        hasGroup: false,
        lastQuotaResetMonth: '2026-11',
        lastCompletedDate: '2026-11-25',
      );

      final today = yesterdayCompleted.syncForDate(DateTime(2026, 11, 26, 7, 30));
      expect(today.isUserCompleted, isFalse);
      expect(today.currentActiveDay, 3);
      expect(today.streakDays, 2);
      expect(today.personalStreakDays, 2);
      expect(today.lastCompletedDate, '2026-11-25');

      final incompleteDay = today.syncForDate(DateTime(2026, 11, 27, 7, 30));
      expect(incompleteDay.currentActiveDay, 3);
    });

    test('syncForDate resets streakDays to 0 when at least one full day is missed', () {
      const missed = UserAccountProgress(
        accountKey: 'missed_user',
        currentActiveDay: 3,
        streakDays: 5,
        personalStreakDays: 5,
        isUserCompleted: true,
        hasGroup: false,
        lastQuotaResetMonth: '2026-11',
        lastCompletedDate: '2026-11-24',
      );

      final twoDaysLater = missed.syncForDate(DateTime(2026, 11, 26, 8, 0));
      expect(twoDaysLater.streakDays, 0);
      expect(twoDaysLater.personalStreakDays, 0);
      expect(twoDaysLater.currentActiveDay, 3);
      expect(twoDaysLater.isUserCompleted, isFalse);
    });

    test('personalStreakDays stays independent when new group streak starts at 0', () {
      const solo = UserAccountProgress(
        accountKey: 'solo_runner',
        currentActiveDay: 4,
        streakDays: 4,
        personalStreakDays: 4,
        isUserCompleted: true,
        hasGroup: false,
        workoutDifficulty: 'Beginner',
      );

      final withNewGroup = solo.copyWith(
        hasGroup: true,
        groupName: 'Fresh Squad',
        isLeader: true,
        streakDays: 0,
        personalStreakDays: solo.personalStreakDays,
        isUserCompleted: false,
        workoutDifficulty: 'Intermediate',
      );

      final decoded = UserAccountProgress.fromMap(
        'solo_runner',
        withNewGroup.toMap(),
      );
      expect(decoded.hasGroup, isTrue);
      expect(decoded.streakDays, 0);
      expect(decoded.personalStreakDays, 4);
      expect(decoded.workoutDifficulty, 'Intermediate');

      final newCloudGroup = CloudGroupSnapshot.fromMap('WOK-001', {
        'inviteCode': 'WOK-001',
        'groupName': 'Fresh Squad',
        'leaderUid': 'u1',
        'workoutDifficulty': 'Intermediate',
        'maxMembers': 4,
        'streakDays': 0,
        'members': {
          'u1': {
            'name': 'solo_runner',
            'initials': 'SR',
            'isLeader': true,
            'lastCompletedDate': null,
            'completedDay': 1,
          },
        },
      });
      expect(newCloudGroup.streakDays, 0);
      expect(newCloudGroup.effectiveStreakForDate(DateTime(2026, 11, 26)), 0);
    });

    test('CloudGroupSnapshot.effectiveStreakForDate preserves yesterday increment and resets after full missed day', () {
      final alive = CloudGroupSnapshot.fromMap('WOK-512', {
        'inviteCode': 'WOK-512',
        'groupName': 'Team Pagi',
        'leaderUid': 'u_leader',
        'workoutDifficulty': 'Intermediate',
        'maxMembers': 4,
        'streakDays': 4,
        'lastStreakIncrementDate': '2026-11-25',
        'members': const {},
      });
      expect(alive.effectiveStreakForDate(DateTime(2026, 11, 26, 9, 0)), 4);
      expect(alive.effectiveStreakForDate(DateTime(2026, 11, 27, 9, 0)), 0);
    });

    test('CloudGroupSnapshot.fromMap sorts leader first and tracks daily status', () {
      final group = CloudGroupSnapshot.fromMap('WOK-512', {
        'inviteCode': 'WOK-512',
        'groupName': 'Team Pagi',
        'leaderUid': 'u_leader',
        'workoutDifficulty': 'Beginner',
        'maxMembers': 4,
        'createdAt': DateTime(2026, 11, 24).toIso8601String(),
        'streakDays': 5,
        'bestStreakDays': 9,
        'lastRestoredDate': '2026-11-26',
        'dailyLogs': {
          '2026-11-26': {
            'dateKey': '2026-11-26',
            'dayNumber': 2,
            'category': 'Lower Body',
            'exerciseNames': ['Squat', 'Lunges', 'Leg Raises'],
            'isRestDay': false,
            'completedMemberNames': ['nabil'],
            'totalMembers': 2,
            'isRestored': true,
            'completedAt': DateTime(2026, 11, 26, 18, 0).toIso8601String(),
          },
        },
        'members': {
          'u_member': {
            'name': 'budi santoso',
            'initials': 'BS',
            'isLeader': false,
            'lastCompletedDate': '2026-11-25',
            'completedDay': 2,
          },
          'u_leader': {
            'name': 'nabil',
            'initials': 'NA',
            'isLeader': true,
            'lastCompletedDate': '2026-11-26',
            'completedDay': 2,
          },
        },
        'kickedUids': ['u_kicked'],
      });

      expect(group.groupName, 'Team Pagi');
      expect(group.workoutDifficulty, 'Beginner');
      expect(group.streakDays, 5);
      expect(group.bestStreakDays, 9);
      expect(group.activityLogs.length, 1);
      expect(group.activityLogs.first.completedMemberNames, ['nabil']);
      expect(group.activityLogs.first.totalMembers, 2);
      expect(group.isRestoredOn('2026-11-26'), isTrue);
      expect(group.members.length, 2);
      expect(group.members.first.uid, 'u_leader');
      expect(group.members.first.isDoneOn('2026-11-26'), isTrue);
      expect(group.members.last.isDoneOn('2026-11-26'), isFalse);
      expect(group.containsMember('u_kicked'), isFalse);
      expect(group.kickedUids, contains('u_kicked'));
    });

    test('FirebaseSyncService safely falls back when Firebase is not initialized', () async {
      final sync = FirebaseSyncService.instance;
      expect(sync.isAvailable, isFalse);
      expect(sync.currentUid, isNull);
      expect(FirebaseSyncService.initialsFor('Tono Hardija'), 'TH');
      expect(FirebaseSyncService.initialsFor('nabil'), 'NA');

      final profile = await sync.fetchUserProfile(
        uid: 'u1',
        fallbackAccountKey: 'u1',
      );
      expect(profile.exists, isFalse);

      final createRes = await sync.createGroup(
        uid: 'u1',
        userName: 'nabil',
        groupName: 'Test',
        difficulty: 'Intermediate',
        capacity: 4,
        isUserCompleted: false,
        streakDays: 0,
      );
      expect(createRes.success, isFalse);
      expect(createRes.fallbackAllowed, isTrue);
    });

    testWidgets('DashboardScreen renders real cloud groupMembers instead of dummy names', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: DashboardScreen(
            userName: 'ihyal',
            hasGroup: true,
            groupName: 'Grup Asli',
            isLeader: true,
            isUserCompleted: true,
            streakDays: 3,
            groupMembers: [
              GroupMemberItem(
                id: 'u1',
                initials: 'IH',
                name: 'ihyal',
                role: 'Leader',
                isLeader: true,
                isDone: true,
                isCurrentUser: true,
              ),
              GroupMemberItem(
                id: 'u2',
                initials: 'BS',
                name: 'budi',
                role: 'Member',
                isLeader: false,
                isDone: false,
              ),
            ],
            isGroupStreakLit: false,
            onToggleWorkout: () {},
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('ihyal (Leader)'), findsOneWidget);
      expect(find.text('budi'), findsOneWidget);
      expect(find.text('waiting for members...'), findsNothing);
      expect(find.text('tono hardija'), findsNothing);
    });

    test('UC-01 friendlyLoginError returns friendly offline message on network failures', () {
      const expected =
          "Can't connect right now. Check your internet and try again.";

      expect(
        FirebaseSyncService.friendlyLoginError(const SocketException('No route to host')),
        expected,
      );
      expect(
        FirebaseSyncService.friendlyLoginError(
          PlatformException(
            code: 'network_error',
            message: 'com.google.android.gms.common.api.ApiException: 7:',
          ),
        ),
        expected,
      );
      expect(
        FirebaseSyncService.friendlyLoginError(
          FirebaseAuthException(code: 'network-request-failed'),
        ),
        expected,
      );
    });

    testWidgets('DashboardScreen shows solo difficulty gear when not in group and hides it when in group', (tester) async {
      String? chosenDifficulty;

      await tester.pumpWidget(
        MaterialApp(
          home: DashboardScreen(
            userName: 'ihyal',
            hasGroup: false,
            isUserCompleted: false,
            streakDays: 2,
            workoutDifficulty: 'Intermediate',
            onToggleWorkout: () {},
            onSoloDifficultyChanged: (val) => chosenDifficulty = val,
          ),
        ),
      );
      await tester.pumpAndSettle();

      final gearBtn = find.byKey(const Key('solo_difficulty_settings_btn'));
      expect(gearBtn, findsOneWidget);
      expect(find.byIcon(Icons.settings_outlined), findsOneWidget);

      await tester.tap(gearBtn);
      await tester.pumpAndSettle();

      expect(find.text('Workout Difficulty'), findsOneWidget);
      expect(find.text('Beginner'), findsOneWidget);
      expect(find.text('Intermediate'), findsOneWidget);
      expect(find.text('Advanced'), findsOneWidget);

      await tester.tap(find.text('Advanced'));
      await tester.pumpAndSettle();
      expect(chosenDifficulty, 'Advanced');

      await tester.pumpWidget(
        MaterialApp(
          home: DashboardScreen(
            userName: 'ihyal',
            hasGroup: true,
            groupName: 'Grup Asli',
            isLeader: true,
            isUserCompleted: false,
            streakDays: 3,
            workoutDifficulty: 'Intermediate',
            onToggleWorkout: () {},
            onSoloDifficultyChanged: (val) => chosenDifficulty = val,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('solo_difficulty_settings_btn')), findsNothing);
    });

    testWidgets('DashboardScreen shows START when advanced to next day even after today streak is completed, and DONE on completed Day 30', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: DashboardScreen(
            userName: 'ihyal',
            hasGroup: false,
            currentActiveDay: 2,
            isUserCompleted: true,
            isCurrentDayCompleted: false,
            streakDays: 1,
            onToggleWorkout: () {},
            onRecordWorkoutSession: (_, __, ___) {},
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('START'), findsOneWidget);
      expect(find.text('DONE'), findsNothing);

      await tester.pumpWidget(
        MaterialApp(
          home: DashboardScreen(
            userName: 'ihyal',
            hasGroup: false,
            currentActiveDay: 30,
            isUserCompleted: true,
            isCurrentDayCompleted: true,
            streakDays: 30,
            onToggleWorkout: () {},
            onRecordWorkoutSession: (_, __, ___) {},
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('DONE'), findsOneWidget);
      expect(find.text('START'), findsNothing);
    });

    testWidgets('DashboardScreen does not show dummy member names when offline without cloudMembers', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: DashboardScreen(
            userName: 'ihyal',
            hasGroup: true,
            isLeader: false,
            isUserCompleted: false,
            streakDays: 2,
            onToggleWorkout: () {},
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('ihyal'), findsOneWidget);
      expect(find.text('tono hardija'), findsNothing);
      expect(find.text('mahmud buah'), findsNothing);
    });

    test('preserveLiveGroupState prevents stale user profile (streak 0) from overwriting live group streak and locks all members to group calendar day', () {
      final groupStart = DateTime(2026, 12, 7, 10, 0);
      final today = DateTime(2026, 12, 8, 19, 0); // Day 2 of group

      // Stale users/{uid} document after logout/re-login: streakDays still 0 & day drifted to 3
      final staleProfile = UserAccountProgress(
        accountKey: 'leader_acc',
        hasGroup: true,
        inviteCode: 'WOK-777',
        currentActiveDay: 3,
        streakDays: 0,
        groupBestStreakDays: 0,
        isUserCompleted: false,
        groupCreatedAt: groupStart,
        lastCompletedDate: '2026-12-08',
        lastQuotaResetMonth: '2026-12',
      );

      final merged = staleProfile.preserveLiveGroupState(
        liveGroupStreakDays: 1,
        liveGroupBestStreakDays: 1,
        liveIsUserDoneToday: true,
        now: today,
      );

      expect(merged.streakDays, 1);
      expect(merged.groupBestStreakDays, 1);
      expect(merged.isUserCompleted, isTrue);
      // Group calendar day is strictly Day 2 for both leader & members (no drift to Day 3)
      expect(merged.currentActiveDay, 2);
    });

    test('UserAccountProgress, UserProgressService, and CloudGroupMember persist and clear profilePhoto cleanly', () async {
      const samplePhoto = 'data:image/jpeg;base64,/9j/4AAQSkZJRg==';
      final accountKey = UserProgressService.getAccountKey(email: 'foto@streakwok.id');

      final saved = UserAccountProgress(
        accountKey: accountKey,
        profilePhoto: samplePhoto,
      );
      await UserProgressService.saveProgress(saved);

      final loaded = await UserProgressService.loadProgress(accountKey);
      expect(loaded.profilePhoto, samplePhoto);

      final decodedCloud = UserAccountProgress.fromMap(
        accountKey,
        loaded.toMap(username: 'foto_user'),
      );
      expect(decodedCloud.profilePhoto, samplePhoto);

      final cleared = loaded.copyWith(clearProfilePhoto: true);
      await UserProgressService.saveProgress(cleared);
      final reloadedCleared = await UserProgressService.loadProgress(accountKey);
      expect(reloadedCleared.profilePhoto, isNull);

      final cloudGroup = CloudGroupSnapshot.fromMap('WOK-999', {
        'inviteCode': 'WOK-999',
        'groupName': 'Foto Squad',
        'leaderUid': 'u1',
        'workoutDifficulty': 'Intermediate',
        'maxMembers': 4,
        'streakDays': 0,
        'members': {
          'u1': {
            'name': 'ihyal',
            'initials': 'IH',
            'isLeader': true,
            'profilePhoto': samplePhoto,
          },
        },
      });
      expect(cloudGroup.members.first.profilePhoto, samplePhoto);
    });

    test('FirebaseSyncService leader guards authorize leader actions and block non-leader or self-kick', () {
      const groupData = <String, dynamic>{
        'leaderUid': 'leader-uid-1',
      };

      expect(
        FirebaseSyncService.isGroupLeader(
          groupData: groupData,
          actorUid: 'leader-uid-1',
        ),
        isTrue,
      );
      expect(
        FirebaseSyncService.isGroupLeader(
          groupData: groupData,
          actorUid: 'member-uid-2',
        ),
        isFalse,
      );
      expect(
        FirebaseSyncService.isGroupLeader(
          groupData: groupData,
          actorUid: null,
        ),
        isFalse,
      );

      expect(
        FirebaseSyncService.canKickMember(
          groupData: groupData,
          actorUid: 'leader-uid-1',
          targetUid: 'member-uid-2',
        ),
        isTrue,
      );
      expect(
        FirebaseSyncService.canKickMember(
          groupData: groupData,
          actorUid: 'member-uid-2',
          targetUid: 'member-uid-3',
        ),
        isFalse,
      );
      expect(
        FirebaseSyncService.canKickMember(
          groupData: groupData,
          actorUid: 'leader-uid-1',
          targetUid: 'leader-uid-1',
        ),
        isFalse,
      );
    });

    test('Shared group restoresLeft and Opsi A Pro tier handle 2 Pro users, Pro leader transfer, and >4 Free downgrade', () {
      const currentMonth = '2026-12';

      // 1. Group with 2 Pro users + 5 Free users stays capped at 5 restores & 10 maxMembers
      final twoProMembers = <String, dynamic>{
        'u_free1': {'name': 'Free 1', 'isPro': false, 'isLeader': false},
        'u_pro1': {'name': 'Pro 1', 'isPro': true, 'isLeader': true},
        'u_free2': {'name': 'Free 2', 'isPro': false, 'isLeader': false},
        'u_free3': {'name': 'Free 3', 'isPro': false, 'isLeader': false},
        'u_pro2': {'name': 'Pro 2', 'isPro': true, 'isLeader': false},
        'u_free4': {'name': 'Free 4', 'isPro': false, 'isLeader': false},
      };

      final alreadyProState = FirebaseSyncService.recomputeGroupTier(
        rawMembers: twoProMembers,
        storedRestoresLeft: 4,
        storedLastRestoreMonth: currentMonth,
        currentMonth: currentMonth,
        upgradingToPro: false,
      );
      expect(alreadyProState.isGroupPro, isTrue);
      expect(alreadyProState.maxMembers, 10);
      expect(alreadyProState.restoresLeft, 4);

      // 2. When Leader Pro (u_pro1) leaves, remaining Pro user (u_pro2) takes leadership and group stays Pro
      final afterFirstProLeft = Map<String, dynamic>.from(twoProMembers)
        ..remove('u_pro1');
      expect(FirebaseSyncService.selectNextLeaderUid(afterFirstProLeft), 'u_pro2');
      final oneProRemaining = FirebaseSyncService.recomputeGroupTier(
        rawMembers: afterFirstProLeft,
        storedRestoresLeft: 4,
        storedLastRestoreMonth: currentMonth,
        currentMonth: currentMonth,
      );
      expect(oneProRemaining.isGroupPro, isTrue);
      expect(oneProRemaining.maxMembers, 10);
      expect(oneProRemaining.restoresLeft, 4);

      // 3. When last Pro user (u_pro2) leaves and 5 Free members remain (>4):
      //    maxMembers downgrades to 4 (closing new joins without kicking existing members),
      //    and restoresLeft clamps down from 4 to 3 (Free monthly cap).
      final allFreeRemaining = <String, dynamic>{
        'u_free1': {'name': 'Free 1', 'isPro': false, 'isLeader': false},
        'u_free2': {'name': 'Free 2', 'isPro': false, 'isLeader': false},
        'u_free3': {'name': 'Free 3', 'isPro': false, 'isLeader': false},
        'u_free4': {'name': 'Free 4', 'isPro': false, 'isLeader': false},
        'u_free5': {'name': 'Free 5', 'isPro': false, 'isLeader': false},
      };
      final downgraded = FirebaseSyncService.recomputeGroupTier(
        rawMembers: allFreeRemaining,
        storedRestoresLeft: 4,
        storedLastRestoreMonth: currentMonth,
        currentMonth: currentMonth,
      );
      expect(downgraded.isGroupPro, isFalse);
      expect(downgraded.maxMembers, 4);
      expect(downgraded.restoresLeft, 3);
      expect(allFreeRemaining.length, 5); // existing >4 members preserved

      // 4. Snapshot parses shared restoresLeft & handles new calendar month reset
      final snap = CloudGroupSnapshot.fromMap('WOK-555', {
        'inviteCode': 'WOK-555',
        'groupName': 'Shared Squad',
        'leaderUid': 'u_pro2',
        'maxMembers': 10,
        'restoresLeft': 1,
        'lastRestoreMonth': '2026-11',
        'streakDays': 3,
        'members': afterFirstProLeft,
      });
      expect(snap.isGroupPro, isTrue);
      expect(snap.effectiveRestoresForMonth('2026-11'), 1);
      expect(snap.effectiveRestoresForMonth('2026-12'), 5);
    });
  });
}
