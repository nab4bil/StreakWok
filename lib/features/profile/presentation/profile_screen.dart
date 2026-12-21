import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:google_sign_in/google_sign_in.dart';
import 'package:image_picker/image_picker.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../../core/navigation/slide_page_route.dart';
import '../../../core/services/firebase_sync_service.dart';
import '../../../core/widgets/user_avatar.dart';
import '../../auth/presentation/login_screen.dart';
import '../../help/presentation/help_faq_screen.dart';
import 'about_app_screen.dart';
import 'upgrade_pro_sheet.dart';

class ProfileScreen extends StatefulWidget {
  final String userName;
  final String? userEmail;
  final String? profilePhoto;
  final String? googlePhotoUrl;
  final bool hasGroup;
  final String groupName;
  final bool isPro;
  final int restoresLeft;
  final VoidCallback? onUpgradePro;
  final Future<bool> Function(String planLabel)? onProcessUpgradePayment;
  final ValueChanged<String>? onNameChanged;
  final ValueChanged<String?>? onPhotoChanged;

  const ProfileScreen({
    super.key,
    required this.userName,
    this.userEmail,
    this.profilePhoto,
    this.googlePhotoUrl,
    this.hasGroup = false,
    this.groupName = '',
    this.isPro = false,
    this.restoresLeft = 3,
    this.onUpgradePro,
    this.onProcessUpgradePayment,
    this.onNameChanged,
    this.onPhotoChanged,
  });

  @override
  State<ProfileScreen> createState() => _ProfileScreenState();
}

class _ProfileScreenState extends State<ProfileScreen> {
  late String _currentName;
  String? _currentPhoto;
  final ImagePicker _imagePicker = ImagePicker();

  @override
  void initState() {
    super.initState();
    _currentName = widget.userName;
    _currentPhoto = widget.profilePhoto;
  }

  @override
  void didUpdateWidget(covariant ProfileScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.userName != widget.userName) {
      _currentName = widget.userName;
    }
    if (oldWidget.profilePhoto != widget.profilePhoto) {
      _currentPhoto = widget.profilePhoto;
    }
  }

  String? get _availableGooglePhotoUrl {
    final passed = widget.googlePhotoUrl?.trim();
    if (passed != null && passed.isNotEmpty) return passed;
    final firebasePhoto =
        FirebaseSyncService.instance.currentUser?.photoURL?.trim();
    if (firebasePhoto != null && firebasePhoto.isNotEmpty) {
      return firebasePhoto;
    }
    return null;
  }

  String? get _connectedEmail {
    final passed = widget.userEmail?.trim();
    if (passed != null && passed.isNotEmpty) return passed;
    final firebaseEmail = FirebaseSyncService.instance.currentUser?.email?.trim();
    if (firebaseEmail != null && firebaseEmail.isNotEmpty) {
      return firebaseEmail;
    }
    return null;
  }

  void _handleLogout(BuildContext context) {
    showDialog(
      context: context,
      builder: (dialogContext) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: const Text(
          'Confirm Logout',
          style: TextStyle(fontWeight: FontWeight.w800, color: Color(0xFF1A1D1E)),
        ),
        content: const Text(
          'Are you sure you want to sign out of your StreakWok session?',
          style: TextStyle(fontSize: 13, color: Color(0xFF6B7280)),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('Cancel', style: TextStyle(color: Colors.grey, fontWeight: FontWeight.w600)),
          ),
          ElevatedButton(
            onPressed: () async {
              Navigator.pop(dialogContext);

              // 1. Clear login session state immediately (keep per-account progress_* intact)
              final prefs = await SharedPreferences.getInstance();
              await prefs.setBool('is_logged_in', false);
              await prefs.setBool('has_group', false);
              await prefs.remove('firebase_uid');
              await prefs.remove('user_name');
              await prefs.remove('user_email');
              await prefs.remove('user_id');

              // 2. Reset Google Play Services & Firebase Auth cache so the account picker opens next sign-in
              try {
                await GoogleSignIn()
                    .signOut()
                    .timeout(const Duration(seconds: 2));
              } catch (_) {}
              await FirebaseSyncService.instance.signOut();

              if (!mounted) return;
              Navigator.pushAndRemoveUntil(
                this.context,
                SlidePageRoute(
                  builder: (context) => const LoginScreen(),
                  slideFromLeft: true,
                ),
                (route) => false,
              );
            },
            style: ElevatedButton.styleFrom(
              backgroundColor: const Color(0xFFEF4444),
              foregroundColor: Colors.white,
              elevation: 0,
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
            ),
            child: const Text('Sign Out', style: TextStyle(fontWeight: FontWeight.w700)),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFFFAFCFB),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 20),
          children: [
            // Profile Hero Card (Integrated with Pro status per UC-03)
            Container(
              padding: const EdgeInsets.all(20),
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(22),
                border: Border.all(
                  color: widget.isPro ? const Color(0xFF00D09E).withOpacity(0.4) : const Color(0xFFE6ECE8),
                  width: 1.5,
                ),
                boxShadow: [
                  BoxShadow(
                    color: widget.isPro ? const Color(0xFF00D09E).withOpacity(0.04) : Colors.black.withOpacity(0.03),
                    blurRadius: 12,
                    offset: const Offset(0, 4),
                  ),
                ],
              ),
              child: Column(
                children: [
                  GestureDetector(
                    key: const Key('edit_profile_photo_btn'),
                    onTap: () => _showPhotoPickerSheet(context),
                    behavior: HitTestBehavior.opaque,
                    child: Stack(
                      clipBehavior: Clip.none,
                      children: [
                        UserAvatar(
                          size: 74,
                          fontSize: 28,
                          photoSource: _currentPhoto,
                          fallbackText: _currentName.isNotEmpty
                              ? _currentName[0].toUpperCase()
                              : 'U',
                        ),
                        Positioned(
                          right: -2,
                          bottom: -2,
                          child: Container(
                            width: 24,
                            height: 24,
                            decoration: BoxDecoration(
                              color: Colors.white,
                              shape: BoxShape.circle,
                              border: Border.all(
                                color: const Color(0xFFE6ECE8),
                                width: 1.5,
                              ),
                            ),
                            child: const Icon(
                              Icons.camera_alt_rounded,
                              size: 13,
                              color: Color(0xFF00A87A),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 12),

                  // Profile Name with compact top-right Edit Pencil Icon (no circle)
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const SizedBox(width: 22),
                      Flexible(
                        child: Text(
                          _currentName,
                          key: const Key('profile_name_text'),
                          style: const TextStyle(
                            fontSize: 18,
                            fontWeight: FontWeight.w800,
                            color: Color(0xFF1A1D1E),
                          ),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      GestureDetector(
                        key: const Key('edit_profile_name_btn'),
                        onTap: () => _showEditProfileNameBottomSheet(context),
                        behavior: HitTestBehavior.opaque,
                        child: Padding(
                          padding: const EdgeInsets.only(left: 2, right: 6, bottom: 8),
                          child: Transform.translate(
                            offset: const Offset(0, -1),
                            child: const Icon(
                              Icons.edit_outlined,
                              size: 14,
                              color: Color(0xFF6B7280),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 4),

                  // Below profile name: (Pro Active) or Upgrade Action
                  if (widget.isPro) ...[
                    Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: const [
                        Icon(Icons.verified_rounded, size: 14, color: Color(0xFF00A87A)),
                        SizedBox(width: 4),
                        Text(
                          'Pro Active',
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w700,
                            color: Color(0xFF00A87A),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                      decoration: BoxDecoration(
                        color: const Color(0xFFF9FBFA),
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(color: const Color(0xFFE6ECE8)),
                      ),
                      child: Wrap(
                        alignment: WrapAlignment.center,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        spacing: 8,
                        runSpacing: 4,
                        children: [
                          Text(
                            '${widget.restoresLeft} / 5 Monthly Saves',
                            style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: Color(0xFF1A1D1E)),
                          ),
                          const Text('•', style: TextStyle(color: Color(0xFF9CA3AF))),
                          const Text(
                            '10 Members Capacity',
                            style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: Color(0xFF00A87A)),
                          ),
                        ],
                      ),
                    ),
                  ] else ...[
                    const SizedBox(height: 6),
                    InkWell(
                      key: const Key('profile_upgrade_pro_btn'),
                      onTap: () => _showUpgradeProModal(context),
                      borderRadius: BorderRadius.circular(12),
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
                        decoration: BoxDecoration(
                          color: const Color(0xFFE8FDF5),
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(color: const Color(0xFF00D09E), width: 1.2),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: const [
                            Icon(Icons.workspace_premium_rounded, size: 15, color: Color(0xFF00A87A)),
                            SizedBox(width: 6),
                            Flexible(
                              child: Text(
                                'Upgrade to Pro • Rp 29.000',
                                overflow: TextOverflow.ellipsis,
                                maxLines: 1,
                                style: TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w800,
                                  color: Color(0xFF00A87A),
                                ),
                              ),
                            ),
                            SizedBox(width: 4),
                            Icon(Icons.arrow_forward_ios_rounded, size: 10, color: Color(0xFF00A87A)),
                          ],
                        ),
                      ),
                    ),
                  ],

                  const SizedBox(height: 12),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Container(
                        width: 8,
                        height: 8,
                        decoration: const BoxDecoration(
                          color: Color(0xFF00D09E),
                          shape: BoxShape.circle,
                        ),
                      ),
                      const SizedBox(width: 6),
                      Flexible(
                        child: Text(
                          _connectedEmail ?? 'Google Account',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            color: Color(0xFF6B7280),
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),

            const SizedBox(height: 24),

            // SECTION: ACCOUNT DETAILS
            const Text(
              'Account Details',
              style: TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w800,
                color: Color(0xFF1A1D1E),
                letterSpacing: -0.2,
              ),
            ),
            const SizedBox(height: 12),
            Container(
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(18),
                border: Border.all(color: const Color(0xFFE6ECE8), width: 1.5),
              ),
              child: Column(
                children: [
                  _buildDetailRow(
                    icon: Icons.workspace_premium_rounded,
                    label: 'Account Tier',
                    value: widget.isPro ? 'StreakWok Pro' : 'Free Tier',
                    valueColor: widget.isPro ? const Color(0xFF00A87A) : const Color(0xFF6B7280),
                  ),
                  const Divider(height: 1, color: Color(0xFFF1F5F3)),
                  _buildDetailRow(
                    icon: Icons.group_outlined,
                    label: 'Group Membership',
                    value: widget.hasGroup ? widget.groupName : 'No Group Joined',
                    valueColor: const Color(0xFF1A1D1E),
                  ),
                  const Divider(height: 1, color: Color(0xFFF1F5F3)),
                  _buildDetailRow(
                    icon: Icons.verified_user_outlined,
                    label: 'Authentication',
                    value: 'Google Sign-In',
                  ),
                ],
              ),
            ),

            const SizedBox(height: 24),

            // SECTION: SUPPORT & APP
            const Text(
              'Support & App',
              style: TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w800,
                color: Color(0xFF1A1D1E),
                letterSpacing: -0.2,
              ),
            ),
            const SizedBox(height: 12),
            Container(
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(18),
                border: Border.all(color: const Color(0xFFE6ECE8), width: 1.5),
              ),
              child: Column(
                children: [
                  _buildNavigationRow(
                    key: const Key('profile_help_faq_btn'),
                    icon: Icons.help_outline_rounded,
                    label: 'Help & FAQ',
                    subtitle: 'Camera setup, streak rules & quick tips',
                    onTap: () {
                      Navigator.of(context).push(
                        SlidePageRoute(
                          builder: (_) => const HelpFaqScreen(),
                        ),
                      );
                    },
                  ),
                  const Divider(height: 1, color: Color(0xFFF1F5F3)),
                  _buildNavigationRow(
                    key: const Key('profile_about_app_btn'),
                    icon: Icons.info_outline_rounded,
                    label: 'About StreakWok',
                    subtitle: 'Version & app details',
                    onTap: () {
                      Navigator.of(context).push(
                        SlidePageRoute(
                          builder: (_) => const AboutAppScreen(),
                        ),
                      );
                    },
                  ),
                ],
              ),
            ),

            const SizedBox(height: 32),

            // LOGOUT BUTTON (Solid red button matching Leave Group design)
            SizedBox(
              width: double.infinity,
              height: 48,
              child: ElevatedButton.icon(
                onPressed: () => _handleLogout(context),
                icon: const Icon(Icons.logout_rounded, size: 16, color: Colors.white),
                label: const Text(
                  'Sign Out',
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                    color: Colors.white,
                  ),
                ),
                style: ElevatedButton.styleFrom(
                  backgroundColor: const Color(0xFFEF4444),
                  foregroundColor: Colors.white,
                  elevation: 0,
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
                ),
              ),
            ),
            const SizedBox(height: 24),
          ],
        ),
      ),
    );
  }

  Widget _buildNavigationRow({
    Key? key,
    required IconData icon,
    required String label,
    required String subtitle,
    required VoidCallback onTap,
  }) {
    return InkWell(
      key: key,
      onTap: onTap,
      borderRadius: BorderRadius.circular(18),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
        child: Row(
          children: [
            Icon(icon, size: 20, color: const Color(0xFF00A87A)),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    label,
                    style: const TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w700,
                      color: Color(0xFF1A1D1E),
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    subtitle,
                    style: const TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w500,
                      color: Color(0xFF6B7280),
                    ),
                  ),
                ],
              ),
            ),
            const Icon(
              Icons.chevron_right_rounded,
              size: 20,
              color: Color(0xFF9CA3AF),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildDetailRow({
    required IconData icon,
    required String label,
    required String value,
    Color valueColor = const Color(0xFF1A1D1E),
  }) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Flexible(
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(icon, size: 18, color: const Color(0xFF6B7280)),
                const SizedBox(width: 12),
                Flexible(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: Color(0xFF4B5563),
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 12),
          Flexible(
            child: Text(
              value,
              textAlign: TextAlign.end,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w700,
                color: valueColor,
              ),
            ),
          ),
        ],
      ),
    );
  }

  void _showEditProfileNameBottomSheet(BuildContext context) {
    final nameController = TextEditingController(text: _currentName);
    String? errorText;

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
      ),
      builder: (modalContext) {
        return StatefulBuilder(
          builder: (context, setModalState) {
            return Padding(
              padding: EdgeInsets.only(
                left: 24,
                right: 24,
                top: 24,
                bottom: MediaQuery.of(modalContext).viewInsets.bottom + 24,
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Center(
                    child: Container(
                      width: 44,
                      height: 5,
                      decoration: BoxDecoration(
                        color: const Color(0xFFE2E8F0),
                        borderRadius: BorderRadius.circular(10),
                      ),
                    ),
                  ),
                  const SizedBox(height: 20),
                  Row(
                    children: [
                      Container(
                        width: 48,
                        height: 48,
                        decoration: BoxDecoration(
                          color: const Color(0xFFE8F9F3),
                          borderRadius: BorderRadius.circular(16),
                        ),
                        child: const Center(
                          child: Icon(
                            Icons.person_rounded,
                            color: Color(0xFF00D09E),
                            size: 26,
                          ),
                        ),
                      ),
                      const SizedBox(width: 14),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const Text(
                              'Edit your name',
                              style: TextStyle(
                                fontSize: 18,
                                fontWeight: FontWeight.w800,
                                color: Color(0xFF1A1D1E),
                                letterSpacing: -0.3,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              _connectedEmail ??
                                  'Customize your workout display name',
                              style: const TextStyle(
                                fontSize: 12,
                                color: Color(0xFF6B7280),
                                fontWeight: FontWeight.w500,
                              ),
                              overflow: TextOverflow.ellipsis,
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 16),
                  const Text(
                    'Choose a display name for your profile, workout groups, and streaks.',
                    style: TextStyle(
                      fontSize: 13,
                      color: Color(0xFF6B7280),
                      height: 1.4,
                    ),
                  ),
                  const SizedBox(height: 18),
                  TextField(
                    key: const Key('edit_name_text_field'),
                    controller: nameController,
                    autofocus: true,
                    style: const TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                      color: Color(0xFF1A1D1E),
                    ),
                    decoration: InputDecoration(
                      labelText: 'Display Name',
                      hintText: 'e.g. $_currentName',
                      prefixIcon: const Icon(
                        Icons.badge_outlined,
                        color: Color(0xFF00D09E),
                        size: 20,
                      ),
                      errorText: errorText,
                      filled: true,
                      fillColor: const Color(0xFFFAFCFB),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(14),
                        borderSide: const BorderSide(color: Color(0xFFE6ECE8)),
                      ),
                      enabledBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(14),
                        borderSide: const BorderSide(color: Color(0xFFE6ECE8)),
                      ),
                      focusedBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(14),
                        borderSide: const BorderSide(color: Color(0xFF00D09E), width: 2),
                      ),
                    ),
                  ),
                  const SizedBox(height: 24),
                  SizedBox(
                    width: double.infinity,
                    height: 48,
                    child: ElevatedButton(
                      key: const Key('save_profile_name_btn'),
                      onPressed: () {
                        final rawInput = nameController.text.trim();
                        if (rawInput.isEmpty) {
                          setModalState(() => errorText = 'Name cannot be empty');
                          return;
                        }
                        if (rawInput.length < 2) {
                          setModalState(() => errorText = 'Name must be at least 2 characters');
                          return;
                        }
                        if (rawInput.length > 25) {
                          setModalState(() => errorText = 'Name cannot exceed 25 characters');
                          return;
                        }
                        if (!RegExp(r"^[a-zA-Z0-9\s.'-]+$").hasMatch(rawInput)) {
                          setModalState(() => errorText = 'Please enter a valid name (letters, numbers, spaces)');
                          return;
                        }
                        const reservedNames = ['admin', 'streakwok', 'system', 'moderator', 'root'];
                        if (reservedNames.contains(rawInput.toLowerCase().trim())) {
                          setModalState(() => errorText = 'This name is reserved by system');
                          return;
                        }

                        final sanitized = rawInput.replaceAll(RegExp(r'\s+'), ' ');
                        Navigator.pop(modalContext);
                        _handleNameUpdated(sanitized);
                      },
                      style: ElevatedButton.styleFrom(
                        backgroundColor: const Color(0xFF00D09E),
                        foregroundColor: Colors.white,
                        elevation: 0,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(14),
                        ),
                      ),
                      child: const Text(
                        'Save Changes',
                        style: TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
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

  void _handleNameUpdated(String newName) {
    setState(() {
      _currentName = newName;
    });
    widget.onNameChanged?.call(newName);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: const Text('Profile name updated'),
        backgroundColor: const Color(0xFF00D09E),
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
      ),
    );
  }

  void _applyPhotoUpdate(String? newPhoto, {required String feedback}) {
    setState(() {
      _currentPhoto = newPhoto;
    });
    widget.onPhotoChanged?.call(newPhoto);
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(feedback),
        backgroundColor: const Color(0xFF00D09E),
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
      ),
    );
  }

  Future<void> _pickAndSavePhoto(ImageSource source) async {
    try {
      final XFile? picked = await _imagePicker.pickImage(
        source: source,
        preferredCameraDevice: CameraDevice.front,
        maxWidth: 256,
        maxHeight: 256,
        imageQuality: 70,
      );
      if (picked == null) return;

      final bytes = await picked.readAsBytes();
      if (bytes.isEmpty) return;
      if (!UserAvatar.isSupportedImageBytes(bytes)) {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Unsupported file format. Please select a valid JPG, PNG, or WebP image.'),
            backgroundColor: Colors.redAccent,
          ),
        );
        return;
      }
      if (bytes.lengthInBytes > 240 * 1024) {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Image is too large even after compression. Please pick another photo.'),
            backgroundColor: Colors.redAccent,
          ),
        );
        return;
      }

      final encoded = UserAvatar.encodeDataUri(bytes);
      _applyPhotoUpdate(encoded, feedback: 'Profile photo updated');
    } on PlatformException catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Could not access photo (${e.message ?? e.code}).'),
          backgroundColor: Colors.redAccent,
        ),
      );
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Failed to pick photo. Please try again.'),
          backgroundColor: Colors.redAccent,
        ),
      );
    }
  }

  void _showPhotoPickerSheet(BuildContext context) {
    final googlePhoto = _availableGooglePhotoUrl;
    final hasCustomOrAnyPhoto =
        _currentPhoto != null && _currentPhoto!.trim().isNotEmpty;

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (modalContext) {
        return SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(20, 14, 20, 20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Center(
                  child: Container(
                    width: 44,
                    height: 5,
                    decoration: BoxDecoration(
                      color: const Color(0xFFE2E8F0),
                      borderRadius: BorderRadius.circular(10),
                    ),
                  ),
                ),
                const SizedBox(height: 16),
                const Text(
                  'Profile Photo',
                  style: TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.w800,
                    color: Color(0xFF1A1D1E),
                  ),
                ),
                const SizedBox(height: 4),
                const Text(
                  'Your photo appears on your profile and in your streak group.',
                  style: TextStyle(fontSize: 12, color: Color(0xFF6B7280)),
                ),
                const SizedBox(height: 14),
                ListTile(
                  key: const Key('pick_photo_gallery_btn'),
                  contentPadding: EdgeInsets.zero,
                  leading: Container(
                    width: 40,
                    height: 40,
                    decoration: BoxDecoration(
                      color: const Color(0xFFE8F9F3),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: const Icon(
                      Icons.photo_library_outlined,
                      color: Color(0xFF00A87A),
                    ),
                  ),
                  title: const Text(
                    'Choose from Gallery',
                    style: TextStyle(fontWeight: FontWeight.w700, fontSize: 14),
                  ),
                  onTap: () {
                    Navigator.pop(modalContext);
                    _pickAndSavePhoto(ImageSource.gallery);
                  },
                ),
                ListTile(
                  key: const Key('pick_photo_camera_btn'),
                  contentPadding: EdgeInsets.zero,
                  leading: Container(
                    width: 40,
                    height: 40,
                    decoration: BoxDecoration(
                      color: const Color(0xFFE8F9F3),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: const Icon(
                      Icons.camera_alt_outlined,
                      color: Color(0xFF00A87A),
                    ),
                  ),
                  title: const Text(
                    'Take a Photo',
                    style: TextStyle(fontWeight: FontWeight.w700, fontSize: 14),
                  ),
                  onTap: () {
                    Navigator.pop(modalContext);
                    _pickAndSavePhoto(ImageSource.camera);
                  },
                ),
                if (googlePhoto != null)
                  ListTile(
                    key: const Key('use_google_photo_btn'),
                    contentPadding: EdgeInsets.zero,
                    leading: Container(
                      width: 40,
                      height: 40,
                      decoration: BoxDecoration(
                        color: const Color(0xFFEFF6FF),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: const Icon(
                        Icons.account_circle_outlined,
                        color: Color(0xFF2563EB),
                      ),
                    ),
                    title: const Text(
                      'Use Google Account Photo',
                      style: TextStyle(fontWeight: FontWeight.w700, fontSize: 14),
                    ),
                    onTap: () {
                      Navigator.pop(modalContext);
                      _applyPhotoUpdate(
                        googlePhoto,
                        feedback: 'Using Google account photo',
                      );
                    },
                  ),
                if (hasCustomOrAnyPhoto)
                  ListTile(
                    key: const Key('remove_profile_photo_btn'),
                    contentPadding: EdgeInsets.zero,
                    leading: Container(
                      width: 40,
                      height: 40,
                      decoration: BoxDecoration(
                        color: const Color(0xFFFEF2F2),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: const Icon(
                        Icons.delete_outline_rounded,
                        color: Color(0xFFEF4444),
                      ),
                    ),
                    title: const Text(
                      'Remove Photo',
                      style: TextStyle(
                        fontWeight: FontWeight.w700,
                        fontSize: 14,
                        color: Color(0xFFEF4444),
                      ),
                    ),
                    onTap: () {
                      Navigator.pop(modalContext);
                      _applyPhotoUpdate(
                        null,
                        feedback: 'Profile photo removed',
                      );
                    },
                  ),
              ],
            ),
          ),
        );
      },
    );
  }

  void _showUpgradeProModal(BuildContext context) {
    showUpgradeProBottomSheet(
      context: context,
      onUpgradeConfirmed: () => widget.onUpgradePro?.call(),
      onProcessPayment: widget.onProcessUpgradePayment,
    );
  }
}
