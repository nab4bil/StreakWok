import 'package:flutter/material.dart';
import '../../../core/constants/app_colors.dart';

enum HelpFaqSection {
  all,
  camera,
  streak,
}

class HelpFaqScreen extends StatelessWidget {
  final HelpFaqSection initialSection;

  const HelpFaqScreen({
    super.key,
    this.initialSection = HelpFaqSection.all,
  });

  @override
  Widget build(BuildContext context) {
    final showCameraFirst = initialSection != HelpFaqSection.streak;

    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: AppBar(
        backgroundColor: AppColors.background,
        foregroundColor: AppColors.textMain,
        elevation: 0,
        scrolledUnderElevation: 0,
        title: const Text(
          'Help & FAQ',
          style: TextStyle(
            fontSize: 18,
            fontWeight: FontWeight.w800,
            color: AppColors.textMain,
          ),
        ),
      ),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(18, 8, 18, 28),
          children: [
            Container(
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: const Color(0xFFE8F9F3),
                borderRadius: BorderRadius.circular(18),
                border: Border.all(color: const Color(0xFFBCEBDC), width: 1.5),
              ),
              child: const Row(
                children: [
                  Icon(
                    Icons.lightbulb_outline_rounded,
                    color: Color(0xFF007A58),
                    size: 26,
                  ),
                  SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      'Quick tips to get smooth rep tracking and keep your group streak alive.',
                      style: TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w600,
                        color: Color(0xFF065F46),
                        height: 1.4,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 20),
            if (showCameraFirst) ...[
              _buildCameraSection(),
              const SizedBox(height: 22),
              _buildStreakSection(),
            ] else ...[
              _buildStreakSection(),
              const SizedBox(height: 22),
              _buildCameraSection(),
            ],
            const SizedBox(height: 22),
            _buildTroubleshootingSection(),
          ],
        ),
      ),
    );
  }

  Widget _buildCameraSection() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _buildSectionHeading(
          icon: Icons.videocam_outlined,
          title: 'Camera & Framing Guide',
        ),
        const SizedBox(height: 10),
        _buildInfoCard(
          children: const [
            _TipBullet(
              title: 'Lighting & Space',
              body:
                  'Work out in a well-lit spot and avoid bright windows directly behind you. Prop your phone 1.5 to 2 meters away so your full body fits from head to ankles.',
            ),
            Divider(height: 20, color: Color(0xFFF1F5F3)),
            _TipBullet(
              title: 'Push-up & Plank',
              body:
                  'Place the camera to your side so your hands, shoulders, hips, knees, and ankles stay in view the whole time.',
            ),
            Divider(height: 20, color: Color(0xFFF1F5F3)),
            _TipBullet(
              title: 'Squat & Lunges',
              body:
                  'Stand sideways or at a 45° angle from the camera. Step back until your shoulders and ankles are clearly visible.',
            ),
            Divider(height: 20, color: Color(0xFFF1F5F3)),
            _TipBullet(
              title: 'Sit-up & Leg Raises',
              body:
                  'Lie sideways on your mat so the camera sees your full profile from shoulders to feet.',
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildStreakSection() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _buildSectionHeading(
          icon: Icons.local_fire_department_rounded,
          title: 'Streak & Group Rules',
          iconColor: AppColors.flameRed,
        ),
        const SizedBox(height: 10),
        _buildInfoCard(
          children: const [
            _TipBullet(
              title: 'How Group Streaks Stay Lit',
              body:
                  'Everyone in your group needs to finish their daily workout to light up the group flame and add +1 day to the streak.',
            ),
            Divider(height: 20, color: Color(0xFFF1F5F3)),
            _TipBullet(
              title: '1:00 PM (13:00) Restore Window',
              body:
                  'If your group missed a day, you can still save the streak by tapping Restore Streak before 1:00 PM the next day. After 1:00 PM, the window closes and the streak resets.',
            ),
            Divider(height: 20, color: Color(0xFFF1F5F3)),
            _TipBullet(
              title: 'Monthly Streak Saves',
              body:
                  'Free groups get 3 streak restores per month. Groups with a Pro member get 5 restores per month and room for up to 10 teammates. Saves refresh automatically on the 1st of each month.',
            ),
            Divider(height: 20, color: Color(0xFFF1F5F3)),
            _TipBullet(
              title: '7-Day Wait After Leaving',
              body:
                  'Leaving or getting removed from a group starts a 7-day wait before you can join another group. You can still do solo workouts during that time!',
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildTroubleshootingSection() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _buildSectionHeading(
          icon: Icons.help_outline_rounded,
          title: 'Common Questions',
        ),
        const SizedBox(height: 10),
        _buildInfoCard(
          children: const [
            _TipBullet(
              title: 'What if the camera has trouble counting my reps?',
              body:
                  'Check the status badge at the top of the screen first. Step back so your whole body fits in frame, face sideways or at a 45° angle, and make sure the room has bright, even lighting.',
            ),
            Divider(height: 20, color: Color(0xFFF1F5F3)),
            _TipBullet(
              title: 'I accidentally denied camera permission. How do I fix it?',
              body:
                  'Tap "Open App Settings" on the camera screen, go to Permissions > Camera, turn it on, and head back to StreakWok.',
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildSectionHeading({
    required IconData icon,
    required String title,
    Color iconColor = AppColors.primary,
  }) {
    return Row(
      children: [
        Icon(icon, size: 20, color: iconColor),
        const SizedBox(width: 8),
        Text(
          title,
          style: const TextStyle(
            fontSize: 16,
            fontWeight: FontWeight.w800,
            color: AppColors.textMain,
          ),
        ),
      ],
    );
  }

  Widget _buildInfoCard({required List<Widget> children}) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: AppColors.border, width: 1.5),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: children,
      ),
    );
  }
}

class _TipBullet extends StatelessWidget {
  final String title;
  final String body;

  const _TipBullet({
    required this.title,
    required this.body,
  });

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          title,
          style: const TextStyle(
            fontSize: 14,
            fontWeight: FontWeight.w800,
            color: AppColors.textMain,
          ),
        ),
        const SizedBox(height: 4),
        Text(
          body,
          style: const TextStyle(
            fontSize: 13,
            color: Color(0xFF4B5563),
            height: 1.45,
          ),
        ),
      ],
    );
  }
}
