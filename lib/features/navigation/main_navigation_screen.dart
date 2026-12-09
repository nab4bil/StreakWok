import 'dart:async';
import 'dart:math';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../../core/constants/app_colors.dart';
import '../../../core/services/firebase_sync_service.dart';
import '../../../core/services/midtrans_sandbox_service.dart';
import '../../../core/services/user_progress_service.dart';
import '../dashboard/domain/workout_plan_model.dart';
import '../dashboard/presentation/dashboard_screen.dart';
import '../group/presentation/group_screen.dart';
import '../history/presentation/history_screen.dart';
import '../profile/presentation/midtrans_checkout_screen.dart';
import '../profile/presentation/profile_screen.dart';

class MainNavigationScreen extends StatefulWidget {
  final String userName;
  final String? userEmail;
  final String? userId;

  const MainNavigationScreen({
    super.key,
    required this.userName,
    this.userEmail,
    this.userId,
  });

  @override
  State<MainNavigationScreen> createState() => _MainNavigationScreenState();
}

class _MainNavigationScreenState extends State<MainNavigationScreen> {
  int _currentIndex = 0;
  int? _programmaticTargetTab;
  late final PageController _pageController;

  late UserAccountProgress _userProgress;
  late String _activeUserName;

  String? _firebaseUid;
  StreamSubscription<CloudUserProfileResult>? _userCloudSub;
  StreamSubscription<CloudGroupSnapshot?>? _groupCloudSub;
  String? _watchedGroupCode;
  List<GroupMemberItem>? _cloudMembers;
  int? _cloudGroupStreakDays;
  int? _cloudGroupBestStreakDays;
  int? _cloudGroupRestoresLeft;
  bool? _cloudGroupIsPro;
  bool? _cloudIsUserDoneToday;
  bool? _cloudIsStreakRestoredToday;
  String? _cloudLastStreakIncrementDate;
  List<GroupActivityLogEntry> _cloudGroupLogs = const [];

  String get _accountKey => UserProgressService.getAccountKey(
        email: widget.userEmail,
        userId: widget.userId,
        userName: widget.userName,
      );

  @override
  void initState() {
    super.initState();
    _activeUserName = widget.userName;
    _pageController = PageController(initialPage: _currentIndex);
    _userProgress = UserAccountProgress(accountKey: _accountKey);
    _loadUserProgress();
  }

  @override
  void dispose() {
    _userCloudSub?.cancel();
    _groupCloudSub?.cancel();
    _pageController.dispose();
    super.dispose();
  }

  void _navigateToTab(int index) {
    if (_currentIndex == index &&
        (!_pageController.hasClients ||
            _pageController.page?.round() == index)) {
      return;
    }
    setState(() {
      _currentIndex = index;
      _programmaticTargetTab = index;
    });
    if (_pageController.hasClients) {
      _pageController
          .animateToPage(
            index,
            duration: const Duration(milliseconds: 280),
            curve: Curves.easeOutCubic,
          )
          .whenComplete(() {
        if (mounted && _programmaticTargetTab == index) {
          _programmaticTargetTab = null;
        }
      });
    }
  }

  Future<void> _loadUserProgress() async {
    final loaded = await UserProgressService.loadProgress(_accountKey);
    final progress = loaded.syncForDate(DateTime.now());
    if (progress != loaded) {
      await UserProgressService.saveProgress(progress);
    }
    final savedName = await UserProgressService.getSavedUsername(_accountKey);
    if (!mounted) return;
    setState(() {
      _userProgress = progress;
      if (savedName != null && savedName.isNotEmpty) {
        _activeUserName = savedName;
      }
    });
    await _initCloudSync();
  }

  Future<void> _initCloudSync() async {
    final sync = FirebaseSyncService.instance;
    if (!sync.isAvailable) return;

    final user = sync.currentUser ??
        await sync.ensureSilentFirebaseUser(
          FirebaseSyncService.createGoogleSignIn(),
        );
    if (user == null || !mounted) return;

    _firebaseUid = user.uid;
    final cloudProfile = await sync.fetchUserProfile(
      uid: user.uid,
      fallbackAccountKey: _accountKey,
    );
    if (!mounted) return;

    if (cloudProfile.exists && cloudProfile.progress != null) {
      var synced = cloudProfile.progress!.syncForDate(DateTime.now());
      if ((synced.profilePhoto == null || synced.profilePhoto!.isEmpty) &&
          user.photoURL != null &&
          user.photoURL!.isNotEmpty) {
        synced = synced.copyWith(profilePhoto: user.photoURL);
      }
      await _applyCloudUserSnapshot(
        progress: synced,
        username: cloudProfile.username,
      );
      if (synced != cloudProfile.progress) {
        await sync.saveUserProfile(
          uid: user.uid,
          progress: synced,
          username: cloudProfile.username ?? _activeUserName,
          email: widget.userEmail,
        );
      }
    } else if (cloudProfile.errorMessage == null) {
      if ((_userProgress.profilePhoto == null ||
              _userProgress.profilePhoto!.isEmpty) &&
          user.photoURL != null &&
          user.photoURL!.isNotEmpty) {
        final seeded = _userProgress.copyWith(profilePhoto: user.photoURL);
        await _updateUserProgress(seeded);
      }
      await sync.saveUserProfile(
        uid: user.uid,
        progress: _userProgress,
        username: _activeUserName,
        email: widget.userEmail,
      );
    }

    _userCloudSub?.cancel();
    _userCloudSub = sync
        .watchUserProfile(uid: user.uid, fallbackAccountKey: _accountKey)
        .listen((profile) {
      if (!mounted || !profile.exists || profile.progress == null) return;
      final synced = profile.progress!.syncForDate(DateTime.now());
      _applyCloudUserSnapshot(progress: synced, username: profile.username);
    });

    _ensureGroupWatcher();
  }

  Future<void> _applyCloudUserSnapshot({
    required UserAccountProgress progress,
    String? username,
  }) async {
    final bool hasLiveWatchedGroup = progress.hasGroup &&
        _watchedGroupCode != null &&
        progress.inviteCode.trim().toUpperCase() == _watchedGroupCode;
    final effectiveProgress = hasLiveWatchedGroup
        ? progress.preserveLiveGroupState(
            liveGroupStreakDays: _cloudGroupStreakDays,
            liveGroupBestStreakDays: _cloudGroupBestStreakDays,
            liveIsUserDoneToday: _cloudIsUserDoneToday,
          )
        : progress;

    await UserProgressService.saveProgress(effectiveProgress);
    if (username != null && username.isNotEmpty) {
      await UserProgressService.saveUsername(_accountKey, username);
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('user_name', username);
    }
    if (!mounted) return;
    setState(() {
      _userProgress = effectiveProgress;
      if (username != null && username.isNotEmpty) {
        _activeUserName = username;
      }
    });
    _ensureGroupWatcher();
  }

  void _ensureGroupWatcher() {
    final sync = FirebaseSyncService.instance;
    final uid = _firebaseUid;
    final code = _userProgress.inviteCode.trim().toUpperCase();

    if (!_userProgress.hasGroup || code.isEmpty || uid == null || !sync.isAvailable) {
      _groupCloudSub?.cancel();
      _groupCloudSub = null;
      _watchedGroupCode = null;
      if (_cloudMembers != null ||
          _cloudGroupStreakDays != null ||
          _cloudGroupBestStreakDays != null ||
          _cloudIsUserDoneToday != null ||
          _cloudIsStreakRestoredToday != null ||
          _cloudLastStreakIncrementDate != null ||
          _cloudGroupLogs.isNotEmpty) {
        setState(() {
          _cloudMembers = null;
          _cloudGroupStreakDays = null;
          _cloudGroupBestStreakDays = null;
          _cloudIsUserDoneToday = null;
          _cloudIsStreakRestoredToday = null;
          _cloudLastStreakIncrementDate = null;
          _cloudGroupLogs = const [];
        });
      }
      return;
    }

    if (_watchedGroupCode == code) return;
    _watchedGroupCode = code;
    _groupCloudSub?.cancel();
    _groupCloudSub = sync.watchGroup(code).listen((group) {
      if (!mounted) return;
      if (group == null) {
        _handleMissingCloudGroup(code);
        return;
      }
      _onCloudGroupSnapshot(group, uid);
    });
  }

  Future<void> _handleMissingCloudGroup(String deletedCode) async {
    if (!_userProgress.hasGroup ||
        _userProgress.inviteCode.trim().toUpperCase() != deletedCode) {
      return;
    }
    final todayKey = UserAccountProgress.dateKeyFor(DateTime.now());
    final soloProgress = _userProgress.copyWith(
      hasGroup: false,
      isLeader: false,
      groupName: 'gerup ketat',
      inviteCode: '',
      streakDays: _effectivePersonalStreak,
      groupBestStreakDays: 0,
      isUserCompleted: _userProgress.lastCompletedDate == todayKey,
      clearGroupCreatedAt: true,
    );
    await _updateUserProgress(soloProgress);
    if (!mounted) return;
    setState(() {
      _cloudMembers = null;
      _cloudGroupStreakDays = null;
      _cloudGroupBestStreakDays = null;
      _cloudGroupRestoresLeft = null;
      _cloudGroupIsPro = null;
      _cloudIsUserDoneToday = null;
      _cloudIsStreakRestoredToday = null;
      _cloudLastStreakIncrementDate = null;
      _cloudGroupLogs = const [];
    });
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text('Group no longer exists. Switched back to solo mode.'),
        backgroundColor: Color(0xFF1A1D1E),
      ),
    );
  }

  Future<void> _onCloudGroupSnapshot(
    CloudGroupSnapshot group,
    String uid,
  ) async {
    if (_userProgress.hasGroup &&
        _userProgress.inviteCode.toUpperCase() == group.inviteCode &&
        !group.containsMember(uid) &&
        group.kickedUids.contains(uid)) {
      final todayKey = UserAccountProgress.dateKeyFor(DateTime.now());
      final cooldownEnd = DateTime.now().add(const Duration(days: 7));
      final kickedProgress = _userProgress.copyWith(
        hasGroup: false,
        isLeader: false,
        groupName: 'gerup ketat',
        inviteCode: '',
        streakDays: _userProgress.personalStreakDays,
        groupBestStreakDays: 0,
        isUserCompleted: _userProgress.lastCompletedDate == todayKey,
        cooldownUntil: cooldownEnd,
        clearGroupCreatedAt: true,
      );
      await _updateUserProgress(kickedProgress);
      if (!mounted) return;
      setState(() {
        _cloudGroupStreakDays = null;
        _cloudGroupBestStreakDays = null;
        _cloudGroupRestoresLeft = null;
        _cloudGroupIsPro = null;
        _cloudIsUserDoneToday = null;
        _cloudGroupLogs = const [];
      });
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('You were removed from the group (7-day cooldown active).'),
          backgroundColor: Colors.redAccent,
        ),
      );
      return;
    }

    final todayKey = UserAccountProgress.dateKeyFor(DateTime.now());
    final mappedMembers = group.members
        .map(
          (m) => GroupMemberItem(
            id: m.uid,
            initials: m.initials,
            name: m.name,
            role: m.isLeader ? 'Leader' : 'Member',
            isLeader: m.isLeader,
            isCurrentUser: m.uid == uid,
            isDone: m.isDoneOn(todayKey),
            profilePhoto: m.profilePhoto,
          ),
        )
        .toList();

    final now = DateTime.now();
    final isLeader = group.leaderUid == uid;
    final currentMember = group.members.where((m) => m.uid == uid).firstOrNull;
    final bool isDoneInGroupToday = currentMember?.isDoneOn(todayKey) ?? false;
    final syncedStreak = group.effectiveStreakForDate(now);
    final syncedBest = group.bestStreakDays > syncedStreak
        ? group.bestStreakDays
        : syncedStreak;
    final sharedRestores = group.effectiveRestoresForMonth(
      UserAccountProgress.monthKeyFor(now),
    );
    final groupIsPro = group.isGroupPro;
    if (group.streakDays > 0 && syncedStreak == 0) {
      unawaited(
        FirebaseSyncService.instance.resetGroupStreakIfMissed(
          inviteCode: group.inviteCode,
        ),
      );
    }

    final updated = _userProgress.copyWith(
      hasGroup: true,
      groupName: group.groupName,
      isLeader: isLeader,
      inviteCode: group.inviteCode,
      memberCount: mappedMembers.length,
      maxMembers: group.maxMembers,
      workoutDifficulty: group.workoutDifficulty,
      groupCreatedAt: group.createdAt ?? _userProgress.groupCreatedAt,
      streakDays: syncedStreak,
      groupBestStreakDays: syncedBest,
      isUserCompleted: isDoneInGroupToday,
    ).syncForDate(now);

    final needsCloudUserSync =
        updated.streakDays != _userProgress.streakDays ||
        updated.groupBestStreakDays != _userProgress.groupBestStreakDays ||
        updated.currentActiveDay != _userProgress.currentActiveDay ||
        updated.isUserCompleted != _userProgress.isUserCompleted;

    await UserProgressService.saveProgress(updated);
    if (needsCloudUserSync) {
      unawaited(
        FirebaseSyncService.instance.saveUserProfile(
          uid: uid,
          progress: updated,
          username: _activeUserName,
          email: widget.userEmail,
        ),
      );
    }
    if (!mounted) return;
    setState(() {
      _userProgress = updated;
      _cloudMembers = mappedMembers;
      _cloudGroupStreakDays = syncedStreak;
      _cloudGroupBestStreakDays = syncedBest;
      _cloudGroupRestoresLeft = sharedRestores;
      _cloudGroupIsPro = groupIsPro;
      _cloudIsUserDoneToday = isDoneInGroupToday;
      _cloudIsStreakRestoredToday = group.isRestoredOn(todayKey);
      _cloudLastStreakIncrementDate = group.lastStreakIncrementDate;
      _cloudGroupLogs = group.activityLogs;
    });
  }

  bool _isCloudRestoreWindowExpired(DateTime now) {
    final lastInc = _cloudLastStreakIncrementDate;
    if (lastInc == null) return false;
    final parsed = DateTime.tryParse(lastInc);
    if (parsed == null) return false;
    final lastDateOnly = DateTime(parsed.year, parsed.month, parsed.day);
    final todayDateOnly = DateTime(now.year, now.month, now.day);
    return todayDateOnly.difference(lastDateOnly).inDays >= 2 && now.hour >= 13;
  }

  bool _isCloudPastDeadline(DateTime now) {
    final lastInc = _cloudLastStreakIncrementDate;
    if (lastInc != null) {
      final parsed = DateTime.tryParse(lastInc);
      if (parsed != null) {
        final lastDateOnly = DateTime(parsed.year, parsed.month, parsed.day);
        final todayDateOnly = DateTime(now.year, now.month, now.day);
        if (todayDateOnly.difference(lastDateOnly).inDays >= 2) {
          return true;
        }
      }
    }
    return now.hour >= 13;
  }

  Future<void> _handleNameChanged(String newName) async {
    setState(() {
      _activeUserName = newName;
    });
    await UserProgressService.saveUsername(_accountKey, newName);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('user_name', newName);
    final uid = _firebaseUid;
    if (uid != null) {
      await FirebaseSyncService.instance.saveUserProfile(
        uid: uid,
        progress: _userProgress,
        username: newName,
        email: widget.userEmail,
      );
      if (_userProgress.hasGroup) {
        await FirebaseSyncService.instance.updateMemberCompletion(
          inviteCode: _userProgress.inviteCode,
          uid: uid,
          userName: newName,
          isCompletedToday: _userProgress.isUserCompleted,
          currentActiveDay: _userProgress.currentActiveDay,
          profilePhoto: _userProgress.profilePhoto,
        );
      }
    }
  }

  Future<void> _handlePhotoChanged(String? newPhoto) async {
    final trimmed = newPhoto?.trim();
    final updated = (trimmed != null && trimmed.isNotEmpty)
        ? _userProgress.copyWith(profilePhoto: trimmed)
        : _userProgress.copyWith(clearProfilePhoto: true);
    await _updateUserProgress(updated);

    final uid = _firebaseUid;
    if (uid != null && updated.hasGroup) {
      await FirebaseSyncService.instance.updateGroupMemberPhoto(
        inviteCode: updated.inviteCode,
        uid: uid,
        profilePhoto: updated.profilePhoto,
      );
    }
  }

  Future<void> _updateUserProgress(UserAccountProgress updated) async {
    setState(() {
      _userProgress = updated;
    });
    await UserProgressService.saveProgress(updated);
    final uid = _firebaseUid;
    if (uid != null) {
      await FirebaseSyncService.instance.saveUserProfile(
        uid: uid,
        progress: updated,
        username: _activeUserName,
        email: widget.userEmail,
      );
    }
    _ensureGroupWatcher();
  }

  int get _effectivePersonalStreak => _userProgress.hasGroup
      ? _userProgress.personalStreakDays
      : (_userProgress.personalStreakDays > _userProgress.streakDays
          ? _userProgress.personalStreakDays
          : _userProgress.streakDays);

  void _onToggleWorkout() async {
    final newCompleted = !_userProgress.isUserCompleted;
    int newStreak = _userProgress.streakDays;
    int newPersonalStreak = _effectivePersonalStreak;
    if (newCompleted) {
      newStreak += 1;
      if (!_userProgress.hasGroup) {
        newPersonalStreak += 1;
      }
    } else {
      newStreak = (newStreak > 0) ? newStreak - 1 : 0;
      if (!_userProgress.hasGroup) {
        newPersonalStreak = (newPersonalStreak > 0) ? newPersonalStreak - 1 : 0;
      }
    }
    final todayKey = UserAccountProgress.dateKeyFor(DateTime.now());

    final updated = _userProgress.copyWith(
      isUserCompleted: newCompleted,
      streakDays: newStreak,
      personalStreakDays: newPersonalStreak,
      lastCompletedDate: newCompleted ? todayKey : null,
      clearLastCompletedDate: !newCompleted,
    );
    await _updateUserProgress(updated);

    final uid = _firebaseUid;
    if (uid != null && updated.hasGroup) {
      await FirebaseSyncService.instance.updateMemberCompletion(
        inviteCode: updated.inviteCode,
        uid: uid,
        userName: _activeUserName,
        isCompletedToday: newCompleted,
        currentActiveDay: updated.currentActiveDay,
      );
    }
  }

  Future<void> _recordCompletedWorkoutSession(
    WorkoutDayPlan plan,
    int durationSeconds,
    int totalReps,
  ) async {
    final now = DateTime.now();
    final todayKey = UserAccountProgress.dateKeyFor(now);
    final currentPersonal = _effectivePersonalStreak;
    final bool alreadyCompletedToday =
        _userProgress.isUserCompleted || _userProgress.lastCompletedDate == todayKey;
    final newPersonalStreak = alreadyCompletedToday
        ? (currentPersonal > 0 ? currentPersonal : 1)
        : currentPersonal + 1;
    final int currentActiveStreak = _userProgress.hasGroup
        ? (_cloudGroupStreakDays ?? _userProgress.streakDays)
        : _userProgress.streakDays;
    final newGroupOrActiveStreak = alreadyCompletedToday
        ? currentActiveStreak
        : (_userProgress.hasGroup ? currentActiveStreak : newPersonalStreak);
    // Di dalam grup, hari aktif selalu dikunci ke hari kalender grup agar seluruh anggota sama
    // dan melakukan 2x workout di hari yang sama tidak memajukan hari program.
    final int nextActiveDay = _userProgress.hasGroup
        ? _userProgress.computeEffectiveActiveDay(now: now)
        : (alreadyCompletedToday
            ? _userProgress.currentActiveDay
            : (plan.dayNumber >= _userProgress.currentActiveDay
                ? (plan.dayNumber < 30 ? plan.dayNumber + 1 : 30)
                : _userProgress.currentActiveDay));

    final entry = WorkoutHistoryEntry(
      dayNumber: plan.dayNumber,
      category: plan.category,
      exerciseNames: plan.exerciseNames,
      completedAt: now,
      durationSeconds: durationSeconds,
      totalReps: totalReps,
      isRestDay: plan.isRestDay,
    );

    final updated = _userProgress.copyWith(
      currentActiveDay: nextActiveDay,
      isUserCompleted: true,
      streakDays: newGroupOrActiveStreak,
      personalStreakDays: newPersonalStreak,
      lastCompletedDate: todayKey,
      workoutHistory: [..._userProgress.workoutHistory, entry],
    );
    await _updateUserProgress(updated);

    final uid = _firebaseUid;
    if (uid != null && updated.hasGroup) {
      await FirebaseSyncService.instance.updateMemberCompletion(
        inviteCode: updated.inviteCode,
        uid: uid,
        userName: _activeUserName,
        isCompletedToday: true,
        currentActiveDay: nextActiveDay,
        completedDayNumber: plan.dayNumber,
      );
    }
  }

  void _onAdvanceDay() async {
    if (_userProgress.currentActiveDay >= 30) return;
    final updated = _userProgress.copyWith(
      currentActiveDay: _userProgress.currentActiveDay + 1,
      isUserCompleted: false,
    );
    await _updateUserProgress(updated);
  }

  void _switchToGroupTab() {
    _navigateToTab(1);
  }

  void _onWorkoutCompletedSession() {
    if (_userProgress.hasGroup) {
      _navigateToTab(1); // Group tab
    } else {
      _navigateToTab(2); // Reports / History tab
    }
  }

  // MODAL 1: JOIN GROUP MODAL (Identik 1:1 dengan dashboard_screen.html #joinGroupModal)
  void _showJoinGroupModal(BuildContext context) {
    if (_userProgress.hasGroup) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Anda sudah memiliki grup workout'),
          backgroundColor: Colors.redAccent,
        ),
      );
      return;
    }

    final codeController = TextEditingController();
    String? errorText;

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
      ),
      builder: (context) {
        return StatefulBuilder(
          builder: (context, setModalState) {
            return Padding(
              padding: EdgeInsets.only(
                left: 20,
                right: 20,
                top: 16,
                bottom: MediaQuery.of(context).viewInsets.bottom + 24,
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // Sheet Handle
                  Center(
                    child: Container(
                      width: 40,
                      height: 4,
                      decoration: BoxDecoration(
                        color: const Color(0xFFE2E8F0),
                        borderRadius: BorderRadius.circular(2),
                      ),
                    ),
                  ),
                  const SizedBox(height: 14),

                  // Sheet Header
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: const [
                          Text(
                            'Join Group',
                            style: TextStyle(
                              fontSize: 16,
                              fontWeight: FontWeight.w800,
                              color: Color(0xFF1A1D1E),
                            ),
                          ),
                          SizedBox(height: 2),
                          Text(
                            'Enter a 6-character group invite code',
                            style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w500,
                              color: Color(0xFF8C949D),
                            ),
                          ),
                        ],
                      ),
                      GestureDetector(
                        onTap: () => Navigator.pop(context),
                        child: Container(
                          width: 30,
                          height: 30,
                          decoration: BoxDecoration(
                            color: const Color(0xFFF4F7F5),
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: const Icon(Icons.close, size: 16, color: Color(0xFF6B7280)),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 16),

                  // Form Group
                  const Text(
                    'Invite Code',
                    style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: Color(0xFF1A1D1E)),
                  ),
                  const SizedBox(height: 6),
                  TextField(
                    controller: codeController,
                    textAlign: TextAlign.center,
                    textCapitalization: TextCapitalization.characters,
                    style: const TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w800,
                      letterSpacing: 2.0,
                      color: Color(0xFF1A1D1E),
                    ),
                    decoration: InputDecoration(
                      hintText: 'e.g. WOK-123',
                      errorText: errorText,
                      filled: true,
                      fillColor: const Color(0xFFFAFCFB),
                      contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(12),
                        borderSide: const BorderSide(color: Color(0xFFE6ECE8), width: 1.5),
                      ),
                      focusedBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(12),
                        borderSide: const BorderSide(color: Color(0xFF00D09E), width: 1.5),
                      ),
                    ),
                  ),
                  const SizedBox(height: 16),

                  // Submit Button
                  SizedBox(
                    width: double.infinity,
                    height: 46,
                    child: ElevatedButton(
                      onPressed: () async {
                        final err = await _joinGroupByCode(codeController.text);
                        if (err != null) {
                          setModalState(() => errorText = err);
                          return;
                        }
                        if (!context.mounted) return;
                        Navigator.pop(context);
                        _navigateToTab(1);
                        ScaffoldMessenger.of(context).showSnackBar(
                          SnackBar(
                            content: const Text('Successfully joined group streak'),
                            backgroundColor: const Color(0xFF1A1D1E),
                            behavior: SnackBarBehavior.floating,
                            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                            duration: const Duration(seconds: 2),
                          ),
                        );
                      },
                      style: ElevatedButton.styleFrom(
                        backgroundColor: const Color(0xFF00D09E),
                        foregroundColor: Colors.white,
                        elevation: 0,
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                      ),
                      child: const Text('Join Group', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700)),
                    ),
                  ),
                ],
              ),
            );
          },
        );
      },
    );
  }

  // MODAL 2: CREATE GROUP MODAL (Identik 1:1 dengan dashboard_screen.html #createGroupModal)
  void _showCreateGroupModal(BuildContext context) {
    if (_userProgress.hasGroup) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Anda sudah memiliki grup workout'),
          backgroundColor: Colors.redAccent,
        ),
      );
      return;
    }

    final nameController = TextEditingController();
    String selectedDifficulty = _userProgress.workoutDifficulty;
    final int maxCap = _userProgress.isPro ? 10 : 4;
    String? errorText;

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
      ),
      builder: (context) {
        return StatefulBuilder(
          builder: (context, setModalState) {
            return Padding(
              padding: EdgeInsets.only(
                left: 20,
                right: 20,
                top: 16,
                bottom: MediaQuery.of(context).viewInsets.bottom + 24,
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // Sheet Handle
                  Center(
                    child: Container(
                      width: 40,
                      height: 4,
                      decoration: BoxDecoration(
                        color: const Color(0xFFE2E8F0),
                        borderRadius: BorderRadius.circular(2),
                      ),
                    ),
                  ),
                  const SizedBox(height: 14),

                  // Sheet Header
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Text(
                            'Create Group',
                            style: TextStyle(
                              fontSize: 16,
                              fontWeight: FontWeight.w800,
                              color: Color(0xFF1A1D1E),
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            _userProgress.isPro
                                ? 'Pro tier • 2 to 10 members'
                                : 'Free tier • 2 to 4 members',
                            style: const TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w500,
                              color: Color(0xFF8C949D),
                            ),
                          ),
                        ],
                      ),
                      GestureDetector(
                        onTap: () => Navigator.pop(context),
                        child: Container(
                          width: 30,
                          height: 30,
                          decoration: BoxDecoration(
                            color: const Color(0xFFF4F7F5),
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: const Icon(Icons.close, size: 16, color: Color(0xFF6B7280)),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 14),

                  // 1. Group Name
                  const Text(
                    'Group Name',
                    style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: Color(0xFF1A1D1E)),
                  ),
                  const SizedBox(height: 6),
                  TextField(
                    controller: nameController,
                    style: const TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                      color: Color(0xFF1A1D1E),
                    ),
                    decoration: InputDecoration(
                      hintText: 'e.g. Morning Squad',
                      errorText: errorText,
                      filled: true,
                      fillColor: const Color(0xFFFAFCFB),
                      contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(12),
                        borderSide: const BorderSide(color: Color(0xFFE6ECE8), width: 1.5),
                      ),
                      focusedBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(12),
                        borderSide: const BorderSide(color: Color(0xFF00D09E), width: 1.5),
                      ),
                    ),
                  ),
                  const SizedBox(height: 14),

                  // 2. Target Difficulty
                  const Text(
                    'Target Difficulty',
                    style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: Color(0xFF1A1D1E)),
                  ),
                  const SizedBox(height: 6),
                  _buildDifficultyOption(
                    title: 'Beginner',
                    desc: '3 sets • 8–10 reps • 45s rest (Light)',
                    isSelected: selectedDifficulty == 'Beginner',
                    onTap: () => setModalState(() => selectedDifficulty = 'Beginner'),
                  ),
                  const SizedBox(height: 6),
                  _buildDifficultyOption(
                    title: 'Intermediate',
                    desc: '3 sets • 15 reps • 30s rest (Moderate)',
                    isSelected: selectedDifficulty == 'Intermediate',
                    onTap: () => setModalState(() => selectedDifficulty = 'Intermediate'),
                  ),
                  const SizedBox(height: 6),
                  _buildDifficultyOption(
                    title: 'Advanced',
                    desc: '4 sets • 20 reps • 20s rest (Intense)',
                    isSelected: selectedDifficulty == 'Advanced',
                    onTap: () => setModalState(() => selectedDifficulty = 'Advanced'),
                  ),
                  const SizedBox(height: 14),

                  // 3. Auto Tier Capacity Info (Max Members per Tier)
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                    decoration: BoxDecoration(
                      color: const Color(0xFFFAFCFB),
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: const Color(0xFFE6ECE8), width: 1.5),
                    ),
                    child: Wrap(
                      alignment: WrapAlignment.spaceBetween,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      spacing: 8,
                      runSpacing: 6,
                      children: [
                        const Text(
                          'Group Capacity',
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                            color: Color(0xFF1A1D1E),
                          ),
                        ),
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                          decoration: BoxDecoration(
                            color: const Color(0xFF00D09E),
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: Text(
                            _userProgress.isPro
                                ? 'Pro Tier • Up to 10 Members'
                                : 'Free Tier • Up to 4 Members',
                            style: const TextStyle(
                              fontSize: 10.5,
                              fontWeight: FontWeight.w700,
                              color: Colors.white,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),

                  const SizedBox(height: 18),

                  // Submit Button
                  SizedBox(
                    width: double.infinity,
                    height: 46,
                    child: ElevatedButton(
                      onPressed: () async {
                        final gName = nameController.text.trim();
                        if (gName.isEmpty) {
                          setModalState(() => errorText = 'Group name cannot be empty');
                          return;
                        }

                        final err = await _createGroupAction(
                          name: gName,
                          difficulty: selectedDifficulty,
                          capacity: maxCap,
                        );
                        if (err != null) {
                          setModalState(() => errorText = err);
                          return;
                        }

                        if (!context.mounted) return;
                        Navigator.pop(context);
                        _navigateToTab(1);
                        ScaffoldMessenger.of(context).showSnackBar(
                          SnackBar(
                            content: Text('Group "$gName" created! Invite code: ${_userProgress.inviteCode}'),
                            backgroundColor: AppColors.primaryDark,
                          ),
                        );
                      },
                      style: ElevatedButton.styleFrom(
                        backgroundColor: const Color(0xFF00D09E),
                        foregroundColor: Colors.white,
                        elevation: 0,
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                      ),
                      child: const Text('Create Group', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700)),
                    ),
                  ),
                ],
              ),
            );
          },
        );
      },
    );
  }

  Widget _buildDifficultyOption({
    required String title,
    required String desc,
    required bool isSelected,
    required VoidCallback onTap,
  }) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        decoration: BoxDecoration(
          color: isSelected ? Colors.white : const Color(0xFFFAFCFB),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: isSelected ? const Color(0xFF00D09E) : const Color(0xFFE6ECE8),
            width: isSelected ? 2.0 : 1.5,
          ),
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: Color(0xFF1A1D1E)),
                ),
                Text(
                  desc,
                  style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w500, color: Color(0xFF6B7280)),
                ),
              ],
            ),
            Container(
              width: 18,
              height: 18,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: isSelected ? const Color(0xFF00D09E) : Colors.transparent,
                border: Border.all(
                  color: isSelected ? const Color(0xFF00D09E) : const Color(0xFFCBD5E1),
                  width: 2,
                ),
              ),
              child: isSelected
                  ? const Center(child: Icon(Icons.circle, size: 6, color: Colors.white))
                  : null,
            ),
          ],
        ),
      ),
    );
  }

  Future<String?> _joinGroupByCode(String rawCode) async {
    if (_userProgress.hasGroup) {
      return 'Anda sudah memiliki grup workout';
    }
    final remainingCooldown = _userProgress.remainingCooldownDays();
    if (remainingCooldown > 0) {
      return 'Anda belum bisa bergabung grup selama $remainingCooldown hari';
    }

    final inputCode = rawCode.trim().toUpperCase();
    if (inputCode.isEmpty) {
      return 'Invite code cannot be empty';
    }
    if (inputCode == 'FULL99') {
      return 'Grup sudah penuh (Max 4 members reached)';
    }
    if (inputCode == 'WAIT07') {
      return 'Anda belum bisa bergabung grup selama 7 hari';
    }

    final savedPersonal = _effectivePersonalStreak;
    final uid = _firebaseUid;
    if (uid != null && FirebaseSyncService.instance.isAvailable) {
      final res = await FirebaseSyncService.instance.joinGroup(
        inviteCode: inputCode,
        uid: uid,
        userName: _activeUserName,
        isUserCompleted: false,
        currentActiveDay: _userProgress.currentActiveDay,
        isPro: _userProgress.isPro,
        profilePhoto: _userProgress.profilePhoto,
      );
      if (res.success && res.group != null) {
        await _onCloudGroupSnapshot(res.group!, uid);
        final updated = _userProgress.copyWith(
          clearCooldown: true,
          isUserCompleted: false,
          personalStreakDays: savedPersonal,
        ).syncForDate(DateTime.now());
        await _updateUserProgress(updated);
        if (!mounted) return null;
        _navigateToTab(1);
        return null;
      }
      if (!res.fallbackAllowed) {
        return res.errorMessage ?? 'Invalid code.';
      }
    }

    if (inputCode == 'WOK-882' || inputCode.startsWith('WOK-')) {
      final updated = _userProgress.copyWith(
        hasGroup: true,
        groupName: 'gerup ketat',
        isLeader: false,
        inviteCode: inputCode,
        memberCount: 3,
        maxMembers: 4,
        isUserCompleted: false,
        personalStreakDays: savedPersonal,
        clearCooldown: true,
        groupCreatedAt: _userProgress.groupCreatedAt ?? DateTime.now(),
      );
      await _updateUserProgress(updated);
      if (!mounted) return null;
      _navigateToTab(1);
      return null;
    }

    return 'Invalid invite code. Check with your group leader.';
  }

  Future<String?> _createGroupAction({
    required String name,
    required String difficulty,
    required int capacity,
  }) async {
    if (_userProgress.hasGroup) {
      return 'Anda sudah memiliki grup workout';
    }
    final cleanName = name.trim();
    if (cleanName.isEmpty) {
      return 'Group name cannot be empty';
    }

    final savedPersonal = _effectivePersonalStreak;
    final uid = _firebaseUid;
    if (uid != null && FirebaseSyncService.instance.isAvailable) {
      final res = await FirebaseSyncService.instance.createGroup(
        uid: uid,
        userName: _activeUserName,
        groupName: cleanName,
        difficulty: difficulty,
        capacity: capacity,
        isUserCompleted: false,
        streakDays: 0,
        isPro: _userProgress.isPro,
        profilePhoto: _userProgress.profilePhoto,
      );
      if (res.success && res.group != null) {
        final updated = _userProgress.copyWith(
          hasGroup: true,
          isLeader: true,
          groupName: res.group!.groupName,
          inviteCode: res.group!.inviteCode,
          memberCount: res.group!.members.length,
          maxMembers: res.group!.maxMembers,
          workoutDifficulty: res.group!.workoutDifficulty,
          currentActiveDay: 1,
          streakDays: 0,
          groupBestStreakDays: 0,
          personalStreakDays: savedPersonal,
          isUserCompleted: false,
          groupCreatedAt: res.group!.createdAt ?? DateTime.now(),
          clearCooldown: true,
        );
        await _updateUserProgress(updated);
        await _onCloudGroupSnapshot(res.group!, uid);
        if (!mounted) return null;
        _navigateToTab(1);
        return null;
      }
      if (!res.fallbackAllowed) {
        return res.errorMessage ?? 'Gagal membuat grup di Firestore.';
      }
    }

    final randomCode = 'WOK-${100 + Random().nextInt(900)}';
    final updated = _userProgress.copyWith(
      hasGroup: true,
      isLeader: true,
      groupName: cleanName,
      inviteCode: randomCode,
      memberCount: 1,
      maxMembers: capacity,
      workoutDifficulty: difficulty,
      currentActiveDay: 1,
      streakDays: 0,
      groupBestStreakDays: 0,
      personalStreakDays: savedPersonal,
      isUserCompleted: false,
      groupCreatedAt: DateTime.now(),
      clearCooldown: true,
    );
    await _updateUserProgress(updated);
    if (!mounted) return null;
    _navigateToTab(1);
    return null;
  }

  // Handler: Keluar dari Grup (UC-06: menetapkan cooldown 7 hari di lokal & Firestore)
  void _handleLeaveGroup() async {
    final uid = _firebaseUid;
    final previousCode = _userProgress.inviteCode;
    if (uid != null && previousCode.isNotEmpty) {
      await FirebaseSyncService.instance.leaveGroup(
        inviteCode: previousCode,
        uid: uid,
      );
    }

    final todayKey = UserAccountProgress.dateKeyFor(DateTime.now());
    final cooldownEnd = DateTime.now().add(const Duration(days: 7));
    final updated = _userProgress.copyWith(
      hasGroup: false,
      isLeader: false,
      groupName: 'gerup ketat',
      inviteCode: '',
      streakDays: _userProgress.personalStreakDays,
      groupBestStreakDays: 0,
      isUserCompleted: _userProgress.lastCompletedDate == todayKey,
      cooldownUntil: cooldownEnd,
      clearGroupCreatedAt: true,
    );
    await _updateUserProgress(updated);
    if (mounted) {
      setState(() {
        _cloudGroupStreakDays = null;
        _cloudGroupBestStreakDays = null;
        _cloudGroupRestoresLeft = null;
        _cloudGroupIsPro = null;
        _cloudIsUserDoneToday = null;
        _cloudGroupLogs = const [];
      });
    }

    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text('You have left the group (7-day cooldown active).'),
        backgroundColor: Colors.redAccent,
      ),
    );
  }

  Future<String?> _handleJoinGroupFromScreenAsync(String code) async {
    final err = await _joinGroupByCode(code);
    if (!mounted) return err;
    if (err == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: const Text('Successfully joined group streak'),
          backgroundColor: const Color(0xFF1A1D1E),
          behavior: SnackBarBehavior.floating,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
          duration: const Duration(seconds: 2),
        ),
      );
    }
    return err;
  }

  void _handleCreateGroupFromScreen(String name, String difficulty, int capacity) async {
    final err = await _createGroupAction(
      name: name,
      difficulty: difficulty,
      capacity: capacity,
    );
    if (!mounted) return;
    if (err != null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(err),
          backgroundColor: Colors.redAccent,
        ),
      );
      return;
    }

    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('Group "$name" created! Invite Code: ${_userProgress.inviteCode}'),
        backgroundColor: const Color(0xFF1A1D1E),
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      ),
    );
  }

  Future<void> _handleDifficultyChanged(String difficulty) async {
    if (_userProgress.hasGroup && !_userProgress.isLeader) return;
    final updated = _userProgress.copyWith(workoutDifficulty: difficulty);
    await _updateUserProgress(updated);
    if (_userProgress.hasGroup && _userProgress.isLeader) {
      await FirebaseSyncService.instance.updateGroupDifficulty(
        inviteCode: _userProgress.inviteCode,
        difficulty: difficulty,
        actorUid: _firebaseUid,
      );
    }
  }

  Future<void> _handleUpgradePro() async {
    final bool canExpandGroup =
        !_userProgress.hasGroup || _userProgress.isLeader;
    final updated = _userProgress.copyWith(
      isPro: true,
      maxMembers: canExpandGroup ? 10 : _userProgress.maxMembers,
      restoresLeft: 5,
    );
    await _updateUserProgress(updated);
    if (_userProgress.hasGroup && _firebaseUid != null) {
      await FirebaseSyncService.instance.syncMemberProStatus(
        inviteCode: _userProgress.inviteCode,
        uid: _firebaseUid!,
        isPro: true,
      );
    }
  }

  Future<bool> _processMidtransUpgradePayment(String planLabel) async {
    final service = MidtransSandboxService.instance;
    final serverKey = await promptSandboxServerKeyIfNeeded(context, service);
    if (serverKey == null || !mounted) return false;

    bool loadingShown = true;
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => const AlertDialog(
        content: Row(
          children: [
            SizedBox(
              width: 22,
              height: 22,
              child: CircularProgressIndicator(strokeWidth: 2.5),
            ),
            SizedBox(width: 14),
            Expanded(
              child: Text('Menyiapkan transaksi Midtrans Sandbox...'),
            ),
          ],
        ),
      ),
    ).then((_) {
      loadingShown = false;
    });

    MidtransSnapTransaction tx;
    try {
      tx = await service.createSnapTransaction(
        serverKey: serverKey,
        planLabel: planLabel,
        customerName: _activeUserName,
        customerEmail: widget.userEmail,
      );
    } on MidtransException catch (e) {
      if (loadingShown && mounted) {
        Navigator.of(context, rootNavigator: true).pop();
        loadingShown = false;
      }
      if (e.isUnauthorized) {
        await service.clearSandboxServerKey();
      }
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(e.message)),
        );
      }
      return false;
    } catch (_) {
      if (loadingShown && mounted) {
        Navigator.of(context, rootNavigator: true).pop();
        loadingShown = false;
      }
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Gagal terhubung ke Midtrans Sandbox.'),
          ),
        );
      }
      return false;
    }

    if (loadingShown && mounted) {
      Navigator.of(context, rootNavigator: true).pop();
      loadingShown = false;
    }
    if (!mounted) return false;

    final paid = await Navigator.of(context).push<bool>(
      MaterialPageRoute(
        builder: (_) => MidtransCheckoutScreen(
          snapRedirectUrl: tx.redirectUrl,
          orderId: tx.orderId,
          planLabel: planLabel,
          serverKey: serverKey,
          service: service,
        ),
      ),
    );
    return paid == true;
  }

  Future<void> _handleRestoreQuotaChanged(int newQuota) async {
    if (_userProgress.hasGroup &&
        _firebaseUid != null &&
        FirebaseSyncService.instance.isAvailable) {
      setState(() {
        _cloudGroupRestoresLeft = newQuota;
      });
      return;
    }
    final updated = _userProgress.copyWith(
      restoresLeft: newQuota,
    );
    await _updateUserProgress(updated);
  }

  Future<void> _handleStreakRestoredToday() async {
    if (!_userProgress.hasGroup) return;
    await FirebaseSyncService.instance.restoreGroupStreak(
      inviteCode: _userProgress.inviteCode,
    );
  }

  Future<void> _handleKickMemberItem(GroupMemberItem member) async {
    if (_userProgress.hasGroup &&
        _userProgress.isLeader &&
        _firebaseUid != null &&
        member.id != _firebaseUid) {
      await FirebaseSyncService.instance.kickMember(
        inviteCode: _userProgress.inviteCode,
        targetUid: member.id,
        actorUid: _firebaseUid,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final List<GroupMemberItem>? effectiveMembers = _userProgress.hasGroup
        ? (_cloudMembers ??
            [
              GroupMemberItem(
                id: _firebaseUid ?? 'local_me',
                initials: FirebaseSyncService.initialsFor(_activeUserName),
                name: _activeUserName,
                role: _userProgress.isLeader ? 'Leader' : 'Member',
                isLeader: _userProgress.isLeader,
                isCurrentUser: true,
                isDone: _userProgress.isUserCompleted,
                profilePhoto: _userProgress.profilePhoto,
              ),
            ])
        : null;
    final int effectiveStreakDays = _userProgress.hasGroup
        ? (_cloudGroupStreakDays ?? _userProgress.streakDays)
        : _userProgress.streakDays;
    final int? effectiveBestStreak = _userProgress.hasGroup
        ? ((_cloudGroupBestStreakDays ?? _userProgress.groupBestStreakDays) >
                effectiveStreakDays
            ? (_cloudGroupBestStreakDays ?? _userProgress.groupBestStreakDays)
            : effectiveStreakDays)
        : null;
    final bool effectiveIsUserCompleted = _userProgress.hasGroup
        ? (_cloudIsUserDoneToday ?? _userProgress.isUserCompleted)
        : _userProgress.isUserCompleted;

    final List<Widget> screens = [
      DashboardScreen(
        userName: _activeUserName,
        currentActiveDay: _userProgress.currentActiveDay,
        streakDays: effectiveStreakDays,
        isUserCompleted: effectiveIsUserCompleted,
        isCurrentDayCompleted: _userProgress.hasGroup
            ? effectiveIsUserCompleted
            : (_userProgress.currentActiveDay >= 30 &&
                _userProgress.workoutHistory.any((e) => e.dayNumber == 30)),
        hasGroup: _userProgress.hasGroup,
        groupName: _userProgress.groupName,
        isLeader: _userProgress.isLeader,
        workoutDifficulty: _userProgress.workoutDifficulty,
        groupMembers: effectiveMembers,
        isGroupStreakLit: _cloudMembers == null
            ? null
            : ((_cloudMembers!.isNotEmpty &&
                    _cloudMembers!.every((m) => m.isDone)) ||
                (_cloudIsStreakRestoredToday ?? false)),
        onToggleWorkout: _onToggleWorkout,
        onAdvanceDay: _userProgress.hasGroup ? null : _onAdvanceDay,
        onViewGroup: _switchToGroupTab,
        onJoinGroupTap: () => _showJoinGroupModal(context),
        onCreateGroupTap: () => _showCreateGroupModal(context),
        onWorkoutCompletedSession: _onWorkoutCompletedSession,
        onRecordWorkoutSession: _recordCompletedWorkoutSession,
        onSoloDifficultyChanged: _handleDifficultyChanged,
      ),
      GroupScreen(
        userName: _activeUserName,
        currentActiveDay: _userProgress.currentActiveDay,
        streakDays: effectiveStreakDays,
        isUserCompleted: effectiveIsUserCompleted,
        hasGroup: _userProgress.hasGroup,
        groupName: _userProgress.groupName,
        isLeader: _userProgress.isLeader,
        inviteCode: _userProgress.inviteCode,
        memberCount: _userProgress.memberCount,
        maxMembers: _userProgress.maxMembers,
        isPro: _userProgress.isPro,
        isGroupPro: _userProgress.hasGroup ? _cloudGroupIsPro : null,
        initialRestoresLeft: _userProgress.hasGroup
            ? (_cloudGroupRestoresLeft ?? _userProgress.restoresLeft)
            : _userProgress.restoresLeft,
        isPastDeadline: _userProgress.hasGroup
            ? _isCloudPastDeadline(DateTime.now())
            : null,
        isRestoreDeadlineExpired: _userProgress.hasGroup
            ? _isCloudRestoreWindowExpired(DateTime.now())
            : null,
        cooldownUntil: _userProgress.cooldownUntil,
        groupCreatedAt: _userProgress.groupCreatedAt,
        workoutDifficulty: _userProgress.workoutDifficulty,
        workoutHistory: _userProgress.workoutHistory,
        groupActivityLogs: (_firebaseUid != null &&
                FirebaseSyncService.instance.isAvailable)
            ? _cloudGroupLogs
            : null,
        bestStreakDays: effectiveBestStreak,
        onUpgradePro: _handleUpgradePro,
        onProcessUpgradePayment: _processMidtransUpgradePayment,
        onRestoreQuotaChanged: _handleRestoreQuotaChanged,
        onDifficultyChanged: _handleDifficultyChanged,
        onHistoryTap: () => _navigateToTab(2),
        onJoinGroupAsync: _handleJoinGroupFromScreenAsync,
        onCreateGroup: _handleCreateGroupFromScreen,
        onLeaveGroup: _handleLeaveGroup,
        cloudMembers: effectiveMembers,
        cloudIsStreakRestoredToday: _cloudIsStreakRestoredToday,
        onStreakRestoredToday: _handleStreakRestoredToday,
        onKickMemberItem: _handleKickMemberItem,
        onKickMember: (memberName, remainingCount) async {
          final updated = _userProgress.copyWith(
            memberCount: remainingCount,
          );
          await _updateUserProgress(updated);
        },
      ),
      HistoryScreen(
        historyEntries: _userProgress.workoutHistory,
        currentStreakDays: _effectivePersonalStreak,
      ),
      ProfileScreen(
        userName: _activeUserName,
        userEmail: widget.userEmail,
        profilePhoto: _userProgress.profilePhoto,
        googlePhotoUrl: FirebaseSyncService.instance.currentUser?.photoURL,
        hasGroup: _userProgress.hasGroup,
        groupName: _userProgress.groupName,
        isPro: _userProgress.isPro,
        restoresLeft: _userProgress.restoresLeft,
        onUpgradePro: _handleUpgradePro,
        onProcessUpgradePayment: _processMidtransUpgradePayment,
        onNameChanged: _handleNameChanged,
        onPhotoChanged: _handlePhotoChanged,
      ),
    ];

    return Scaffold(
      body: PageView(
        controller: _pageController,
        onPageChanged: (index) {
          if (_programmaticTargetTab != null) {
            if (index == _programmaticTargetTab) {
              _programmaticTargetTab = null;
            }
            return;
          }
          if (_currentIndex != index) {
            setState(() => _currentIndex = index);
          }
        },
        children: screens
            .map((screen) => _KeepAliveWrapper(child: screen))
            .toList(),
      ),
      // Bottom Navigation Bar Responsif (Bebas Overflow di Semua Layar & Identik dengan bottom-nav HTML)
      bottomNavigationBar: Container(
        decoration: BoxDecoration(
          color: Colors.white,
          border: const Border(top: BorderSide(color: Color(0xFFEEF2F0), width: 1)),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withOpacity(0.04),
              blurRadius: 18,
              offset: const Offset(0, -4),
            ),
          ],
        ),
        child: SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 6),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceAround,
              children: [
                _buildNavItem(0, Icons.calendar_today_rounded, 'Plan'),
                _buildNavItem(1, Icons.group_rounded, 'Group'),
                _buildNavItem(2, Icons.bar_chart_rounded, 'Reports'),
                _buildNavItem(3, Icons.person_rounded, 'Me'),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildNavItem(int index, IconData icon, String label) {
    final isSelected = _currentIndex == index;
    final color = isSelected ? const Color(0xFF00D09E) : const Color(0xFF9CA3AF);

    return GestureDetector(
      onTap: () => _navigateToTab(index),
      behavior: HitTestBehavior.opaque,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 22, color: color),
            const SizedBox(height: 2),
            Text(
              label,
              style: TextStyle(
                fontSize: 11,
                fontWeight: isSelected ? FontWeight.w700 : FontWeight.w600,
                color: color,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Helper wrapper to retain page state and scroll positions during PageView transitions.
class _KeepAliveWrapper extends StatefulWidget {
  final Widget child;
  const _KeepAliveWrapper({required this.child});

  @override
  State<_KeepAliveWrapper> createState() => _KeepAliveWrapperState();
}

class _KeepAliveWrapperState extends State<_KeepAliveWrapper>
    with AutomaticKeepAliveClientMixin {
  @override
  bool get wantKeepAlive => true;

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return widget.child;
  }
}
