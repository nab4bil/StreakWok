import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:streakwok/core/services/firebase_sync_service.dart';
import 'package:streakwok/core/services/user_progress_service.dart';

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
        currentActiveDay: 2,
        streakDays: 2,
        isUserCompleted: true,
        hasGroup: false,
        lastQuotaResetMonth: '2026-11',
        lastCompletedDate: '2026-11-25',
      );

      final today = yesterdayCompleted.syncForDate(DateTime(2026, 11, 26, 7, 30));
      expect(today.isUserCompleted, isFalse);
      expect(today.streakDays, 2);
      expect(today.lastCompletedDate, '2026-11-25');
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
        'lastRestoredDate': '2026-11-26',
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
  });
}
