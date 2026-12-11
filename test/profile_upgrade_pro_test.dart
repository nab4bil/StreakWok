import 'dart:convert';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:streakwok/core/services/midtrans_sandbox_service.dart';
import 'package:streakwok/core/widgets/user_avatar.dart';
import 'package:streakwok/features/group/presentation/group_screen.dart';
import 'package:streakwok/features/profile/presentation/midtrans_checkout_screen.dart';
import 'package:streakwok/features/profile/presentation/profile_screen.dart';

void main() {
  group('UC-03: Meng-upgrade akun - Profile Screen Entry Point', () {
    testWidgets('1. Free tier shows upgrade banner inside hero card, tapping it opens modal with 5 restores & 10 members', (WidgetTester tester) async {
      bool upgraded = false;

      await tester.pumpWidget(
        MaterialApp(
          home: ProfileScreen(
            userName: 'ambaroni',
            hasGroup: true,
            groupName: 'gerup ketat',
            isPro: false,
            restoresLeft: 3,
            onUpgradePro: () {
              upgraded = true;
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Verify Free Tier elements
      expect(find.text('Free Tier'), findsOneWidget); // In Account Tier detail row
      expect(find.byKey(const Key('profile_upgrade_pro_btn')), findsOneWidget);

      // Tap Upgrade to Pro button
      await tester.tap(find.byKey(const Key('profile_upgrade_pro_btn')));
      await tester.pumpAndSettle();

      // Verify BottomSheet Modal with Official Benefits
      expect(find.text('StreakWok Pro'), findsWidgets);
      expect(find.text('5 Streak Restores per Month'), findsOneWidget);
      expect(find.text('10 Members Group Capacity'), findsOneWidget);
      expect(find.text('Save 40%'), findsOneWidget);

      // Proceed to confirmation dialog (UC-03 <<extend>>)
      expect(find.byKey(const Key('proceed_upgrade_pro_btn')), findsOneWidget);
      await tester.tap(find.byKey(const Key('proceed_upgrade_pro_btn')));
      await tester.pumpAndSettle();
      expect(find.text('Confirm Upgrade'), findsOneWidget);

      // Alternative Flow: canceling returns back to subscription plan modal
      await tester.tap(find.byKey(const Key('cancel_upgrade_payment_btn')));
      await tester.pumpAndSettle();
      expect(upgraded, isFalse);
      expect(find.byKey(const Key('proceed_upgrade_pro_btn')), findsOneWidget);

      // Proceed again and confirm payment
      await tester.tap(find.byKey(const Key('proceed_upgrade_pro_btn')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('confirm_upgrade_pro_btn')), findsOneWidget);
      await tester.tap(find.byKey(const Key('confirm_upgrade_pro_btn')));
      await tester.pump();
      await tester.pumpAndSettle();

      // Modal closed and callback fired
      expect(upgraded, isTrue);
      expect(find.textContaining('Upgraded to StreakWok Pro!'), findsOneWidget);
    });

    testWidgets('4. Interrupted upgrade transaction shows Upgrade dibatalkan without upgrading (UC-03 Exception)', (WidgetTester tester) async {
      bool upgraded = false;

      await tester.pumpWidget(
        MaterialApp(
          home: ProfileScreen(
            userName: 'ambaroni',
            hasGroup: true,
            groupName: 'gerup ketat',
            isPro: false,
            restoresLeft: 3,
            onUpgradePro: () => upgraded = true,
            onProcessUpgradePayment: (_) async => false,
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('profile_upgrade_pro_btn')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('proceed_upgrade_pro_btn')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('confirm_upgrade_pro_btn')));
      await tester.pumpAndSettle();

      expect(upgraded, isFalse);
      expect(find.text('Upgrade dibatalkan'), findsOneWidget);
    });

    testWidgets('2. Pro tier shows Pro Active label under name, and 10 members capacity', (WidgetTester tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: ProfileScreen(
            userName: 'ambaroni',
            hasGroup: true,
            groupName: 'gerup ketat',
            isPro: true,
            restoresLeft: 5,
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Verify PRO elements inside hero card
      expect(find.text('Pro Active'), findsOneWidget); // Directly under profile name
      expect(find.text('5 / 5 Restores'), findsOneWidget);
      expect(find.text('10 Members Capacity'), findsOneWidget);
      expect(find.text('StreakWok Pro'), findsWidgets); // Account Tier row

      // No upgrade button when already Pro
      expect(find.byKey(const Key('profile_upgrade_pro_btn')), findsNothing);
    });

    testWidgets('3. Tapping edit pencil button opens bottom sheet, validates input, and updates profile name', (WidgetTester tester) async {
      String? updatedName;

      await tester.pumpWidget(
        MaterialApp(
          home: ProfileScreen(
            userName: 'ambaroni',
            userEmail: 'ambaroni@gmail.com',
            hasGroup: true,
            groupName: 'gerup ketat',
            isPro: false,
            restoresLeft: 3,
            onNameChanged: (newName) {
              updatedName = newName;
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Verify initial name and connected email displayed
      expect(find.text('ambaroni'), findsOneWidget);
      expect(find.text('ambaroni@gmail.com'), findsOneWidget);
      expect(find.byKey(const Key('edit_profile_name_btn')), findsOneWidget);

      // Tap edit button to open modal
      await tester.tap(find.byKey(const Key('edit_profile_name_btn')));
      await tester.pumpAndSettle();

      // Verify modal elements matching initial profile name setup
      expect(find.text('Edit your name'), findsOneWidget);
      expect(
        find.descendant(
          of: find.byType(BottomSheet),
          matching: find.text('ambaroni@gmail.com'),
        ),
        findsOneWidget,
      );
      expect(find.text('Choose a display name for your profile, workout groups, and streaks.'), findsOneWidget);
      expect(find.byKey(const Key('edit_name_text_field')), findsOneWidget);
      expect(find.byKey(const Key('save_profile_name_btn')), findsOneWidget);

      // Test validation: Empty name
      await tester.enterText(find.byKey(const Key('edit_name_text_field')), '');
      await tester.tap(find.byKey(const Key('save_profile_name_btn')));
      await tester.pumpAndSettle();
      expect(find.text('Name cannot be empty'), findsOneWidget);

      // Test validation: Less than 2 characters
      await tester.enterText(find.byKey(const Key('edit_name_text_field')), 'A');
      await tester.tap(find.byKey(const Key('save_profile_name_btn')));
      await tester.pumpAndSettle();
      expect(find.text('Name must be at least 2 characters'), findsOneWidget);

      // Test validation: Reserved name
      await tester.enterText(find.byKey(const Key('edit_name_text_field')), 'admin');
      await tester.tap(find.byKey(const Key('save_profile_name_btn')));
      await tester.pumpAndSettle();
      expect(find.text('This name is reserved by system'), findsOneWidget);

      // Test valid new name
      await tester.enterText(find.byKey(const Key('edit_name_text_field')), 'Amba Master');
      await tester.tap(find.byKey(const Key('save_profile_name_btn')));
      await tester.pump();
      await tester.pumpAndSettle();

      // Verify bottom sheet closed, callback called, UI updated, and SnackBar displayed
      expect(updatedName, equals('Amba Master'));
      expect(find.text('Amba Master'), findsOneWidget);
      expect(find.text('Profile name updated'), findsOneWidget);
    });

    testWidgets('5. ProfileScreen renders cleanly on 411dp narrow viewport with long group name without overflow', (WidgetTester tester) async {
      tester.view.physicalSize = const Size(1080, 2400);
      tester.view.devicePixelRatio = 2.625;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      await tester.pumpWidget(
        const MaterialApp(
          home: ProfileScreen(
            userName: 'ihyal',
            hasGroup: true,
            groupName: 'Komunitas Olahraga Pagi Indonesia Sangat Panjang Sekali',
            isPro: false,
            restoresLeft: 3,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('profile_upgrade_pro_btn')), findsOneWidget);

      await tester.pumpWidget(
        const MaterialApp(
          home: ProfileScreen(
            userName: 'ihyal',
            hasGroup: true,
            groupName: 'Komunitas Olahraga Pagi Indonesia Sangat Panjang Sekali',
            isPro: true,
            restoresLeft: 5,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Pro Active'), findsOneWidget);
      expect(find.text('10 Members Capacity'), findsOneWidget);
    });

    testWidgets('5b. ProfileScreen displays active Google email instead of generic connected label', (WidgetTester tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: ProfileScreen(
            userName: 'Abbat',
            userEmail: 'abbatpali@gmail.com',
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('abbatpali@gmail.com'), findsOneWidget);
      expect(find.text('Google Account Connected'), findsNothing);
    });

    testWidgets('6. Sign Out clears session keys (user_name, user_email, user_id, firebase_uid) in SharedPreferences', (WidgetTester tester) async {
      SharedPreferences.setMockInitialValues({
        'is_logged_in': true,
        'has_group': true,
        'firebase_uid': 'uid_123',
        'user_name': 'ihyal',
        'user_email': 'ihyal@streakwok.id',
        'user_id': 'gid_123',
      });

      await tester.pumpWidget(
        const MaterialApp(
          home: ProfileScreen(
            userName: 'ihyal',
            hasGroup: true,
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.scrollUntilVisible(
        find.text('Sign Out'),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.ensureVisible(find.text('Sign Out'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Sign Out'));
      await tester.pumpAndSettle();

      await tester.tap(find.widgetWithText(ElevatedButton, 'Sign Out').last);
      await tester.pump();
      await tester.pump(const Duration(seconds: 3));
      await tester.pumpAndSettle();

      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getBool('is_logged_in'), isFalse);
      expect(prefs.getBool('has_group'), isFalse);
      expect(prefs.getString('firebase_uid'), isNull);
      expect(prefs.getString('user_name'), isNull);
      expect(prefs.getString('user_email'), isNull);
      expect(prefs.getString('user_id'), isNull);
      expect(find.text('Continue with Google'), findsOneWidget);
    });

    testWidgets('7. ProfileScreen renders base64 photo, opens Profile Photo sheet, and GroupScreen shows member avatar photo', (WidgetTester tester) async {
      // Valid 1x1 PNG encoded into compact base64 data URI
      final tinyPngBytes = base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+ip1sAAAAASUVORK5CYII=',
      );
      final encodedPhoto = UserAvatar.encodeDataUri(tinyPngBytes);
      expect(UserAvatar.decodePhotoBytes(encodedPhoto), isNotNull);
      expect(UserAvatar.decodePhotoBytes('not-valid-%%%'), isNull);

      String? latestPhoto = encodedPhoto;
      await tester.pumpWidget(
        MaterialApp(
          home: ProfileScreen(
            userName: 'ihyal',
            profilePhoto: latestPhoto,
            googlePhotoUrl: 'https://example.com/avatar.jpg',
            onPhotoChanged: (val) => latestPhoto = val,
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Custom base64 memory image renders cleanly inside Profile hero avatar
      expect(find.byType(Image), findsOneWidget);

      await tester.tap(find.byKey(const Key('edit_profile_photo_btn')));
      await tester.pumpAndSettle();

      expect(find.text('Profile Photo'), findsOneWidget);
      expect(find.byKey(const Key('pick_photo_gallery_btn')), findsOneWidget);
      expect(find.byKey(const Key('pick_photo_camera_btn')), findsOneWidget);
      expect(find.byKey(const Key('use_google_photo_btn')), findsOneWidget);
      expect(find.byKey(const Key('remove_profile_photo_btn')), findsOneWidget);

      await tester.tap(find.byKey(const Key('remove_profile_photo_btn')));
      await tester.pumpAndSettle();

      expect(latestPhoto, isNull);
      expect(find.text('Profile photo removed'), findsOneWidget);
      expect(find.byType(Image), findsNothing);
      expect(find.text('I'), findsOneWidget);

      // Verify GroupScreen displays member photo via UserAvatar when provided
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: GroupScreen(
              userName: 'ihyal',
              hasGroup: true,
              isLeader: true,
              cloudMembers: [
                GroupMemberItem(
                  id: 'u1',
                  initials: 'IH',
                  name: 'ihyal',
                  role: 'Leader',
                  isLeader: true,
                  isDone: true,
                  isCurrentUser: true,
                  profilePhoto: encodedPhoto,
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(Image), findsOneWidget);
    });

    test('UserAvatar validates image magic bytes and rejects disguised non-image payloads', () {
      final pngBytes = base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+ip1sAAAAASUVORK5CYII=',
      );
      final jpegBytes = Uint8List.fromList([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10]);
      final webpBytes = Uint8List.fromList([
        0x52, 0x49, 0x46, 0x46, 0x24, 0x00, 0x00, 0x00, 0x57, 0x45, 0x42, 0x50,
      ]);

      expect(UserAvatar.detectImageMimeType(pngBytes), 'image/png');
      expect(UserAvatar.detectImageMimeType(jpegBytes), 'image/jpeg');
      expect(UserAvatar.detectImageMimeType(webpBytes), 'image/webp');
      expect(UserAvatar.encodeDataUri(pngBytes), startsWith('data:image/png;base64,'));

      final pdfBytes = Uint8List.fromList(utf8.encode('%PDF-1.4\n1 0 obj'));
      final htmlBytes = Uint8List.fromList(utf8.encode('<script>alert(1)</script>'));
      expect(UserAvatar.isSupportedImageBytes(pdfBytes), isFalse);
      expect(UserAvatar.isSupportedImageBytes(htmlBytes), isFalse);
      expect(
        UserAvatar.decodePhotoBytes('data:image/jpeg;base64,${base64Encode(pdfBytes)}'),
        isNull,
      );
      expect(
        UserAvatar.decodePhotoBytes('data:text/html;base64,${base64Encode(htmlBytes)}'),
        isNull,
      );
    });
  });

  group('Midtrans Sandbox Service & Setup Dialog', () {
    test('amountForPlan, key validation, and isPaidStatus helpers', () {
      expect(MidtransSandboxService.amountForPlan('Monthly'), 29000);
      expect(MidtransSandboxService.amountForPlan('Yearly'), 199000);

      expect(
        MidtransSandboxService.isValidSandboxServerKey('SB-Mid-server-1234567890'),
        isTrue,
      );
      expect(
        MidtransSandboxService.isValidSandboxServerKey('Mid-server-1234567890'),
        isFalse,
      );
      expect(
        MidtransSandboxService.isValidSandboxServerKey('SB-Mid-server-1'),
        isFalse,
      );

      expect(MidtransSandboxService.isPaidStatus('settlement'), isTrue);
      expect(
        MidtransSandboxService.isPaidStatus('capture', fraudStatus: 'accept'),
        isTrue,
      );
      expect(
        MidtransSandboxService.isPaidStatus('capture', fraudStatus: 'challenge'),
        isFalse,
      );
      expect(MidtransSandboxService.isPaidStatus('pending'), isFalse);
      expect(MidtransSandboxService.isPaidStatus('expire'), isFalse);
    });

    test('createSnapTransaction & fetchTransactionStatus handle 200, 401, and 404', () async {
      final mockClient = MockClient((request) async {
        if (request.url.toString() ==
            'https://app.sandbox.midtrans.com/snap/v1/transactions') {
          expect(request.headers['Authorization'], startsWith('Basic '));
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          final txDetails = body['transaction_details'] as Map<String, dynamic>;
          expect(txDetails['gross_amount'], 29000);

          if (request.headers['Authorization'] ==
              MidtransSandboxService.basicAuthHeader('SB-Mid-server-invalid-key-01')) {
            return http.Response('{"error_messages":["Access denied"]}', 401);
          }

          return http.Response(
            jsonEncode({
              'token': 'snap-tok-123',
              'redirect_url': 'https://app.sandbox.midtrans.com/snap/v2/vtweb/snap-tok-123',
            }),
            201,
          );
        }

        if (request.url.path.endsWith('/SWOK-PAID/status')) {
          return http.Response(
            jsonEncode({
              'status_code': '200',
              'order_id': 'SWOK-PAID',
              'transaction_status': 'settlement',
              'payment_type': 'gopay',
            }),
            200,
          );
        }

        if (request.url.path.endsWith('/SWOK-MISSING/status')) {
          return http.Response(
            jsonEncode({'status_code': '404', 'status_message': 'Transaction doesn\'t exist.'}),
            200,
          );
        }

        return http.Response('Not found', 404);
      });

      final service = MidtransSandboxService(client: mockClient);

      final snap = await service.createSnapTransaction(
        serverKey: 'SB-Mid-server-valid-key-0001',
        planLabel: 'Monthly',
        customerName: 'Ihyal',
        customerEmail: 'ihyal@example.com',
        orderId: 'SWOK-PAID',
      );
      expect(snap.orderId, 'SWOK-PAID');
      expect(snap.token, 'snap-tok-123');
      expect(
        snap.redirectUrl,
        'https://app.sandbox.midtrans.com/snap/v2/vtweb/snap-tok-123',
      );

      await expectLater(
        () => service.createSnapTransaction(
          serverKey: 'SB-Mid-server-invalid-key-01',
          planLabel: 'Monthly',
          customerName: 'Ihyal',
        ),
        throwsA(isA<MidtransException>().having((e) => e.isUnauthorized, 'isUnauthorized', isTrue)),
      );

      final paidStatus = await service.fetchTransactionStatus(
        orderId: 'SWOK-PAID',
        serverKey: 'SB-Mid-server-valid-key-0001',
      );
      expect(paidStatus.isPaid, isTrue);
      expect(paidStatus.transactionStatus, 'settlement');
      expect(paidStatus.paymentType, 'gopay');

      final missingStatus = await service.fetchTransactionStatus(
        orderId: 'SWOK-MISSING',
        serverKey: 'SB-Mid-server-valid-key-0001',
      );
      expect(missingStatus.isPaid, isFalse);
      expect(missingStatus.transactionStatus, 'not_found');
    });

    testWidgets('promptSandboxServerKeyIfNeeded validates, saves, and returns key', (WidgetTester tester) async {
      SharedPreferences.setMockInitialValues({});
      final service = MidtransSandboxService();
      String? resolvedKey;

      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (ctx) => Scaffold(
              body: ElevatedButton(
                key: const Key('open_prompt_btn'),
                onPressed: () async {
                  resolvedKey = await promptSandboxServerKeyIfNeeded(ctx, service);
                },
                child: const Text('Prompt'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.byKey(const Key('open_prompt_btn')));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('midtrans_key_dialog')), findsOneWidget);

      // Invalid key shows validation error and keeps dialog open
      await tester.enterText(find.byKey(const Key('midtrans_server_key_field')), 'bad-key');
      await tester.tap(find.byKey(const Key('save_midtrans_key_btn')));
      await tester.pumpAndSettle();
      expect(find.text('Format key harus diawali SB-Mid-server-...'), findsOneWidget);
      expect(resolvedKey, isNull);

      // Valid sandbox key saves and closes dialog
      const validKey = 'SB-Mid-server-DemoKey123456';
      await tester.enterText(find.byKey(const Key('midtrans_server_key_field')), validKey);
      await tester.tap(find.byKey(const Key('save_midtrans_key_btn')));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('midtrans_key_dialog')), findsNothing);
      expect(resolvedKey, validKey);
      expect(await service.getEffectiveServerKey(), validKey);
    });
  });
}
