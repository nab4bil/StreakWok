import 'dart:convert';
import 'package:shared_preferences/shared_preferences.dart';

/// Model satu entri riwayat latihan harian (UC-02)
class WorkoutHistoryEntry {
  final int dayNumber;
  final String category;
  final List<String> exerciseNames;
  final DateTime completedAt;
  final int durationSeconds;
  final int totalReps;
  final bool isRestDay;

  const WorkoutHistoryEntry({
    required this.dayNumber,
    required this.category,
    required this.exerciseNames,
    required this.completedAt,
    required this.durationSeconds,
    this.totalReps = 0,
    this.isRestDay = false,
  });

  String get formattedTitle => isRestDay
      ? 'Day $dayNumber | Rest & Recovery'
      : 'Day $dayNumber | ${exerciseNames.join(' • ')}';

  Map<String, dynamic> toJson() => {
        'dayNumber': dayNumber,
        'category': category,
        'exerciseNames': exerciseNames,
        'completedAt': completedAt.toIso8601String(),
        'durationSeconds': durationSeconds,
        'totalReps': totalReps,
        'isRestDay': isRestDay,
      };

  factory WorkoutHistoryEntry.fromJson(Map<String, dynamic> json) {
    return WorkoutHistoryEntry(
      dayNumber: (json['dayNumber'] as num?)?.toInt() ?? 1,
      category: (json['category'] as String?) ?? 'Workout',
      exerciseNames: (json['exerciseNames'] as List<dynamic>?)
              ?.map((e) => e.toString())
              .toList() ??
          const [],
      completedAt: DateTime.tryParse((json['completedAt'] as String?) ?? '') ??
          DateTime.now(),
      durationSeconds: (json['durationSeconds'] as num?)?.toInt() ?? 0,
      totalReps: (json['totalReps'] as num?)?.toInt() ?? 0,
      isRestDay: (json['isRestDay'] as bool?) ?? false,
    );
  }
}

/// Model log harian nyata untuk Group History (tersinkronisasi per tanggal di grup)
class GroupActivityLogEntry {
  final String dateKey;
  final int dayNumber;
  final String category;
  final List<String> exerciseNames;
  final bool isRestDay;
  final List<String> completedMemberNames;
  final int totalMembers;
  final bool isRestored;
  final DateTime completedAt;

  const GroupActivityLogEntry({
    required this.dateKey,
    required this.dayNumber,
    required this.category,
    required this.exerciseNames,
    this.isRestDay = false,
    this.completedMemberNames = const [],
    this.totalMembers = 1,
    this.isRestored = false,
    required this.completedAt,
  });

  String get formattedTitle => isRestDay
      ? 'Day $dayNumber | Rest & Recovery'
      : 'Day $dayNumber | ${exerciseNames.join(' • ')}';

  bool get isCompleteOrRestored =>
      isRestored ||
      (totalMembers > 0 && completedMemberNames.length >= totalMembers);

  Map<String, dynamic> toMap() => {
        'dateKey': dateKey,
        'dayNumber': dayNumber,
        'category': category,
        'exerciseNames': exerciseNames,
        'isRestDay': isRestDay,
        'completedMemberNames': completedMemberNames,
        'totalMembers': totalMembers,
        'isRestored': isRestored,
        'completedAt': completedAt.toIso8601String(),
      };

  factory GroupActivityLogEntry.fromMap(
    String key,
    Map<String, dynamic> map,
  ) {
    final parsedDate = DateTime.tryParse((map['completedAt'] as String?) ?? '') ??
        DateTime.tryParse(key) ??
        DateTime.now();
    return GroupActivityLogEntry(
      dateKey: (map['dateKey'] as String?) ?? key,
      dayNumber: (map['dayNumber'] as num?)?.toInt() ?? 1,
      category: (map['category'] as String?) ?? 'Workout',
      exerciseNames: (map['exerciseNames'] as List<dynamic>?)
              ?.map((e) => e.toString())
              .toList() ??
          const [],
      isRestDay: (map['isRestDay'] as bool?) ?? false,
      completedMemberNames: (map['completedMemberNames'] as List<dynamic>?)
              ?.map((e) => e.toString())
              .toList() ??
          const [],
      totalMembers: (map['totalMembers'] as num?)?.toInt() ?? 1,
      isRestored: (map['isRestored'] as bool?) ?? false,
      completedAt: parsedDate,
    );
  }
}

/// Model progres harian & streak spesifik per akun pengguna
class UserAccountProgress {
  final String accountKey;
  final int currentActiveDay;
  final int streakDays;
  final bool isUserCompleted;
  final bool hasGroup;
  final String groupName;
  final bool isLeader;
  final String inviteCode;
  final int memberCount;
  final int maxMembers;
  final bool isPro;
  final int restoresLeft;
  final DateTime? cooldownUntil;
  final List<WorkoutHistoryEntry> workoutHistory;
  final String workoutDifficulty;
  final DateTime? groupCreatedAt;
  final String? lastQuotaResetMonth;
  final String? lastCompletedDate;
  final int personalStreakDays;
  final int groupBestStreakDays;
  final String? profilePhoto;

  const UserAccountProgress({
    required this.accountKey,
    this.currentActiveDay = 1,
    this.streakDays = 0,
    this.isUserCompleted = false,
    this.hasGroup = false,
    this.groupName = 'gerup ketat',
    this.isLeader = false,
    this.inviteCode = 'WOK-882',
    this.memberCount = 3,
    this.maxMembers = 4,
    this.isPro = false,
    this.restoresLeft = 3,
    this.cooldownUntil,
    this.workoutHistory = const [],
    this.workoutDifficulty = 'Intermediate',
    this.groupCreatedAt,
    this.lastQuotaResetMonth,
    this.lastCompletedDate,
    this.personalStreakDays = 0,
    this.groupBestStreakDays = 0,
    this.profilePhoto,
  });

  static String monthKeyFor(DateTime date) =>
      '${date.year}-${date.month.toString().padLeft(2, '0')}';

  static String dateKeyFor(DateTime date) =>
      '${date.year}-${date.month.toString().padLeft(2, '0')}-${date.day.toString().padLeft(2, '0')}';

  /// Mengembalikan true apabila user masih dalam masa penalti cooldown keluar grup (UC-06 / UC-07).
  bool isOnCooldown({DateTime? now}) {
    final until = cooldownUntil;
    if (until == null) return false;
    return until.isAfter(now ?? DateTime.now());
  }

  /// Menghitung sisa hari cooldown dibulatkan ke atas (1..7) atau 0 jika bebas cooldown.
  int remainingCooldownDays({DateTime? now}) {
    final ref = now ?? DateTime.now();
    final until = cooldownUntil;
    if (until == null || !until.isAfter(ref)) return 0;
    final diffSeconds = until.difference(ref).inSeconds;
    if (diffSeconds <= 0) return 0;
    return (diffSeconds / Duration.secondsPerDay).ceil().clamp(1, 7);
  }

  /// UC-08: Menghitung hari aktif program berdasarkan selisih hari ini dengan tanggal awal grup dibuat.
  /// Di dalam grup, semua anggota selalu dikunci ke hari kalender grup yang sama agar tidak selisih hari.
  int computeEffectiveActiveDay({DateTime? now}) {
    final clampedStored = currentActiveDay.clamp(1, 30);
    if (!hasGroup || groupCreatedAt == null) return clampedStored;
    final ref = now ?? DateTime.now();
    final startDate = DateTime(groupCreatedAt!.year, groupCreatedAt!.month, groupCreatedAt!.day);
    final currentDate = DateTime(ref.year, ref.month, ref.day);
    return (currentDate.difference(startDate).inDays + 1).clamp(1, 30);
  }

  /// Menyelaraskan pergantian hari program (UC-08) untuk solo maupun grup,
  /// reset streak bila bolong >= 1 hari penuh, & reset kuota restore bulanan (UC-12).
  UserAccountProgress syncForDate(DateTime now) {
    final currentMonth = monthKeyFor(now);
    final todayKey = dateKeyFor(now);
    final bool calendarDayChanged =
        lastCompletedDate != null && lastCompletedDate != todayKey;
    final int effectiveDay = hasGroup
        ? computeEffectiveActiveDay(now: now)
        : currentActiveDay.clamp(1, 30);
    final bool dayAdvanced = effectiveDay > currentActiveDay;
    final bool dayChanged = effectiveDay != currentActiveDay;
    final bool monthChanged =
        lastQuotaResetMonth != null && lastQuotaResetMonth != currentMonth;

    bool missedPreviousDay = false;
    if (lastCompletedDate != null) {
      final parsedLast = DateTime.tryParse(lastCompletedDate!);
      if (parsedLast != null) {
        final lastDateOnly =
            DateTime(parsedLast.year, parsedLast.month, parsedLast.day);
        final todayDateOnly = DateTime(now.year, now.month, now.day);
        if (todayDateOnly.difference(lastDateOnly).inDays >= 2 &&
            (streakDays > 0 || personalStreakDays > 0)) {
          missedPreviousDay = true;
        }
      }
    }

    if (!dayChanged &&
        !calendarDayChanged &&
        !missedPreviousDay &&
        !monthChanged &&
        lastQuotaResetMonth == currentMonth) {
      return this;
    }

    return copyWith(
      currentActiveDay: effectiveDay,
      streakDays: missedPreviousDay ? 0 : streakDays,
      personalStreakDays: missedPreviousDay ? 0 : personalStreakDays,
      isUserCompleted:
          (dayAdvanced || calendarDayChanged) ? false : isUserCompleted,
      restoresLeft: monthChanged ? (isPro ? 5 : 3) : restoresLeft,
      lastQuotaResetMonth: currentMonth,
    );
  }

  /// Melindungi nilai streak & status grup yang live dari dokumen `groups/{code}`
  /// agar snapshot `users/{uid}` yang lebih lama tidak menimpa angka streak kembali ke 0.
  UserAccountProgress preserveLiveGroupState({
    required int? liveGroupStreakDays,
    required int? liveGroupBestStreakDays,
    required bool? liveIsUserDoneToday,
    DateTime? now,
  }) {
    if (!hasGroup) return this;
    final merged = copyWith(
      streakDays: liveGroupStreakDays ?? streakDays,
      groupBestStreakDays: liveGroupBestStreakDays ?? groupBestStreakDays,
      isUserCompleted: liveIsUserDoneToday ?? isUserCompleted,
    );
    return merged.syncForDate(now ?? DateTime.now());
  }

  int get totalWorkoutsCount =>
      workoutHistory.where((entry) => !entry.isRestDay).length;

  int get totalWorkoutSeconds =>
      workoutHistory.fold<int>(0, (sum, entry) => sum + entry.durationSeconds);

  int get totalWorkoutMinutes => totalWorkoutSeconds ~/ 60;

  UserAccountProgress copyWith({
    String? accountKey,
    int? currentActiveDay,
    int? streakDays,
    bool? isUserCompleted,
    bool? hasGroup,
    String? groupName,
    bool? isLeader,
    String? inviteCode,
    int? memberCount,
    int? maxMembers,
    bool? isPro,
    int? restoresLeft,
    DateTime? cooldownUntil,
    bool clearCooldown = false,
    List<WorkoutHistoryEntry>? workoutHistory,
    String? workoutDifficulty,
    DateTime? groupCreatedAt,
    bool clearGroupCreatedAt = false,
    String? lastQuotaResetMonth,
    String? lastCompletedDate,
    bool clearLastCompletedDate = false,
    int? personalStreakDays,
    int? groupBestStreakDays,
    String? profilePhoto,
    bool clearProfilePhoto = false,
  }) {
    return UserAccountProgress(
      accountKey: accountKey ?? this.accountKey,
      currentActiveDay: currentActiveDay ?? this.currentActiveDay,
      streakDays: streakDays ?? this.streakDays,
      isUserCompleted: isUserCompleted ?? this.isUserCompleted,
      hasGroup: hasGroup ?? this.hasGroup,
      groupName: groupName ?? this.groupName,
      isLeader: isLeader ?? this.isLeader,
      inviteCode: inviteCode ?? this.inviteCode,
      memberCount: memberCount ?? this.memberCount,
      maxMembers: maxMembers ?? this.maxMembers,
      isPro: isPro ?? this.isPro,
      restoresLeft: restoresLeft ?? this.restoresLeft,
      cooldownUntil: clearCooldown ? null : (cooldownUntil ?? this.cooldownUntil),
      workoutHistory: workoutHistory ?? this.workoutHistory,
      workoutDifficulty: workoutDifficulty ?? this.workoutDifficulty,
      groupCreatedAt:
          clearGroupCreatedAt ? null : (groupCreatedAt ?? this.groupCreatedAt),
      lastQuotaResetMonth: lastQuotaResetMonth ?? this.lastQuotaResetMonth,
      lastCompletedDate: clearLastCompletedDate
          ? null
          : (lastCompletedDate ?? this.lastCompletedDate),
      personalStreakDays: personalStreakDays ?? this.personalStreakDays,
      groupBestStreakDays: groupBestStreakDays ?? this.groupBestStreakDays,
      profilePhoto:
          clearProfilePhoto ? null : (profilePhoto ?? this.profilePhoto),
    );
  }

  Map<String, dynamic> toMap({String? username, String? email}) => {
        if (username != null) 'username': username,
        if (email != null && email.isNotEmpty) 'email': email,
        'accountKey': accountKey,
        'currentActiveDay': currentActiveDay,
        'streakDays': streakDays,
        'personalStreakDays': personalStreakDays,
        'groupBestStreakDays': groupBestStreakDays,
        'isUserCompleted': isUserCompleted,
        'hasGroup': hasGroup,
        'groupName': groupName,
        'isLeader': isLeader,
        'inviteCode': inviteCode,
        'memberCount': memberCount,
        'maxMembers': maxMembers,
        'isPro': isPro,
        'restoresLeft': restoresLeft,
        'cooldownUntil': cooldownUntil?.toIso8601String(),
        'workoutDifficulty': workoutDifficulty,
        'groupCreatedAt': groupCreatedAt?.toIso8601String(),
        'lastQuotaResetMonth': lastQuotaResetMonth,
        'lastCompletedDate': lastCompletedDate,
        'profilePhoto': profilePhoto,
        'workoutHistory': workoutHistory.map((e) => e.toJson()).toList(),
      };

  factory UserAccountProgress.fromMap(
    String accountKey,
    Map<String, dynamic> map,
  ) {
    final isPro = (map['isPro'] as bool?) ?? false;
    final defaultRestores = isPro ? 5 : 3;
    final defaultMaxMembers = isPro ? 10 : 4;
    final rawHistory = map['workoutHistory'];
    final history = rawHistory is List
        ? rawHistory
            .whereType<Map>()
            .map((item) =>
                WorkoutHistoryEntry.fromJson(Map<String, dynamic>.from(item)))
            .toList()
        : const <WorkoutHistoryEntry>[];

    final cooldownRaw = map['cooldownUntil'] as String?;
    final groupCreatedRaw = map['groupCreatedAt'] as String?;
    final rawPhoto = (map['profilePhoto'] as String?)?.trim();

    return UserAccountProgress(
      accountKey: accountKey,
      currentActiveDay: (map['currentActiveDay'] as num?)?.toInt() ?? 1,
      streakDays: (map['streakDays'] as num?)?.toInt() ?? 0,
      isUserCompleted: (map['isUserCompleted'] as bool?) ?? false,
      hasGroup: (map['hasGroup'] as bool?) ?? false,
      groupName: (map['groupName'] as String?) ?? 'gerup ketat',
      isLeader: (map['isLeader'] as bool?) ?? false,
      inviteCode: (map['inviteCode'] as String?) ?? 'WOK-882',
      memberCount: (map['memberCount'] as num?)?.toInt() ?? 3,
      maxMembers: (map['maxMembers'] as num?)?.toInt() ?? defaultMaxMembers,
      isPro: isPro,
      restoresLeft: (map['restoresLeft'] as num?)?.toInt() ?? defaultRestores,
      cooldownUntil:
          cooldownRaw != null ? DateTime.tryParse(cooldownRaw) : null,
      workoutHistory: history,
      workoutDifficulty:
          (map['workoutDifficulty'] as String?) ?? 'Intermediate',
      groupCreatedAt:
          groupCreatedRaw != null ? DateTime.tryParse(groupCreatedRaw) : null,
      lastQuotaResetMonth: map['lastQuotaResetMonth'] as String?,
      lastCompletedDate: map['lastCompletedDate'] as String?,
      personalStreakDays:
          (map['personalStreakDays'] as num?)?.toInt() ?? 0,
      groupBestStreakDays:
          (map['groupBestStreakDays'] as num?)?.toInt() ?? 0,
      profilePhoto:
          (rawPhoto != null && rawPhoto.isNotEmpty) ? rawPhoto : null,
    );
  }
}

/// Service untuk menyimpan dan memuat progres akun secara terisolasi (per-account persistence)
class UserProgressService {
  static final Map<String, UserAccountProgress> _memoryCache = {};

  static String getAccountKey({String? email, String? userId, String? userName}) {
    final raw = (email != null && email.trim().isNotEmpty)
        ? email.trim()
        : (userId != null && userId.trim().isNotEmpty)
            ? userId.trim()
            : (userName != null && userName.trim().isNotEmpty ? userName.trim() : 'default_user');
    return raw.toLowerCase().replaceAll(RegExp(r'[^a-zA-Z0-9_]'), '_');
  }

  /// Mengambil username yang sudah tersimpan untuk akun ini.
  /// Mengembalikan null jika akun baru dan belum pernah mendaftar/membuat username.
  static Future<String?> getSavedUsername(String accountKey) async {
    final prefs = await SharedPreferences.getInstance();
    final customName = prefs.getString('account_${accountKey}_username');
    if (customName != null && customName.trim().isNotEmpty) {
      return customName.trim();
    }
    return null;
  }

  /// Menyimpan username untuk akun baru
  static Future<void> saveUsername(String accountKey, String username) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('account_${accountKey}_username', username.trim());
  }

  static Future<UserAccountProgress> loadProgress(String accountKey) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final hasData = prefs.containsKey('progress_${accountKey}_current_day');

      if (!hasData) {
        final fresh = UserAccountProgress(
          accountKey: accountKey,
          currentActiveDay: 1,
          streakDays: 0,
          isUserCompleted: false,
          hasGroup: false,
          groupName: 'gerup ketat',
          isLeader: false,
          isPro: false,
          restoresLeft: 3,
        );
        _memoryCache[accountKey] = fresh;
        return fresh;
      }

      final isPro = prefs.getBool('progress_${accountKey}_is_pro') ?? false;
      final defaultRestores = isPro ? 5 : 3;
      final defaultMaxMembers = isPro ? 10 : 4;

      final cooldownRaw = prefs.getString('progress_${accountKey}_cooldown_until');
      final cooldownUntil =
          cooldownRaw != null ? DateTime.tryParse(cooldownRaw) : null;

      final groupCreatedRaw = prefs.getString('progress_${accountKey}_group_created_at');
      final groupCreatedAt =
          groupCreatedRaw != null ? DateTime.tryParse(groupCreatedRaw) : null;

      final historyJson = prefs.getString('progress_${accountKey}_workout_history');
      final List<WorkoutHistoryEntry> history = _decodeHistory(historyJson);

      final loaded = UserAccountProgress(
        accountKey: accountKey,
        currentActiveDay: prefs.getInt('progress_${accountKey}_current_day') ?? 1,
        streakDays: prefs.getInt('progress_${accountKey}_streak_days') ?? 0,
        isUserCompleted: prefs.getBool('progress_${accountKey}_is_completed') ?? false,
        hasGroup: prefs.getBool('progress_${accountKey}_has_group') ?? false,
        groupName: prefs.getString('progress_${accountKey}_group_name') ?? 'gerup ketat',
        isLeader: prefs.getBool('progress_${accountKey}_is_leader') ?? false,
        inviteCode: prefs.getString('progress_${accountKey}_invite_code') ?? 'WOK-882',
        memberCount: prefs.getInt('progress_${accountKey}_member_count') ?? 3,
        maxMembers: prefs.getInt('progress_${accountKey}_max_members') ?? defaultMaxMembers,
        isPro: isPro,
        restoresLeft: prefs.getInt('progress_${accountKey}_restores_left') ?? defaultRestores,
        cooldownUntil: cooldownUntil,
        workoutHistory: history,
        workoutDifficulty:
            prefs.getString('progress_${accountKey}_workout_difficulty') ?? 'Intermediate',
        groupCreatedAt: groupCreatedAt,
        lastQuotaResetMonth:
            prefs.getString('progress_${accountKey}_last_quota_reset_month'),
        lastCompletedDate:
            prefs.getString('progress_${accountKey}_last_completed_date'),
        personalStreakDays:
            prefs.getInt('progress_${accountKey}_personal_streak_days') ?? 0,
        groupBestStreakDays:
            prefs.getInt('progress_${accountKey}_group_best_streak_days') ?? 0,
        profilePhoto: prefs.getString('progress_${accountKey}_profile_photo'),
      );
      _memoryCache[accountKey] = loaded;
      return loaded;
    } catch (_) {
      return _memoryCache[accountKey] ?? UserAccountProgress(accountKey: accountKey);
    }
  }

  static List<WorkoutHistoryEntry> _decodeHistory(String? rawJson) {
    if (rawJson == null || rawJson.trim().isEmpty) return const [];
    try {
      final decoded = jsonDecode(rawJson);
      if (decoded is! List) return const [];
      return decoded
          .whereType<Map>()
          .map((item) => WorkoutHistoryEntry.fromJson(Map<String, dynamic>.from(item)))
          .toList();
    } catch (_) {
      return const [];
    }
  }

  static Future<void> saveProgress(UserAccountProgress progress) async {
    _memoryCache[progress.accountKey] = progress;
    final prefs = await SharedPreferences.getInstance();
    final key = progress.accountKey;
    await prefs.setInt('progress_${key}_current_day', progress.currentActiveDay);
    await prefs.setInt('progress_${key}_streak_days', progress.streakDays);
    await prefs.setInt('progress_${key}_personal_streak_days', progress.personalStreakDays);
    await prefs.setInt('progress_${key}_group_best_streak_days', progress.groupBestStreakDays);
    await prefs.setBool('progress_${key}_is_completed', progress.isUserCompleted);
    await prefs.setBool('progress_${key}_has_group', progress.hasGroup);
    await prefs.setString('progress_${key}_group_name', progress.groupName);
    await prefs.setBool('progress_${key}_is_leader', progress.isLeader);
    await prefs.setString('progress_${key}_invite_code', progress.inviteCode);
    await prefs.setInt('progress_${key}_member_count', progress.memberCount);
    await prefs.setInt('progress_${key}_max_members', progress.maxMembers);
    await prefs.setBool('progress_${key}_is_pro', progress.isPro);
    await prefs.setInt('progress_${key}_restores_left', progress.restoresLeft);

    if (progress.cooldownUntil != null) {
      await prefs.setString(
        'progress_${key}_cooldown_until',
        progress.cooldownUntil!.toIso8601String(),
      );
    } else {
      await prefs.remove('progress_${key}_cooldown_until');
    }

    await prefs.setString('progress_${key}_workout_difficulty', progress.workoutDifficulty);

    if (progress.groupCreatedAt != null) {
      await prefs.setString(
        'progress_${key}_group_created_at',
        progress.groupCreatedAt!.toIso8601String(),
      );
    } else {
      await prefs.remove('progress_${key}_group_created_at');
    }

    if (progress.lastQuotaResetMonth != null) {
      await prefs.setString(
        'progress_${key}_last_quota_reset_month',
        progress.lastQuotaResetMonth!,
      );
    }

    if (progress.lastCompletedDate != null) {
      await prefs.setString(
        'progress_${key}_last_completed_date',
        progress.lastCompletedDate!,
      );
    } else {
      await prefs.remove('progress_${key}_last_completed_date');
    }

    if (progress.profilePhoto != null && progress.profilePhoto!.isNotEmpty) {
      await prefs.setString(
        'progress_${key}_profile_photo',
        progress.profilePhoto!,
      );
    } else {
      await prefs.remove('progress_${key}_profile_photo');
    }

    await prefs.setString(
      'progress_${key}_workout_history',
      jsonEncode(progress.workoutHistory.map((e) => e.toJson()).toList()),
    );
  }
}
