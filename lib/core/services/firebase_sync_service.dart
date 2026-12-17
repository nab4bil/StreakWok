import 'dart:io';
import 'dart:math';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:google_sign_in/google_sign_in.dart';
import '../../features/dashboard/domain/workout_plan_model.dart';
import 'user_progress_service.dart';

class CloudGroupMember {
  final String uid;
  final String name;
  final String initials;
  final bool isLeader;
  final bool isPro;
  final String? lastCompletedDate;
  final int completedDay;
  final String? profilePhoto;

  const CloudGroupMember({
    required this.uid,
    required this.name,
    required this.initials,
    required this.isLeader,
    this.isPro = false,
    this.lastCompletedDate,
    this.completedDay = 1,
    this.profilePhoto,
  });

  bool isDoneOn(String dateKey) => lastCompletedDate == dateKey;

  Map<String, dynamic> toMap() => {
        'uid': uid,
        'name': name,
        'initials': initials,
        'isLeader': isLeader,
        'isPro': isPro,
        'lastCompletedDate': lastCompletedDate,
        'completedDay': completedDay,
        if (profilePhoto != null && profilePhoto!.isNotEmpty)
          'profilePhoto': profilePhoto,
      };

  factory CloudGroupMember.fromMap(String uid, Map<String, dynamic> map) {
    final name = ((map['name'] as String?) ?? 'Member').trim();
    final initialsRaw = (map['initials'] as String?)?.trim() ?? '';
    final photoRaw = (map['profilePhoto'] as String?)?.trim();
    return CloudGroupMember(
      uid: uid,
      name: name,
      initials: initialsRaw.isNotEmpty
          ? initialsRaw
          : FirebaseSyncService.initialsFor(name),
      isLeader: (map['isLeader'] as bool?) ?? false,
      isPro: (map['isPro'] as bool?) ?? false,
      lastCompletedDate: map['lastCompletedDate'] as String?,
      completedDay: (map['completedDay'] as num?)?.toInt() ?? 1,
      profilePhoto:
          (photoRaw != null && photoRaw.isNotEmpty) ? photoRaw : null,
    );
  }
}

class CloudGroupSnapshot {
  final String inviteCode;
  final String groupName;
  final String leaderUid;
  final String workoutDifficulty;
  final int maxMembers;
  final int restoresLeft;
  final String? lastRestoreMonth;
  final DateTime? createdAt;
  final int streakDays;
  final int bestStreakDays;
  final String? lastRestoredDate;
  final String? lastStreakIncrementDate;
  final List<CloudGroupMember> members;
  final List<String> kickedUids;
  final List<GroupActivityLogEntry> activityLogs;

  const CloudGroupSnapshot({
    required this.inviteCode,
    required this.groupName,
    required this.leaderUid,
    required this.workoutDifficulty,
    required this.maxMembers,
    this.restoresLeft = 3,
    this.lastRestoreMonth,
    this.createdAt,
    required this.streakDays,
    this.bestStreakDays = 0,
    this.lastRestoredDate,
    this.lastStreakIncrementDate,
    required this.members,
    this.kickedUids = const [],
    this.activityLogs = const [],
  });

  bool get isGroupPro => members.any((m) => m.isPro) || maxMembers >= 10;

  int effectiveRestoresForMonth(String currentMonth) {
    if (lastRestoreMonth != null && lastRestoreMonth != currentMonth) {
      return isGroupPro ? 5 : 3;
    }
    return restoresLeft.clamp(0, isGroupPro ? 5 : 3);
  }

  bool isRestoredOn(String dateKey) => lastRestoredDate == dateKey;

  bool containsMember(String uid) => members.any((m) => m.uid == uid);

  /// Evaluates whether yesterday was missed without completion or restore.
  int effectiveStreakForDate(DateTime now) {
    if (streakDays <= 0 || lastStreakIncrementDate == null) {
      return streakDays;
    }
    final parsedLast = DateTime.tryParse(lastStreakIncrementDate!);
    if (parsedLast == null) return streakDays;
    final lastDateOnly = DateTime(parsedLast.year, parsedLast.month, parsedLast.day);
    final todayDateOnly = DateTime(now.year, now.month, now.day);
    return todayDateOnly.difference(lastDateOnly).inDays >= 2 ? 0 : streakDays;
  }

  factory CloudGroupSnapshot.fromMap(
    String code,
    Map<String, dynamic> map,
  ) {
    final leaderUid = (map['leaderUid'] as String?) ?? '';
    final rawMembers = map['members'];
    final parsedMembers = <CloudGroupMember>[];

    if (rawMembers is Map) {
      rawMembers.forEach((key, value) {
        if (value is Map) {
          final uid = key.toString();
          parsedMembers.add(
            CloudGroupMember.fromMap(uid, Map<String, dynamic>.from(value)),
          );
        }
      });
    }

    parsedMembers.sort((a, b) {
      if (a.isLeader != b.isLeader) return a.isLeader ? -1 : 1;
      return a.name.toLowerCase().compareTo(b.name.toLowerCase());
    });

    final createdRaw = map['createdAt'] as String?;
    final rawKicked = map['kickedUids'];
    final int streakDays = (map['streakDays'] as num?)?.toInt() ?? 0;
    final int bestStreakDays =
        (map['bestStreakDays'] as num?)?.toInt() ?? streakDays;

    final parsedLogs = <GroupActivityLogEntry>[];
    final rawDailyLogs = map['dailyLogs'];
    if (rawDailyLogs is Map) {
      rawDailyLogs.forEach((key, value) {
        if (value is Map) {
          parsedLogs.add(
            GroupActivityLogEntry.fromMap(
              key.toString(),
              Map<String, dynamic>.from(value),
            ),
          );
        }
      });
    }
    parsedLogs.sort((a, b) => b.completedAt.compareTo(a.completedAt));

    final int parsedMax = (map['maxMembers'] as num?)?.toInt() ?? 4;
    final bool derivedPro =
        parsedMembers.any((m) => m.isPro) || parsedMax >= 10;
    final int parsedRestores =
        (map['restoresLeft'] as num?)?.toInt() ?? (derivedPro ? 5 : 3);

    return CloudGroupSnapshot(
      inviteCode: (map['inviteCode'] as String?) ?? code,
      groupName: (map['groupName'] as String?) ?? '',
      leaderUid: leaderUid,
      workoutDifficulty:
          (map['workoutDifficulty'] as String?) ?? 'Intermediate',
      maxMembers: parsedMax,
      restoresLeft: parsedRestores.clamp(0, derivedPro ? 5 : 3),
      lastRestoreMonth: map['lastRestoreMonth'] as String?,
      createdAt: createdRaw != null ? DateTime.tryParse(createdRaw) : null,
      streakDays: streakDays,
      bestStreakDays: bestStreakDays > streakDays ? bestStreakDays : streakDays,
      lastRestoredDate: map['lastRestoredDate'] as String?,
      lastStreakIncrementDate: map['lastStreakIncrementDate'] as String?,
      members: parsedMembers,
      kickedUids: rawKicked is List
          ? rawKicked.map((e) => e.toString()).toList()
          : const [],
      activityLogs: parsedLogs,
    );
  }
}

class CloudSignInResult {
  final User? user;
  final String? errorMessage;

  const CloudSignInResult({this.user, this.errorMessage});
}

class CloudUserProfileResult {
  final bool exists;
  final String? username;
  final UserAccountProgress? progress;
  final String? errorMessage;

  const CloudUserProfileResult({
    this.exists = false,
    this.username,
    this.progress,
    this.errorMessage,
  });
}

class CloudGroupActionResult {
  final bool success;
  final CloudGroupSnapshot? group;
  final String? errorMessage;
  final bool fallbackAllowed;

  const CloudGroupActionResult({
    required this.success,
    this.group,
    this.errorMessage,
    this.fallbackAllowed = false,
  });
}

/// Manages Firebase Auth sessions and real-time Cloud Firestore user & group sync.
/// Degrades cleanly when Firebase is uninitialized (e.g. headless widget tests).
class FirebaseSyncService {
  FirebaseSyncService._();
  static final FirebaseSyncService instance = FirebaseSyncService._();

  static const String _webServerClientId =
      '813546439317-38rvn3s401il3f701q2dl0lfj6b0t1cb.apps.googleusercontent.com';

  static GoogleSignIn createGoogleSignIn() => GoogleSignIn(
        scopes: const ['email', 'profile'],
        serverClientId: _webServerClientId,
      );

  bool get isAvailable => Firebase.apps.isNotEmpty;

  User? get currentUser => isAvailable ? FirebaseAuth.instance.currentUser : null;

  String? get currentUid => currentUser?.uid;

  FirebaseFirestore get _db => FirebaseFirestore.instance;

  static String initialsFor(String name) {
    final trimmed = name.trim();
    if (trimmed.isEmpty) return 'U';
    final parts = trimmed.split(RegExp(r'\s+'));
    if (parts.length >= 2 && parts[0].isNotEmpty && parts[1].isNotEmpty) {
      return '${parts[0][0]}${parts[1][0]}'.toUpperCase();
    }
    return trimmed.length >= 2
        ? trimmed.substring(0, 2).toUpperCase()
        : trimmed[0].toUpperCase();
  }

  /// Exchanges a Google Sign-In account token for a Firebase Auth session.
  Future<CloudSignInResult> signInWithGoogleAccount(
    GoogleSignInAccount googleUser,
  ) async {
    if (!isAvailable) {
      return const CloudSignInResult();
    }
    try {
      final googleAuth = await googleUser.authentication;
      if (googleAuth.idToken == null && googleAuth.accessToken == null) {
        return const CloudSignInResult(
          errorMessage: "Couldn't sign in with Google. Please try again.",
        );
      }
      final credential = GoogleAuthProvider.credential(
        accessToken: googleAuth.accessToken,
        idToken: googleAuth.idToken,
      );
      final userCred = await FirebaseAuth.instance.signInWithCredential(credential);
      return CloudSignInResult(user: userCred.user);
    } on FirebaseAuthException catch (e) {
      return CloudSignInResult(errorMessage: _friendlyAuthError(e));
    } catch (_) {
      return const CloudSignInResult(
        errorMessage: "Couldn't complete sign-in right now. Check your connection and try again.",
      );
    }
  }

  /// Silently upgrades an existing cached Google session to FirebaseAuth on startup.
  Future<User?> ensureSilentFirebaseUser(GoogleSignIn googleSignIn) async {
    if (!isAvailable) return null;
    final existing = FirebaseAuth.instance.currentUser;
    if (existing != null) return existing;
    try {
      final silentAccount = await googleSignIn.signInSilently();
      if (silentAccount == null) return null;
      final res = await signInWithGoogleAccount(silentAccount);
      return res.user;
    } catch (e) {
      debugPrint('Silent Firebase sign-in skipped: $e');
      return null;
    }
  }

  Future<void> signOut() async {
    if (!isAvailable) return;
    try {
      await FirebaseAuth.instance.signOut();
    } catch (e) {
      debugPrint('FirebaseAuth signOut error: $e');
    }
  }

  Future<CloudUserProfileResult> fetchUserProfile({
    required String uid,
    required String fallbackAccountKey,
  }) async {
    if (!isAvailable) {
      return const CloudUserProfileResult();
    }
    try {
      final doc = await _db.collection('users').doc(uid).get();
      final data = doc.data();
      if (!doc.exists || data == null) {
        return const CloudUserProfileResult(exists: false);
      }
      final rawName = (data['username'] as String?)?.trim();
      final username = (rawName != null && rawName.isNotEmpty) ? rawName : null;
      final progress = UserAccountProgress.fromMap(fallbackAccountKey, data);
      return CloudUserProfileResult(
        exists: true,
        username: username,
        progress: progress,
      );
    } on FirebaseException catch (e) {
      return CloudUserProfileResult(errorMessage: _friendlyFirestoreError(e));
    } catch (_) {
      return const CloudUserProfileResult(
        errorMessage: "Couldn't load your profile right now. Check your internet and try again.",
      );
    }
  }

  Future<bool> saveUserProfile({
    required String uid,
    required UserAccountProgress progress,
    String? username,
    String? email,
  }) async {
    if (!isAvailable) return false;
    try {
      final payload = progress.toMap(username: username, email: email)
        ..['uid'] = uid
        ..['updatedAt'] = FieldValue.serverTimestamp();
      await _db.collection('users').doc(uid).set(payload, SetOptions(merge: true));
      return true;
    } catch (e) {
      debugPrint('saveUserProfile failed: $e');
      return false;
    }
  }

  Stream<CloudUserProfileResult> watchUserProfile({
    required String uid,
    required String fallbackAccountKey,
  }) {
    if (!isAvailable) return const Stream.empty();
    return _db
        .collection('users')
        .doc(uid)
        .snapshots()
        .map((snap) {
          final data = snap.data();
          if (!snap.exists || data == null) {
            return const CloudUserProfileResult(exists: false);
          }
          final rawName = (data['username'] as String?)?.trim();
          return CloudUserProfileResult(
            exists: true,
            username: (rawName != null && rawName.isNotEmpty) ? rawName : null,
            progress: UserAccountProgress.fromMap(fallbackAccountKey, data),
          );
        })
        .handleError((Object e) {
          debugPrint('watchUserProfile error: $e');
        });
  }

  Future<CloudGroupActionResult> createGroup({
    required String uid,
    required String userName,
    required String groupName,
    required String difficulty,
    required int capacity,
    required bool isUserCompleted,
    required int streakDays,
    bool isPro = false,
    String? profilePhoto,
  }) async {
    if (!isAvailable) {
      return const CloudGroupActionResult(success: false, fallbackAllowed: true);
    }
    try {
      final random = Random();
      final now = DateTime.now();
      final currentMonth = UserAccountProgress.monthKeyFor(now);
      final int tierCapacity = isPro ? 10 : capacity.clamp(1, 4);

      for (int attempt = 0; attempt < 6; attempt++) {
        final code = 'WOK-${100 + random.nextInt(900)}';
        final docRef = _db.collection('groups').doc(code);

        final created = await _db.runTransaction<CloudGroupSnapshot?>((tx) async {
          final existing = await tx.get(docRef);
          if (existing.exists) return null;

          final cleanName = userName.trim();
          final memberMap = CloudGroupMember(
            uid: uid,
            name: cleanName,
            initials: initialsFor(cleanName),
            isLeader: true,
            isPro: isPro,
            lastCompletedDate: null,
            completedDay: 1,
            profilePhoto: profilePhoto,
          ).toMap();

          final data = <String, dynamic>{
            'inviteCode': code,
            'groupName': groupName.trim(),
            'leaderUid': uid,
            'workoutDifficulty': difficulty,
            'maxMembers': tierCapacity,
            'restoresLeft': isPro ? 5 : 3,
            'lastRestoreMonth': currentMonth,
            'createdAt': now.toIso8601String(),
            'streakDays': 0,
            'bestStreakDays': 0,
            'lastRestoredDate': null,
            'lastStreakIncrementDate': null,
            'members': {uid: memberMap},
            'kickedUids': <String>[],
            'dailyLogs': <String, dynamic>{},
            'updatedAt': FieldValue.serverTimestamp(),
          };
          tx.set(docRef, data);
          return CloudGroupSnapshot.fromMap(code, data);
        });

        if (created != null) {
          return CloudGroupActionResult(success: true, group: created);
        }
      }

      return const CloudGroupActionResult(
        success: false,
        errorMessage: "Couldn't generate a group code right now. Please try again.",
      );
    } on FirebaseException catch (e) {
      return CloudGroupActionResult(
        success: false,
        errorMessage: _friendlyFirestoreError(e),
      );
    } catch (_) {
      return const CloudGroupActionResult(
        success: false,
        errorMessage: "Couldn't create your group right now. Check your connection and try again.",
      );
    }
  }

  Future<CloudGroupActionResult> joinGroup({
    required String inviteCode,
    required String uid,
    required String userName,
    required bool isUserCompleted,
    required int currentActiveDay,
    bool isPro = false,
    String? profilePhoto,
  }) async {
    final code = inviteCode.trim().toUpperCase();
    if (!isAvailable) {
      return const CloudGroupActionResult(success: false, fallbackAllowed: true);
    }
    try {
      final docRef = _db.collection('groups').doc(code);
      final now = DateTime.now();
      final todayKey = UserAccountProgress.dateKeyFor(now);
      final currentMonth = UserAccountProgress.monthKeyFor(now);

      return await _db.runTransaction<CloudGroupActionResult>((tx) async {
        final snap = await tx.get(docRef);
        final rawData = snap.data();
        if (!snap.exists || rawData == null) {
          return CloudGroupActionResult(
            success: false,
            errorMessage: "We couldn't find a group with code $code. Double-check with your group leader!",
          );
        }

        final group = CloudGroupSnapshot.fromMap(code, rawData);
        final rawMembers = Map<String, dynamic>.from(
          (rawData['members'] as Map?) ?? const {},
        );
        final bool wasGroupPro = hasAnyProMember(rawMembers);
        final alreadyMember = rawMembers.containsKey(uid);
        if (!alreadyMember && rawMembers.length >= group.maxMembers) {
          return CloudGroupActionResult(
            success: false,
            errorMessage:
                'This group is already full (${rawMembers.length}/${group.maxMembers} members).',
          );
        }

        final cleanName = userName.trim();
        final isLeader = group.leaderUid == uid;
        final existingMember = alreadyMember
            ? Map<String, dynamic>.from(
                rawMembers[uid] as Map? ?? const {},
              )
            : null;
        final String? memberCompletedDate = alreadyMember
            ? (existingMember?['lastCompletedDate'] as String?) ??
                (isUserCompleted ? todayKey : null)
            : null;
        final int memberDay = alreadyMember
            ? ((existingMember?['completedDay'] as num?)?.toInt() ??
                currentActiveDay)
            : (group.createdAt != null
                ? (DateTime(now.year, now.month, now.day)
                            .difference(DateTime(
                                group.createdAt!.year,
                                group.createdAt!.month,
                                group.createdAt!.day))
                            .inDays +
                        1)
                    .clamp(1, 30)
                : 1);

        final bool memberIsPro =
            isPro || ((existingMember?['isPro'] as bool?) ?? false);
        rawMembers[uid] = CloudGroupMember(
          uid: uid,
          name: cleanName,
          initials: initialsFor(cleanName),
          isLeader: isLeader,
          isPro: memberIsPro,
          lastCompletedDate: memberCompletedDate,
          completedDay: memberDay,
          profilePhoto: profilePhoto ?? (existingMember?['profilePhoto'] as String?),
        ).toMap();

        final updatedKicked = List<String>.from(group.kickedUids)
          ..removeWhere((id) => id == uid);

        final tierState = recomputeGroupTier(
          rawMembers: rawMembers,
          storedRestoresLeft: (rawData['restoresLeft'] as num?)?.toInt(),
          storedLastRestoreMonth: rawData['lastRestoreMonth'] as String?,
          currentMonth: currentMonth,
          upgradingToPro: !wasGroupPro && memberIsPro,
        );

        final streakUpdate = _recalculateStreakAfterChange(
          rawData: rawData,
          rawMembers: rawMembers,
          todayKey: todayKey,
        );
        final updatedLogs = _buildUpdatedDailyLogs(
          rawData: rawData,
          rawMembers: rawMembers,
          todayKey: todayKey,
          dayNumber: memberDay,
          isRestoredToday: rawData['lastRestoredDate'] == todayKey,
        );

        final updatedMap = Map<String, dynamic>.from(rawData)
          ..['members'] = rawMembers
          ..['kickedUids'] = updatedKicked
          ..['maxMembers'] = tierState.maxMembers
          ..['restoresLeft'] = tierState.restoresLeft
          ..['lastRestoreMonth'] = currentMonth
          ..['streakDays'] = streakUpdate.streakDays
          ..['bestStreakDays'] = streakUpdate.bestStreakDays
          ..['lastStreakIncrementDate'] =
              streakUpdate.lastStreakIncrementDate
          ..['dailyLogs'] = updatedLogs
          ..['updatedAt'] = FieldValue.serverTimestamp();

        tx.update(docRef, {
          'members': rawMembers,
          'kickedUids': updatedKicked,
          'maxMembers': tierState.maxMembers,
          'restoresLeft': tierState.restoresLeft,
          'lastRestoreMonth': currentMonth,
          'streakDays': streakUpdate.streakDays,
          'bestStreakDays': streakUpdate.bestStreakDays,
          'lastStreakIncrementDate': streakUpdate.lastStreakIncrementDate,
          'dailyLogs': updatedLogs,
          'updatedAt': FieldValue.serverTimestamp(),
        });

        return CloudGroupActionResult(
          success: true,
          group: CloudGroupSnapshot.fromMap(code, updatedMap),
        );
      });
    } on FirebaseException catch (e) {
      return CloudGroupActionResult(
        success: false,
        errorMessage: _friendlyFirestoreError(e),
      );
    } catch (_) {
      return const CloudGroupActionResult(
        success: false,
        errorMessage: "Couldn't join the group right now. Check your connection and try again.",
      );
    }
  }

  Stream<CloudGroupSnapshot?> watchGroup(String inviteCode) {
    if (!isAvailable) return const Stream.empty();
    final code = inviteCode.trim().toUpperCase();
    return _db
        .collection('groups')
        .doc(code)
        .snapshots()
        .where((snap) =>
            (snap.exists && snap.data() != null) || !snap.metadata.isFromCache)
        .map((snap) {
          final data = snap.data();
          if (!snap.exists || data == null) return null;
          return CloudGroupSnapshot.fromMap(code, data);
        })
        .handleError((Object e) {
          debugPrint('watchGroup error: $e');
        });
  }

  Future<void> updateMemberCompletion({
    required String inviteCode,
    required String uid,
    required String userName,
    required bool isCompletedToday,
    required int currentActiveDay,
    int? completedDayNumber,
    String? profilePhoto,
  }) async {
    if (!isAvailable) return;
    final code = inviteCode.trim().toUpperCase();
    final todayKey = UserAccountProgress.dateKeyFor(DateTime.now());
    try {
      final docRef = _db.collection('groups').doc(code);
      await _db.runTransaction((tx) async {
        final snap = await tx.get(docRef);
        final rawData = snap.data();
        if (!snap.exists || rawData == null) return;

        final rawMembers = Map<String, dynamic>.from(
          (rawData['members'] as Map?) ?? const {},
        );
        if (!rawMembers.containsKey(uid)) return;

        final existingMember = Map<String, dynamic>.from(
          rawMembers[uid] as Map? ?? const {},
        );
        final cleanName = userName.trim();
        final resolvedPhoto =
            profilePhoto ?? (existingMember['profilePhoto'] as String?);
        rawMembers[uid] = {
          ...existingMember,
          'uid': uid,
          'name': cleanName,
          'initials': initialsFor(cleanName),
          'lastCompletedDate': isCompletedToday ? todayKey : null,
          'completedDay': currentActiveDay,
          if (resolvedPhoto != null && resolvedPhoto.isNotEmpty)
            'profilePhoto': resolvedPhoto,
        };

        final streakUpdate = _recalculateStreakAfterChange(
          rawData: rawData,
          rawMembers: rawMembers,
          todayKey: todayKey,
        );
        final updatedLogs = _buildUpdatedDailyLogs(
          rawData: rawData,
          rawMembers: rawMembers,
          todayKey: todayKey,
          dayNumber: completedDayNumber ?? currentActiveDay,
          isRestoredToday: rawData['lastRestoredDate'] == todayKey,
        );

        tx.update(docRef, {
          'members': rawMembers,
          'streakDays': streakUpdate.streakDays,
          'bestStreakDays': streakUpdate.bestStreakDays,
          'lastStreakIncrementDate': streakUpdate.lastStreakIncrementDate,
          'dailyLogs': updatedLogs,
          'updatedAt': FieldValue.serverTimestamp(),
        });
      });
    } catch (e) {
      debugPrint('updateMemberCompletion failed: $e');
    }
  }

  Future<void> updateGroupMemberPhoto({
    required String inviteCode,
    required String uid,
    required String? profilePhoto,
  }) async {
    if (!isAvailable) return;
    final code = inviteCode.trim().toUpperCase();
    try {
      final docRef = _db.collection('groups').doc(code);
      await _db.runTransaction((tx) async {
        final snap = await tx.get(docRef);
        final rawData = snap.data();
        if (!snap.exists || rawData == null) return;
        final rawMembers = Map<String, dynamic>.from(
          (rawData['members'] as Map?) ?? const {},
        );
        if (!rawMembers.containsKey(uid)) return;
        final member = Map<String, dynamic>.from(
          rawMembers[uid] as Map? ?? const {},
        );
        if (profilePhoto != null && profilePhoto.isNotEmpty) {
          member['profilePhoto'] = profilePhoto;
        } else {
          member.remove('profilePhoto');
        }
        rawMembers[uid] = member;
        tx.update(docRef, {
          'members': rawMembers,
          'updatedAt': FieldValue.serverTimestamp(),
        });
      });
    } catch (e) {
      debugPrint('updateGroupMemberPhoto failed: $e');
    }
  }

  /// Returns true if at least one member in [rawMembers] holds an active Pro plan.
  static bool hasAnyProMember(Map<String, dynamic> rawMembers) {
    return rawMembers.values.any(
      (v) => v is Map && (v['isPro'] as bool?) == true,
    );
  }

  /// Derives group tier capacity and shared monthly restore quota (`Opsi A`):
  /// - Any Pro member in group (>= 1) => maxMembers = 10, monthly cap = 5.
  /// - No Pro members remaining => maxMembers = 4 (without kicking existing >4 members; blocks new joins), monthly cap = 3.
  static ({bool isGroupPro, int maxMembers, int restoresLeft})
      recomputeGroupTier({
    required Map<String, dynamic> rawMembers,
    required int? storedRestoresLeft,
    required String? storedLastRestoreMonth,
    required String currentMonth,
    bool upgradingToPro = false,
  }) {
    final bool isGroupPro = hasAnyProMember(rawMembers);
    final int maxMembers = isGroupPro ? 10 : 4;
    final int monthlyCap = isGroupPro ? 5 : 3;

    int restoresLeft;
    if (storedLastRestoreMonth != null &&
        storedLastRestoreMonth != currentMonth) {
      restoresLeft = monthlyCap;
    } else if (storedRestoresLeft == null) {
      restoresLeft = monthlyCap;
    } else if (upgradingToPro && isGroupPro) {
      restoresLeft = 5;
    } else {
      restoresLeft = storedRestoresLeft.clamp(0, monthlyCap);
    }

    return (
      isGroupPro: isGroupPro,
      maxMembers: maxMembers,
      restoresLeft: restoresLeft,
    );
  }

  /// Selects the successor leader UID preferring any remaining Pro member first.
  static String selectNextLeaderUid(Map<String, dynamic> rawMembers) {
    for (final entry in rawMembers.entries) {
      if (entry.value is Map && (entry.value as Map)['isPro'] == true) {
        return entry.key;
      }
    }
    return rawMembers.keys.first;
  }

  /// Syncs a member's Pro upgrade into the group document so any member upgrading
  /// elevates the group to Pro capacity (10) and unlocks 5 shared monthly restores
  /// on Free -> Pro transition.
  Future<bool> syncMemberProStatus({
    required String inviteCode,
    required String uid,
    required bool isPro,
  }) async {
    if (!isAvailable) return false;
    final code = inviteCode.trim().toUpperCase();
    final currentMonth = UserAccountProgress.monthKeyFor(DateTime.now());
    try {
      final docRef = _db.collection('groups').doc(code);
      return await _db.runTransaction<bool>((tx) async {
        final snap = await tx.get(docRef);
        final rawData = snap.data();
        if (!snap.exists || rawData == null) return false;

        final rawMembers = Map<String, dynamic>.from(
          (rawData['members'] as Map?) ?? const {},
        );
        if (!rawMembers.containsKey(uid)) return false;

        final bool wasGroupPro = hasAnyProMember(rawMembers);
        final member = Map<String, dynamic>.from(
          rawMembers[uid] as Map? ?? const {},
        )..['isPro'] = isPro;
        rawMembers[uid] = member;

        final tierState = recomputeGroupTier(
          rawMembers: rawMembers,
          storedRestoresLeft: (rawData['restoresLeft'] as num?)?.toInt(),
          storedLastRestoreMonth: rawData['lastRestoreMonth'] as String?,
          currentMonth: currentMonth,
          upgradingToPro: !wasGroupPro && isPro,
        );

        tx.update(docRef, {
          'members': rawMembers,
          'maxMembers': tierState.maxMembers,
          'restoresLeft': tierState.restoresLeft,
          'lastRestoreMonth': currentMonth,
          'updatedAt': FieldValue.serverTimestamp(),
        });
        return true;
      });
    } catch (e) {
      debugPrint('syncMemberProStatus failed: $e');
      return false;
    }
  }

  /// Evaluates whether [actorUid] is the authorized leader of [groupData].
  static bool isGroupLeader({
    required Map<String, dynamic> groupData,
    required String? actorUid,
  }) {
    final leaderUid = (groupData['leaderUid'] as String?)?.trim() ?? '';
    final uid = actorUid?.trim() ?? '';
    return leaderUid.isNotEmpty && uid.isNotEmpty && leaderUid == uid;
  }

  /// Evaluates whether [actorUid] may kick [targetUid] from [groupData].
  static bool canKickMember({
    required Map<String, dynamic> groupData,
    required String? actorUid,
    required String targetUid,
  }) {
    final target = targetUid.trim();
    final actor = actorUid?.trim() ?? '';
    if (target.isEmpty || actor.isEmpty || target == actor) return false;
    return isGroupLeader(groupData: groupData, actorUid: actor);
  }

  Future<bool> updateGroupDifficulty({
    required String inviteCode,
    required String difficulty,
    String? actorUid,
  }) async {
    if (!isAvailable) return false;
    final resolvedActorUid = actorUid ?? currentUser?.uid;
    final code = inviteCode.trim().toUpperCase();
    try {
      final docRef = _db.collection('groups').doc(code);
      return await _db.runTransaction<bool>((tx) async {
        final snap = await tx.get(docRef);
        final rawData = snap.data();
        if (!snap.exists || rawData == null) return false;
        if (!isGroupLeader(groupData: rawData, actorUid: resolvedActorUid)) {
          return false;
        }
        tx.update(docRef, {
          'workoutDifficulty': difficulty,
          'updatedAt': FieldValue.serverTimestamp(),
        });
        return true;
      });
    } catch (e) {
      debugPrint('updateGroupDifficulty failed: $e');
      return false;
    }
  }

  Future<bool> updateGroupCapacity({
    required String inviteCode,
    required int maxMembers,
    String? actorUid,
  }) async {
    if (!isAvailable) return false;
    final resolvedActorUid = actorUid ?? currentUser?.uid;
    final code = inviteCode.trim().toUpperCase();
    try {
      final docRef = _db.collection('groups').doc(code);
      return await _db.runTransaction<bool>((tx) async {
        final snap = await tx.get(docRef);
        final rawData = snap.data();
        if (!snap.exists || rawData == null) return false;
        if (!isGroupLeader(groupData: rawData, actorUid: resolvedActorUid)) {
          return false;
        }
        tx.update(docRef, {
          'maxMembers': maxMembers,
          'updatedAt': FieldValue.serverTimestamp(),
        });
        return true;
      });
    } catch (e) {
      debugPrint('updateGroupCapacity failed: $e');
      return false;
    }
  }

  Future<void> resetGroupStreakIfMissed({required String inviteCode}) async {
    if (!isAvailable) return;
    final code = inviteCode.trim().toUpperCase();
    final now = DateTime.now();
    try {
      final docRef = _db.collection('groups').doc(code);
      await _db.runTransaction((tx) async {
        final snap = await tx.get(docRef);
        final rawData = snap.data();
        if (!snap.exists || rawData == null) return;
        final group = CloudGroupSnapshot.fromMap(code, rawData);
        if (group.streakDays > 0 && group.effectiveStreakForDate(now) == 0) {
          tx.update(docRef, {
            'streakDays': 0,
            'bestStreakDays': group.bestStreakDays > group.streakDays
                ? group.bestStreakDays
                : group.streakDays,
            'updatedAt': FieldValue.serverTimestamp(),
          });
        }
      });
    } catch (e) {
      debugPrint('resetGroupStreakIfMissed failed: $e');
    }
  }

  Future<bool> restoreGroupStreak({required String inviteCode}) async {
    if (!isAvailable) return false;
    final code = inviteCode.trim().toUpperCase();
    final now = DateTime.now();
    final todayKey = UserAccountProgress.dateKeyFor(now);
    final currentMonth = UserAccountProgress.monthKeyFor(now);
    try {
      final docRef = _db.collection('groups').doc(code);
      return await _db.runTransaction<bool>((tx) async {
        final snap = await tx.get(docRef);
        final rawData = snap.data();
        if (!snap.exists || rawData == null) return false;

        final rawMembers = Map<String, dynamic>.from(
          (rawData['members'] as Map?) ?? const {},
        );
        final tierState = recomputeGroupTier(
          rawMembers: rawMembers,
          storedRestoresLeft: (rawData['restoresLeft'] as num?)?.toInt(),
          storedLastRestoreMonth: rawData['lastRestoreMonth'] as String?,
          currentMonth: currentMonth,
        );
        final bool alreadyRestoredToday =
            rawData['lastRestoredDate'] == todayKey;
        if (!alreadyRestoredToday && tierState.restoresLeft <= 0) {
          return false;
        }
        final int updatedRestores = alreadyRestoredToday
            ? tierState.restoresLeft
            : tierState.restoresLeft - 1;

        final group = CloudGroupSnapshot.fromMap(code, rawData);
        int streakDays = group.effectiveStreakForDate(now);
        String? lastInc = rawData['lastStreakIncrementDate'] as String?;
        if (lastInc != todayKey) {
          streakDays++;
          lastInc = todayKey;
        }
        final int bestStreakDays =
            streakDays > group.bestStreakDays ? streakDays : group.bestStreakDays;
        final elapsedDay = group.createdAt != null
            ? (DateTime(now.year, now.month, now.day)
                        .difference(DateTime(group.createdAt!.year,
                            group.createdAt!.month, group.createdAt!.day))
                        .inDays +
                    1)
                .clamp(1, 30)
            : 1;
        final updatedLogs = _buildUpdatedDailyLogs(
          rawData: rawData,
          rawMembers: rawMembers,
          todayKey: todayKey,
          dayNumber: elapsedDay,
          isRestoredToday: true,
        );

        tx.update(docRef, {
          'lastRestoredDate': todayKey,
          'lastStreakIncrementDate': lastInc,
          'streakDays': streakDays,
          'bestStreakDays': bestStreakDays,
          'restoresLeft': updatedRestores,
          'lastRestoreMonth': currentMonth,
          'maxMembers': tierState.maxMembers,
          'dailyLogs': updatedLogs,
          'updatedAt': FieldValue.serverTimestamp(),
        });
        return true;
      });
    } catch (e) {
      debugPrint('restoreGroupStreak failed: $e');
      return false;
    }
  }

  Future<bool> kickMember({
    required String inviteCode,
    required String targetUid,
    String? actorUid,
  }) async {
    if (!isAvailable) return false;
    final resolvedActorUid = actorUid ?? currentUser?.uid;
    final code = inviteCode.trim().toUpperCase();
    final now = DateTime.now();
    final todayKey = UserAccountProgress.dateKeyFor(now);
    final currentMonth = UserAccountProgress.monthKeyFor(now);
    try {
      final docRef = _db.collection('groups').doc(code);
      final kickedOk = await _db.runTransaction<bool>((tx) async {
        final snap = await tx.get(docRef);
        final rawData = snap.data();
        if (!snap.exists || rawData == null) return false;
        if (!canKickMember(
          groupData: rawData,
          actorUid: resolvedActorUid,
          targetUid: targetUid,
        )) {
          return false;
        }

        final rawMembers = Map<String, dynamic>.from(
          (rawData['members'] as Map?) ?? const {},
        )..remove(targetUid);

        final kicked = List<String>.from(
          (rawData['kickedUids'] as List?)?.map((e) => e.toString()) ?? const [],
        );
        if (!kicked.contains(targetUid)) {
          kicked.add(targetUid);
        }

        final tierState = recomputeGroupTier(
          rawMembers: rawMembers,
          storedRestoresLeft: (rawData['restoresLeft'] as num?)?.toInt(),
          storedLastRestoreMonth: rawData['lastRestoreMonth'] as String?,
          currentMonth: currentMonth,
        );

        final streakUpdate = _recalculateStreakAfterChange(
          rawData: rawData,
          rawMembers: rawMembers,
          todayKey: todayKey,
        );
        final updatedLogs = _buildUpdatedDailyLogs(
          rawData: rawData,
          rawMembers: rawMembers,
          todayKey: todayKey,
          dayNumber: 1,
          isRestoredToday: rawData['lastRestoredDate'] == todayKey,
        );

        tx.update(docRef, {
          'members': rawMembers,
          'kickedUids': kicked,
          'maxMembers': tierState.maxMembers,
          'restoresLeft': tierState.restoresLeft,
          'lastRestoreMonth': currentMonth,
          'streakDays': streakUpdate.streakDays,
          'bestStreakDays': streakUpdate.bestStreakDays,
          'lastStreakIncrementDate': streakUpdate.lastStreakIncrementDate,
          'dailyLogs': updatedLogs,
          'updatedAt': FieldValue.serverTimestamp(),
        });
        return true;
      });

      if (!kickedOk) return false;

      // Best-effort clear kicked user's cloud group fields immediately if rules permit.
      try {
        final cooldownEnd = DateTime.now().add(const Duration(days: 7));
        await _db.collection('users').doc(targetUid).set({
          'hasGroup': false,
          'isLeader': false,
          'cooldownUntil': cooldownEnd.toIso8601String(),
          'groupCreatedAt': null,
          'workoutDifficulty': 'Intermediate',
          'updatedAt': FieldValue.serverTimestamp(),
        }, SetOptions(merge: true));
      } catch (_) {}

      return true;
    } catch (e) {
      debugPrint('kickMember failed: $e');
      return false;
    }
  }

  Future<bool> leaveGroup({
    required String inviteCode,
    required String uid,
  }) async {
    if (!isAvailable) return false;
    final code = inviteCode.trim().toUpperCase();
    final now = DateTime.now();
    final todayKey = UserAccountProgress.dateKeyFor(now);
    final currentMonth = UserAccountProgress.monthKeyFor(now);
    try {
      final docRef = _db.collection('groups').doc(code);
      await _db.runTransaction((tx) async {
        final snap = await tx.get(docRef);
        final rawData = snap.data();
        if (!snap.exists || rawData == null) return;

        final rawMembers = Map<String, dynamic>.from(
          (rawData['members'] as Map?) ?? const {},
        )..remove(uid);

        if (rawMembers.isEmpty) {
          tx.delete(docRef);
          return;
        }

        String leaderUid = (rawData['leaderUid'] as String?) ?? '';
        if (leaderUid == uid || !rawMembers.containsKey(leaderUid)) {
          leaderUid = selectNextLeaderUid(rawMembers);
          final nextLeader = Map<String, dynamic>.from(
            rawMembers[leaderUid] as Map? ?? const {},
          )..['isLeader'] = true;
          rawMembers[leaderUid] = nextLeader;
        }

        final tierState = recomputeGroupTier(
          rawMembers: rawMembers,
          storedRestoresLeft: (rawData['restoresLeft'] as num?)?.toInt(),
          storedLastRestoreMonth: rawData['lastRestoreMonth'] as String?,
          currentMonth: currentMonth,
        );

        final streakUpdate = _recalculateStreakAfterChange(
          rawData: rawData,
          rawMembers: rawMembers,
          todayKey: todayKey,
        );
        final updatedLogs = _buildUpdatedDailyLogs(
          rawData: rawData,
          rawMembers: rawMembers,
          todayKey: todayKey,
          dayNumber: 1,
          isRestoredToday: rawData['lastRestoredDate'] == todayKey,
        );

        tx.update(docRef, {
          'members': rawMembers,
          'leaderUid': leaderUid,
          'maxMembers': tierState.maxMembers,
          'restoresLeft': tierState.restoresLeft,
          'lastRestoreMonth': currentMonth,
          'streakDays': streakUpdate.streakDays,
          'bestStreakDays': streakUpdate.bestStreakDays,
          'lastStreakIncrementDate': streakUpdate.lastStreakIncrementDate,
          'dailyLogs': updatedLogs,
          'updatedAt': FieldValue.serverTimestamp(),
        });
      });
      return true;
    } catch (e) {
      debugPrint('leaveGroup failed: $e');
      return false;
    }
  }

  ({int streakDays, int bestStreakDays, String? lastStreakIncrementDate})
      _recalculateStreakAfterChange({
    required Map<String, dynamic> rawData,
    required Map<String, dynamic> rawMembers,
    required String todayKey,
  }) {
    final now = DateTime.now();
    final parsedGroup = CloudGroupSnapshot.fromMap('', rawData);
    int streakDays = parsedGroup.effectiveStreakForDate(now);
    int bestStreakDays = parsedGroup.bestStreakDays;
    String? lastInc = rawData['lastStreakIncrementDate'] as String?;
    final lastRestored = rawData['lastRestoredDate'] as String?;

    final allDoneToday = rawMembers.isNotEmpty &&
        rawMembers.values.every((val) {
          if (val is! Map) return false;
          return val['lastCompletedDate'] == todayKey;
        });

    if (allDoneToday && lastInc != todayKey) {
      streakDays++;
      lastInc = todayKey;
    } else if (!allDoneToday &&
        lastInc == todayKey &&
        lastRestored != todayKey &&
        streakDays > 0) {
      streakDays--;
      lastInc = null;
    }

    if (streakDays > bestStreakDays) {
      bestStreakDays = streakDays;
    }

    return (
      streakDays: streakDays,
      bestStreakDays: bestStreakDays,
      lastStreakIncrementDate: lastInc,
    );
  }

  Map<String, dynamic> _buildUpdatedDailyLogs({
    required Map<String, dynamic> rawData,
    required Map<String, dynamic> rawMembers,
    required String todayKey,
    required int dayNumber,
    required bool isRestoredToday,
  }) {
    final existingLogs = Map<String, dynamic>.from(
      (rawData['dailyLogs'] as Map?) ?? const {},
    );
    final prevToday = existingLogs[todayKey] is Map
        ? Map<String, dynamic>.from(existingLogs[todayKey] as Map)
        : null;

    final completedNames = <String>[];
    rawMembers.forEach((_, val) {
      if (val is Map && val['lastCompletedDate'] == todayKey) {
        final name = (val['name'] as String?)?.trim() ?? '';
        if (name.isNotEmpty) {
          completedNames.add(name.toLowerCase());
        }
      }
    });
    completedNames.sort();

    if (completedNames.isEmpty && !isRestoredToday && prevToday == null) {
      return existingLogs;
    }

    final resolvedDay = (prevToday?['dayNumber'] as num?)?.toInt() ?? dayNumber;
    final clampedIdx = (resolvedDay - 1).clamp(0, WorkoutPlanRepository.plan30Days.length - 1);
    final plan = WorkoutPlanRepository.plan30Days[clampedIdx];

    existingLogs[todayKey] = GroupActivityLogEntry(
      dateKey: todayKey,
      dayNumber: plan.dayNumber,
      category: (prevToday?['category'] as String?) ?? plan.category,
      exerciseNames: prevToday != null && prevToday['exerciseNames'] is List
          ? List<String>.from((prevToday['exerciseNames'] as List).map((e) => e.toString()))
          : plan.exerciseNames,
      isRestDay: (prevToday?['isRestDay'] as bool?) ?? plan.isRestDay,
      completedMemberNames: completedNames,
      totalMembers: rawMembers.length,
      isRestored: isRestoredToday,
      completedAt: DateTime.now(),
    ).toMap();
    return existingLogs;
  }

  static const String sddOfflineLoginMessage =
      "Can't connect right now. Check your internet and try again.";

  /// Maps connectivity/login errors to friendly casual English messages with next steps.
  static String friendlyLoginError(Object error) {
    if (error is SocketException) {
      return sddOfflineLoginMessage;
    }
    if (error is FirebaseAuthException) {
      if (error.code == 'network-request-failed') {
        return sddOfflineLoginMessage;
      }
      if (error.code == 'operation-not-allowed') {
        return 'Google Sign-In is temporarily unavailable. Please try again later.';
      }
      return "Couldn't sign you in right now. Please try again in a moment.";
    }
    if (error is FirebaseException &&
        (error.code == 'unavailable' ||
            error.code == 'network-request-failed')) {
      return sddOfflineLoginMessage;
    }
    if (error is PlatformException) {
      final code = error.code.toLowerCase();
      final msg = (error.message ?? '').toLowerCase();
      if (code == 'network_error' ||
          msg.contains('network_error') ||
          msg.contains('apiexception: 7') ||
          msg.contains('network')) {
        return sddOfflineLoginMessage;
      }
    }
    final raw = error.toString().toLowerCase();
    if (raw.contains('socketexception') ||
        raw.contains('network_error') ||
        raw.contains('failed host lookup') ||
        raw.contains('network-request-failed')) {
      return sddOfflineLoginMessage;
    }
    return "Couldn't sign in with Google. Please try again.";
  }

  String _friendlyAuthError(FirebaseAuthException e) => friendlyLoginError(e);

  String _friendlyFirestoreError(FirebaseException e) {
    switch (e.code) {
      case 'permission-denied':
        return "You don't have access to do that right now. Try signing out and back in.";
      case 'unavailable':
        return "You appear to be offline. Check your internet connection and try again.";
      default:
        return "Something went wrong syncing your data. Please try again in a moment.";
    }
  }
}
