import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// Shared validation & formatting rules for Group Invite Codes and Group Names
/// across both Dashboard modals and the Group tab.
class GroupInputValidator {
  static const int inviteCodeMaxLength = 7;
  static const int groupNameMinLength = 2;
  static const int groupNameMaxLength = 30;
  static const String inviteCodeHint = 'WOK-123';
  static const String inviteCodeHelper = '7-character code (e.g. WOK-123)';

  static final RegExp inviteCodePattern = RegExp(r'^WOK-\d{3}$');
  static final RegExp groupNamePattern = RegExp(r"^[a-zA-Z0-9\s.'&\-]+$");

  static String normalizeInviteCode(String raw) => raw.trim().toUpperCase();

  /// Returns null when valid, or a casual English error message.
  static String? validateInviteCode(String raw) {
    final code = normalizeInviteCode(raw);
    if (code.isEmpty) {
      return 'Enter your group invite code first.';
    }
    if (!inviteCodePattern.hasMatch(code)) {
      return 'Use the 7-character format like WOK-123.';
    }
    return null;
  }

  /// Returns null when valid, or a casual English error message.
  static String? validateGroupName(String raw) {
    final name = raw.trim();
    if (name.isEmpty) {
      return 'Give your group a name first.';
    }
    if (name.length < groupNameMinLength) {
      return 'Group name needs at least $groupNameMinLength characters.';
    }
    if (name.length > groupNameMaxLength) {
      return 'Keep the group name under $groupNameMaxLength characters.';
    }
    if (!groupNamePattern.hasMatch(name)) {
      return 'Use letters, numbers, spaces, or basic punctuation only.';
    }
    return null;
  }

  static List<TextInputFormatter> inviteCodeFormatters() => [
        FilteringTextInputFormatter.allow(RegExp(r'[a-zA-Z0-9\-]')),
        LengthLimitingTextInputFormatter(inviteCodeMaxLength),
        _UpperCaseTextFormatter(),
      ];

  static List<TextInputFormatter> groupNameFormatters() => [
        LengthLimitingTextInputFormatter(groupNameMaxLength),
      ];
}

class _UpperCaseTextFormatter extends TextInputFormatter {
  @override
  TextEditingValue formatEditUpdate(
    TextEditingValue oldValue,
    TextEditingValue newValue,
  ) {
    return newValue.copyWith(text: newValue.text.toUpperCase());
  }
}

enum GroupStreakState {
  active,
  waitingTeammates,
  needsRestore,
  broken,
}

class GroupStreakStatusInfo {
  final GroupStreakState state;
  final String label;
  final String countdownText;
  final Color bgColor;
  final Color borderColor;
  final Color textColor;
  final IconData icon;

  const GroupStreakStatusInfo({
    required this.state,
    required this.label,
    required this.countdownText,
    required this.bgColor,
    required this.borderColor,
    required this.textColor,
    required this.icon,
  });

  /// Computes explicit group streak status & live countdown to the 1:00 PM (13:00) window.
  static GroupStreakStatusInfo resolve({
    required bool allMembersDone,
    required bool isRestoredToday,
    required bool isPastDeadline,
    required bool isRestoreDeadlineExpired,
    DateTime? now,
  }) {
    final current = now ?? DateTime.now();
    final countdown = formatDeadlineCountdown(
      current,
      isExpired: isRestoreDeadlineExpired,
      isActive: allMembersDone || isRestoredToday,
    );

    if (allMembersDone || isRestoredToday) {
      return GroupStreakStatusInfo(
        state: GroupStreakState.active,
        label: 'Active',
        countdownText: countdown,
        bgColor: const Color(0xFFE8F9F3),
        borderColor: const Color(0xFFBCEBDC),
        textColor: const Color(0xFF007A58),
        icon: Icons.local_fire_department_rounded,
      );
    }

    if (isRestoreDeadlineExpired) {
      return GroupStreakStatusInfo(
        state: GroupStreakState.broken,
        label: 'Broken',
        countdownText: countdown,
        bgColor: const Color(0xFFFEF2F2),
        borderColor: const Color(0xFFFCA5A5),
        textColor: const Color(0xFFB91C1C),
        icon: Icons.heart_broken_rounded,
      );
    }

    if (isPastDeadline) {
      return GroupStreakStatusInfo(
        state: GroupStreakState.needsRestore,
        label: 'Needs Restore',
        countdownText: countdown,
        bgColor: const Color(0xFFFFFBEB),
        borderColor: const Color(0xFFFCD34D),
        textColor: const Color(0xFFB45309),
        icon: Icons.restore_rounded,
      );
    }

    return GroupStreakStatusInfo(
      state: GroupStreakState.waitingTeammates,
      label: 'Waiting on teammates',
      countdownText: countdown,
      bgColor: const Color(0xFFEFF6FF),
      borderColor: const Color(0xFFBFDBFE),
      textColor: const Color(0xFF1D4ED8),
      icon: Icons.schedule_rounded,
    );
  }

  static String formatDeadlineCountdown(
    DateTime now, {
    required bool isExpired,
    required bool isActive,
  }) {
    final todayCutoff = DateTime(now.year, now.month, now.day, 13, 0);
    if (isExpired) {
      return '1:00 PM restore window closed';
    }
    if (now.isBefore(todayCutoff)) {
      final diff = todayCutoff.difference(now);
      final hours = diff.inHours;
      final minutes = diff.inMinutes % 60;
      final timeLeft = hours > 0 ? '${hours}h ${minutes}m' : '${minutes}m';
      return isActive
          ? 'All set today • Next 1:00 PM check in $timeLeft'
          : '$timeLeft left until 1:00 PM deadline';
    }

    final tomorrowCutoff = todayCutoff.add(const Duration(days: 1));
    final diff = tomorrowCutoff.difference(now);
    final hours = diff.inHours;
    final minutes = diff.inMinutes % 60;
    final timeLeft = hours > 0 ? '${hours}h ${minutes}m' : '${minutes}m';
    return isActive
        ? 'Safe for today • Next 1:00 PM check in $timeLeft'
        : 'Past 1:00 PM today • Restore before 1:00 PM ($timeLeft)';
  }
}
