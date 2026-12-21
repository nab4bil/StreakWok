import 'package:flutter/material.dart';
import 'package:google_sign_in/google_sign_in.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../../core/constants/app_colors.dart';
import '../../../core/navigation/slide_page_route.dart';
import '../../../core/services/firebase_sync_service.dart';
import '../../../core/services/user_progress_service.dart';
import '../../dashboard/domain/workout_plan_model.dart';
import '../../navigation/main_navigation_screen.dart';

class LoginScreen extends StatefulWidget {
  const LoginScreen({super.key});

  @override
  State<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends State<LoginScreen> {
  bool _isLoading = false;
  final GoogleSignIn _googleSignIn = FirebaseSyncService.createGoogleSignIn();

  // Memanggil POP-UP SISTEM GOOGLE ASLI BAWAAN ANDROID (Google Play Services)
  void _onGoogleSignInTapped() async {
    try {
      setState(() => _isLoading = true);

      // Reset cache akun lama agar sistem Android SELALU menampilkan dialog pemilih akun Google
      try {
        await _googleSignIn.signOut();
      } catch (_) {}

      // Trigger pop-up asli Android
      final GoogleSignInAccount? googleUser = await _googleSignIn.signIn();

      if (googleUser == null) {
        // Pengguna menekan tombol back / cancel
        setState(() => _isLoading = false);
        return;
      }

      final cloudAuth =
          await FirebaseSyncService.instance.signInWithGoogleAccount(googleUser);
      if (cloudAuth.errorMessage != null) {
        if (!mounted) return;
        setState(() => _isLoading = false);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(cloudAuth.errorMessage!),
            backgroundColor: Colors.redAccent,
            duration: const Duration(seconds: 4),
          ),
        );
        return;
      }

      final firebaseUid = cloudAuth.user?.uid;
      final chosenEmail = googleUser.email;
      final userId = googleUser.id;
      final accountKey = UserProgressService.getAccountKey(
        email: chosenEmail,
        userId: userId,
      );

      final prefs = await SharedPreferences.getInstance();

      // Cek apakah akun ini sudah memiliki profil di Cloud Firestore atau lokal
      String? existingUsername =
          await UserProgressService.getSavedUsername(accountKey);

      if (firebaseUid != null) {
        final cloudProfile = await FirebaseSyncService.instance.fetchUserProfile(
          uid: firebaseUid,
          fallbackAccountKey: accountKey,
        );
        if (cloudProfile.exists) {
          if (cloudProfile.progress != null) {
            var loadedCloud = cloudProfile.progress!;
            if ((loadedCloud.profilePhoto == null ||
                    loadedCloud.profilePhoto!.isEmpty) &&
                googleUser.photoUrl != null &&
                googleUser.photoUrl!.isNotEmpty) {
              loadedCloud =
                  loadedCloud.copyWith(profilePhoto: googleUser.photoUrl);
            }
            await UserProgressService.saveProgress(loadedCloud);
          }
          if (cloudProfile.username != null &&
              cloudProfile.username!.isNotEmpty) {
            existingUsername = cloudProfile.username!;
            await UserProgressService.saveUsername(
              accountKey,
              existingUsername,
            );
          }
        } else if (cloudProfile.errorMessage != null) {
          if (existingUsername == null || existingUsername.isEmpty) {
            if (!mounted) return;
            setState(() => _isLoading = false);
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(
                content: Text(cloudProfile.errorMessage!),
                backgroundColor: Colors.redAccent,
                duration: const Duration(seconds: 4),
              ),
            );
            return;
          }
        } else if (existingUsername != null && existingUsername.isNotEmpty) {
          // Migrasi otomatis data lokal lama ke Cloud Firestore saat pertama kali login Firebase
          final localProgress =
              await UserProgressService.loadProgress(accountKey);
          await FirebaseSyncService.instance.saveUserProfile(
            uid: firebaseUid,
            progress: localProgress,
            username: existingUsername,
            email: chosenEmail,
          );
        }
      }

      if (existingUsername != null && existingUsername.isNotEmpty) {
        // AKUN SUDAH TERDAFTAR: Jangan reset progres atau username!
        await prefs.setBool('is_logged_in', true);
        await prefs.setString('user_name', existingUsername);
        await prefs.setString('user_email', chosenEmail);
        await prefs.setString('user_id', userId);
        if (firebaseUid != null) {
          await prefs.setString('firebase_uid', firebaseUid);
        }

        if (!mounted) return;
        setState(() => _isLoading = false);

        Navigator.pushReplacement(
          context,
          SlidePageRoute(
            builder: (context) => MainNavigationScreen(
              userName: existingUsername!,
              userEmail: chosenEmail,
              userId: userId,
            ),
          ),
        );
      } else {
        // AKUN BARU: Tampilkan form pembuatan profil nama
        if (!mounted) return;
        setState(() => _isLoading = false);
        _showSetProfileNameBottomSheet(
          context,
          accountKey: accountKey,
          googleUser: googleUser,
          firebaseUid: firebaseUid,
        );
      }
    } catch (e) {
      if (!mounted) return;
      setState(() => _isLoading = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(FirebaseSyncService.friendlyLoginError(e)),
          backgroundColor: Colors.redAccent,
          duration: const Duration(seconds: 4),
        ),
      );
    }
  }

  void _showSetProfileNameBottomSheet(
    BuildContext context, {
    required String accountKey,
    required GoogleSignInAccount googleUser,
    String? firebaseUid,
    String initialName = '',
  }) {
    final suggestedName = (googleUser.displayName != null && googleUser.displayName!.trim().isNotEmpty)
        ? googleUser.displayName!.trim()
        : googleUser.email.split('@').first;

    final nameController = TextEditingController(text: initialName);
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
                              'Set your name',
                              style: TextStyle(
                                fontSize: 18,
                                fontWeight: FontWeight.w800,
                                color: Color(0xFF1A1D1E),
                                letterSpacing: -0.3,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              googleUser.email,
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
                    controller: nameController,
                    autofocus: true,
                    style: const TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                      color: Color(0xFF1A1D1E),
                    ),
                    decoration: InputDecoration(
                      labelText: 'Display Name',
                      hintText: 'e.g. $suggestedName',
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
                      onPressed: () async {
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
                        // Izinkan format nama natural: huruf, angka, spasi, titik, koma atas, tanda hubung
                        if (!RegExp(r"^[a-zA-Z0-9\s.'-]+$").hasMatch(rawInput)) {
                          setModalState(() => errorText = 'Please enter a valid name (letters, numbers, spaces)');
                          return;
                        }
                        // Cegah penggunaan nama sistem terlarang (security reserve)
                        const reservedNames = ['admin', 'streakwok', 'system', 'moderator', 'root'];
                        if (reservedNames.contains(rawInput.toLowerCase().trim())) {
                          setModalState(() => errorText = 'This name is reserved by system');
                          return;
                        }

                        // Sanitasi spasi ganda
                        final sanitized = rawInput.replaceAll(RegExp(r'\s+'), ' ');

                        if (!modalContext.mounted) return;
                        Navigator.pop(modalContext);

                        if (!mounted) return;
                        _showSelectInitialDifficultyBottomSheet(
                          this.context,
                          accountKey: accountKey,
                          sanitizedName: sanitized,
                          googleUser: googleUser,
                          firebaseUid: firebaseUid,
                        );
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
                        'Continue',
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

  void _showSelectInitialDifficultyBottomSheet(
    BuildContext context, {
    required String accountKey,
    required String sanitizedName,
    required GoogleSignInAccount googleUser,
    String? firebaseUid,
  }) {
    String selectedDifficulty = WorkoutDifficultySpec.intermediateSpec.label;
    bool isSaving = false;

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      isDismissible: true,
      enableDrag: true,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
      ),
      builder: (modalContext) {
        return StatefulBuilder(
          builder: (context, setModalState) {
            return SingleChildScrollView(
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
                    const SizedBox(height: 14),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        TextButton.icon(
                          key: const Key('onboarding_difficulty_back_btn'),
                          onPressed: isSaving
                              ? null
                              : () {
                                  Navigator.pop(modalContext);
                                  if (!mounted) return;
                                  _showSetProfileNameBottomSheet(
                                    this.context,
                                    accountKey: accountKey,
                                    googleUser: googleUser,
                                    firebaseUid: firebaseUid,
                                    initialName: sanitizedName,
                                  );
                                },
                          icon: const Icon(
                            Icons.arrow_back_rounded,
                            size: 18,
                            color: Color(0xFF4B5563),
                          ),
                          label: const Text(
                            'Back',
                            style: TextStyle(
                              fontSize: 13.5,
                              fontWeight: FontWeight.w700,
                              color: Color(0xFF4B5563),
                            ),
                          ),
                          style: TextButton.styleFrom(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 6, vertical: 4),
                            minimumSize: Size.zero,
                            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                          ),
                        ),
                        IconButton(
                          key: const Key('onboarding_difficulty_close_btn'),
                          onPressed: isSaving
                              ? null
                              : () => Navigator.pop(modalContext),
                          tooltip: 'Cancel',
                          icon: const Icon(
                            Icons.close_rounded,
                            size: 20,
                            color: Color(0xFF6B7280),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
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
                              Icons.fitness_center_rounded,
                              color: Color(0xFF00D09E),
                              size: 24,
                            ),
                          ),
                        ),
                        const SizedBox(width: 14),
                        const Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                'Choose Difficulty',
                                style: TextStyle(
                                  fontSize: 19,
                                  fontWeight: FontWeight.w800,
                                  color: Color(0xFF1A1D1E),
                                ),
                              ),
                              SizedBox(height: 3),
                              Text(
                                'Pick your starting workout intensity. You can change it later.',
                                style: TextStyle(
                                  fontSize: 12.5,
                                  color: Color(0xFF6E7880),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 18),
                    ...WorkoutDifficultySpec.all.map((spec) {
                      final isSelected = spec.label == selectedDifficulty;
                      return Padding(
                        padding: const EdgeInsets.only(bottom: 10),
                        child: Material(
                          color: Colors.transparent,
                          child: InkWell(
                            borderRadius: BorderRadius.circular(14),
                            onTap: isSaving
                                ? null
                                : () {
                                    setModalState(() {
                                      selectedDifficulty = spec.label;
                                    });
                                  },
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 14,
                                vertical: 12,
                              ),
                              decoration: BoxDecoration(
                                color: isSelected
                                    ? const Color(0xFFE8F9F3)
                                    : const Color(0xFFF8FAFC),
                                borderRadius: BorderRadius.circular(14),
                                border: Border.all(
                                  color: isSelected
                                      ? const Color(0xFF00D09E)
                                      : const Color(0xFFE2E8F0),
                                  width: isSelected ? 1.5 : 1,
                                ),
                              ),
                              child: Row(
                                children: [
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Text(
                                          spec.label,
                                          style: const TextStyle(
                                            fontSize: 14.5,
                                            fontWeight: FontWeight.w700,
                                            color: Color(0xFF1A1D1E),
                                          ),
                                        ),
                                        const SizedBox(height: 2),
                                        Text(
                                          spec.summaryLabel,
                                          style: const TextStyle(
                                            fontSize: 12,
                                            color: Color(0xFF6E7880),
                                            fontWeight: FontWeight.w500,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                  Icon(
                                    isSelected
                                        ? Icons.check_circle_rounded
                                        : Icons.radio_button_unchecked_rounded,
                                    color: isSelected
                                        ? const Color(0xFF00D09E)
                                        : const Color(0xFFB6C2BC),
                                    size: 22,
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      );
                    }),
                    const SizedBox(height: 14),
                    SizedBox(
                      width: double.infinity,
                      height: 48,
                      child: ElevatedButton(
                        onPressed: isSaving
                            ? null
                            : () async {
                                setModalState(() => isSaving = true);

                                await UserProgressService.saveUsername(
                                  accountKey,
                                  sanitizedName,
                                );

                                final prefs =
                                    await SharedPreferences.getInstance();
                                await prefs.setBool('is_logged_in', true);
                                await prefs.setString(
                                  'user_name',
                                  sanitizedName,
                                );
                                await prefs.setString(
                                  'user_email',
                                  googleUser.email,
                                );
                                await prefs.setString('user_id', googleUser.id);
                                if (firebaseUid != null) {
                                  await prefs.setString(
                                    'firebase_uid',
                                    firebaseUid,
                                  );
                                }

                                final initialProgress = UserAccountProgress(
                                  accountKey: accountKey,
                                  currentActiveDay: 1,
                                  streakDays: 0,
                                  personalStreakDays: 0,
                                  isUserCompleted: false,
                                  hasGroup: false,
                                  workoutDifficulty: selectedDifficulty,
                                  profilePhoto: googleUser.photoUrl,
                                );
                                await UserProgressService.saveProgress(
                                  initialProgress,
                                );
                                if (firebaseUid != null) {
                                  await FirebaseSyncService.instance
                                      .saveUserProfile(
                                    uid: firebaseUid,
                                    progress: initialProgress,
                                    username: sanitizedName,
                                    email: googleUser.email,
                                  );
                                }

                                if (!modalContext.mounted) return;
                                Navigator.pop(modalContext);

                                if (!mounted) return;
                                Navigator.pushReplacement(
                                  this.context,
                                  SlidePageRoute(
                                    builder: (context) => MainNavigationScreen(
                                      userName: sanitizedName,
                                      userEmail: googleUser.email,
                                      userId: googleUser.id,
                                    ),
                                  ),
                                );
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
                          'Continue to StreakWok',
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

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.white,
      body: SafeArea(
        child: LayoutBuilder(
          builder: (context, constraints) {
            final isLandscape =
                constraints.maxWidth > constraints.maxHeight &&
                constraints.maxWidth >= 560;
            final logoSize = isLandscape ? 112.0 : 140.0;
            final logoRadius = isLandscape ? 28.0 : 36.0;

            final brandSection = Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                // Logo Mascot Container
                Container(
                  width: logoSize,
                  height: logoSize,
                  decoration: BoxDecoration(
                    gradient: const LinearGradient(
                      colors: [Color(0xFF00D09E), Color(0xFF009E74)],
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                    ),
                    borderRadius: BorderRadius.circular(logoRadius),
                    boxShadow: [
                      BoxShadow(
                        color: const Color(0xFF00D09E).withOpacity(0.3),
                        blurRadius: 20,
                        offset: const Offset(0, 10),
                      ),
                    ],
                  ),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(logoRadius),
                    child: Image.asset(
                      'assets/images/streakwok_logo.png',
                      width: logoSize,
                      height: logoSize,
                      fit: BoxFit.cover,
                    ),
                  ),
                ),
                SizedBox(height: isLandscape ? 18 : 28),
                // Brand Title & Subtitle (Identik 1:1 dengan login_screen.html)
                RichText(
                  textAlign: TextAlign.center,
                  text: TextSpan(
                    style: TextStyle(
                      fontSize: isLandscape ? 30 : 34,
                      fontWeight: FontWeight.w800,
                      color: const Color(0xFF1A1D1E),
                      letterSpacing: -0.5,
                    ),
                    children: const [
                      TextSpan(text: 'Streak'),
                      TextSpan(
                        text: 'Wok',
                        style: TextStyle(color: Color(0xFF00D09E)),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 12),
                const Padding(
                  padding: EdgeInsets.symmetric(horizontal: 16),
                  child: Text(
                    'Build consistent workout habits with your group. Don\'t let your streak flame die!',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 14,
                      color: Color(0xFF6C7278),
                      height: 1.5,
                    ),
                  ),
                ),
              ],
            );

            final featuresAndAuth = Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                // Feature Highlights (Identik 1:1 dengan login_screen.html)
                _buildFeatureItem(
                  icon: Icons.camera_alt_outlined,
                  text: 'Real-Time Camera Validation',
                ),
                const SizedBox(height: 10),
                _buildFeatureItem(
                  icon: Icons.group_outlined,
                  text: 'Group Workout Streak',
                ),
              ],
            );

            final authButton = _isLoading
                ? const Center(
                    child: CircularProgressIndicator(color: AppColors.primary),
                  )
                : SizedBox(
                    width: double.infinity,
                    height: 56,
                    child: OutlinedButton(
                      onPressed: _onGoogleSignInTapped,
                      style: OutlinedButton.styleFrom(
                        side: const BorderSide(
                          color: Color(0xFFE2E8F0),
                          width: 1.5,
                        ),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(16),
                        ),
                        backgroundColor: Colors.white,
                        padding: const EdgeInsets.symmetric(horizontal: 16),
                      ),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          // Official Google G Logo SVG Custom Painted
                          SizedBox(
                            width: 22,
                            height: 22,
                            child: CustomPaint(painter: _GoogleLogoPainter()),
                          ),
                          const SizedBox(width: 12),
                          const Flexible(
                            child: FittedBox(
                              fit: BoxFit.scaleDown,
                              child: Text(
                                'Continue with Google',
                                maxLines: 1,
                                style: TextStyle(
                                  fontSize: 15,
                                  fontWeight: FontWeight.w600,
                                  color: Color(0xFF1A1D1E),
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  );

            const termsNotice = Padding(
              padding: EdgeInsets.symmetric(horizontal: 12),
              child: Text(
                'By continuing, you agree to StreakWok\'s Terms of Service and Privacy Policy.',
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 11,
                  color: Color(0xFF8C949D),
                  height: 1.4,
                ),
              ),
            );

            if (isLandscape) {
              return Center(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 28,
                    vertical: 16,
                  ),
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 820),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.center,
                      children: [
                        Expanded(flex: 5, child: brandSection),
                        const SizedBox(width: 28),
                        Expanded(
                          flex: 6,
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              featuresAndAuth,
                              const SizedBox(height: 20),
                              authButton,
                              const SizedBox(height: 12),
                              termsNotice,
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              );
            }

            return SingleChildScrollView(
              child: ConstrainedBox(
                constraints: BoxConstraints(minHeight: constraints.maxHeight),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 24,
                    vertical: 20,
                  ),
                  child: IntrinsicHeight(
                    child: Column(
                      children: [
                        const Spacer(flex: 1),
                        brandSection,
                        const SizedBox(height: 28),
                        featuresAndAuth,
                        const Spacer(flex: 2),
                        authButton,
                        const SizedBox(height: 16),
                        termsNotice,
                        const SizedBox(height: 12),
                      ],
                    ),
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }

  Widget _buildFeatureItem({required IconData icon, required String text}) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: const Color(0xFFF8FAF9),
        borderRadius: BorderRadius.circular(14),
      ),
      child: Row(
        children: [
          Container(
            width: 28,
            height: 28,
            decoration: BoxDecoration(
              color: const Color(0xFF00D09E),
              borderRadius: BorderRadius.circular(8),
            ),
            child: Icon(icon, size: 16, color: Colors.white),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              text,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w500,
                color: Color(0xFF33383F),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

// Custom Painter Google "G" 4-Color Logo
class _GoogleLogoPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final scale = size.width / 24.0;
    canvas.scale(scale, scale);

    final bluePaint = Paint()..color = const Color(0xFF4285F4);
    final greenPaint = Paint()..color = const Color(0xFF34A853);
    final yellowPaint = Paint()..color = const Color(0xFFFBBC05);
    final redPaint = Paint()..color = const Color(0xFFEA4335);

    // Blue segment
    final bluePath = Path()
      ..moveTo(23.745, 12.27)
      ..cubicTo(23.745, 11.57, 23.685, 10.87, 23.555, 10.2)
      ..lineTo(12, 10.2)
      ..lineTo(12, 14.71)
      ..lineTo(18.6, 14.71)
      ..cubicTo(18.31, 16.23, 17.46, 17.53, 16.2, 18.39)
      ..lineTo(16.2, 21.44)
      ..lineTo(20.08, 21.44)
      ..cubicTo(22.35, 19.35, 23.745, 16.27, 23.745, 12.27)
      ..close();
    canvas.drawPath(bluePath, bluePaint);

    // Green segment
    final greenPath = Path()
      ..moveTo(12, 24)
      ..cubicTo(15.24, 24, 17.95, 22.92, 19.93, 21.09)
      ..lineTo(16.05, 18.04)
      ..cubicTo(14.97, 18.76, 13.6, 19.2, 12, 19.2)
      ..cubicTo(8.88, 19.2, 6.23, 17.1, 5.28, 14.27)
      ..lineTo(1.25, 14.27)
      ..lineTo(1.25, 17.42)
      ..cubicTo(3.26, 21.36, 7.34, 24, 12, 24)
      ..close();
    canvas.drawPath(greenPath, greenPaint);

    // Yellow segment
    final yellowPath = Path()
      ..moveTo(5.28, 14.27)
      ..cubicTo(5.03, 13.55, 4.9, 12.78, 4.9, 12)
      ..cubicTo(4.9, 11.22, 5.03, 10.45, 5.28, 9.73)
      ..lineTo(5.28, 6.58)
      ..lineTo(1.25, 6.58)
      ..cubicTo(0.45, 8.17, 0, 9.97, 0, 12)
      ..cubicTo(0, 14.03, 0.45, 15.83, 1.25, 17.42)
      ..lineTo(5.28, 14.27)
      ..close();
    canvas.drawPath(yellowPath, yellowPaint);

    // Red segment
    final redPath = Path()
      ..moveTo(12, 4.75)
      ..cubicTo(13.77, 4.75, 15.35, 5.36, 16.6, 6.55)
      ..lineTo(20.02, 3.13)
      ..cubicTo(17.95, 1.19, 15.24, 0, 12, 0)
      ..cubicTo(7.34, 0, 3.26, 2.64, 1.25, 6.58)
      ..lineTo(5.28, 9.73)
      ..cubicTo(6.23, 6.9, 8.88, 4.75, 12, 4.75)
      ..close();
    canvas.drawPath(redPath, redPaint);
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}
