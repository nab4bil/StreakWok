import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

class MidtransSnapTransaction {
  const MidtransSnapTransaction({
    required this.orderId,
    required this.token,
    required this.redirectUrl,
  });

  final String orderId;
  final String token;
  final String redirectUrl;
}

class MidtransTransactionStatus {
  const MidtransTransactionStatus({
    required this.orderId,
    required this.transactionStatus,
    this.fraudStatus,
    this.paymentType,
    required this.isPaid,
  });

  final String orderId;
  final String transactionStatus;
  final String? fraudStatus;
  final String? paymentType;
  final bool isPaid;
}

class MidtransException implements Exception {
  const MidtransException(this.message, {this.isUnauthorized = false});

  final String message;
  final bool isUnauthorized;

  @override
  String toString() => message;
}

/// Direct Midtrans Sandbox Snap & Status client for demo/project testing.
/// Never commit live Server Keys; supply via `--dart-define=MIDTRANS_SERVER_KEY=...`
/// or via the in-app Sandbox setup prompt saved in local SharedPreferences.
class MidtransSandboxService {
  MidtransSandboxService({http.Client? client})
      : _client = client ?? http.Client();

  static final MidtransSandboxService instance = MidtransSandboxService();

  static const String compileTimeServerKey =
      String.fromEnvironment('MIDTRANS_SERVER_KEY');
  static const String _prefsKey = 'midtrans_sandbox_server_key';

  static final Uri _snapEndpoint =
      Uri.parse('https://app.sandbox.midtrans.com/snap/v1/transactions');

  final http.Client _client;

  static int amountForPlan(String planLabel) {
    final normalized = planLabel.trim().toLowerCase();
    return normalized == 'monthly' ? 29000 : 199000;
  }

  static bool isValidSandboxServerKey(String rawKey) {
    final trimmed = rawKey.trim();
    return trimmed.startsWith('SB-Mid-server-') && trimmed.length >= 20;
  }

  static bool isPaidStatus(String? transactionStatus, {String? fraudStatus}) {
    final status = (transactionStatus ?? '').trim().toLowerCase();
    final fraud = (fraudStatus ?? '').trim().toLowerCase();
    if (status == 'settlement') return true;
    if (status == 'capture') {
      return fraud.isEmpty || fraud == 'accept';
    }
    return false;
  }

  static String generateOrderId({DateTime? now}) {
    final ts = (now ?? DateTime.now()).millisecondsSinceEpoch;
    return 'SWOK-$ts';
  }

  static String basicAuthHeader(String serverKey) {
    final token = base64Encode(utf8.encode('${serverKey.trim()}:'));
    return 'Basic $token';
  }

  Future<String?> getEffectiveServerKey() async {
    final compiled = compileTimeServerKey.trim();
    if (compiled.isNotEmpty) return compiled;

    final prefs = await SharedPreferences.getInstance();
    final saved = prefs.getString(_prefsKey)?.trim();
    if (saved != null && saved.isNotEmpty) return saved;
    return null;
  }

  Future<void> saveSandboxServerKey(String serverKey) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_prefsKey, serverKey.trim());
  }

  Future<void> clearSandboxServerKey() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_prefsKey);
  }

  Map<String, dynamic> buildSnapPayload({
    required String orderId,
    required String planLabel,
    required String customerName,
    String? customerEmail,
  }) {
    final amount = amountForPlan(planLabel);
    final cleanName = customerName.trim().isEmpty ? 'StreakWok User' : customerName.trim();
    final cleanEmail = customerEmail?.trim();

    return {
      'transaction_details': {
        'order_id': orderId,
        'gross_amount': amount,
      },
      'item_details': [
        {
          'id': 'streakwok_pro_${planLabel.trim().toLowerCase()}',
          'price': amount,
          'quantity': 1,
          'name': 'StreakWok Pro ($planLabel)',
        },
      ],
      'customer_details': {
        'first_name': cleanName,
        if (cleanEmail != null && cleanEmail.isNotEmpty) 'email': cleanEmail,
      },
    };
  }

  Future<MidtransSnapTransaction> createSnapTransaction({
    required String serverKey,
    required String planLabel,
    required String customerName,
    String? customerEmail,
    String? orderId,
  }) async {
    final effectiveOrderId = orderId ?? generateOrderId();
    final payload = buildSnapPayload(
      orderId: effectiveOrderId,
      planLabel: planLabel,
      customerName: customerName,
      customerEmail: customerEmail,
    );

    final http.Response response;
    try {
      response = await _client
          .post(
            _snapEndpoint,
            headers: {
              'Authorization': basicAuthHeader(serverKey),
              'Content-Type': 'application/json',
              'Accept': 'application/json',
            },
            body: jsonEncode(payload),
          )
          .timeout(const Duration(seconds: 20));
    } catch (_) {
      throw const MidtransException(
        "Couldn't connect to checkout right now. Check your internet and try again.",
      );
    }

    if (response.statusCode == 401) {
      throw const MidtransException(
        'Sandbox key was rejected. Double-check your SB-Mid-server-... key and try again.',
        isUnauthorized: true,
      );
    }

    if (response.statusCode < 200 || response.statusCode >= 300) {
      debugPrint('Midtrans createSnapTransaction HTTP ${response.statusCode}: ${response.body}');
      throw const MidtransException(
        "Couldn't start checkout right now. Please try again in a moment.",
      );
    }

    final decoded = jsonDecode(response.body);
    if (decoded is! Map<String, dynamic>) {
      throw const MidtransException("Received an unexpected checkout response. Please try again.");
    }

    final token = (decoded['token'] as String?)?.trim() ?? '';
    final redirectUrl = (decoded['redirect_url'] as String?)?.trim() ?? '';
    if (token.isEmpty || redirectUrl.isEmpty) {
      throw const MidtransException("Checkout link wasn't ready. Please try again.");
    }

    return MidtransSnapTransaction(
      orderId: effectiveOrderId,
      token: token,
      redirectUrl: redirectUrl,
    );
  }

  Future<MidtransTransactionStatus> fetchTransactionStatus({
    required String orderId,
    required String serverKey,
  }) async {
    final uri = Uri.parse('https://api.sandbox.midtrans.com/v2/$orderId/status');
    final http.Response response;
    try {
      response = await _client
          .get(
            uri,
            headers: {
              'Authorization': basicAuthHeader(serverKey),
              'Accept': 'application/json',
            },
          )
          .timeout(const Duration(seconds: 15));
    } catch (_) {
      throw const MidtransException(
        "Couldn't check payment status right now. Check your internet and try again.",
      );
    }

    if (response.statusCode == 401) {
      throw const MidtransException(
        'Sandbox key is invalid. Please re-enter your key and try again.',
        isUnauthorized: true,
      );
    }

    if (response.statusCode == 404) {
      return MidtransTransactionStatus(
        orderId: orderId,
        transactionStatus: 'not_found',
        isPaid: false,
      );
    }

    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw const MidtransException(
        "Couldn't read payment status right now. Please try again.",
      );
    }

    final decoded = jsonDecode(response.body);
    if (decoded is! Map<String, dynamic>) {
      return MidtransTransactionStatus(
        orderId: orderId,
        transactionStatus: 'unknown',
        isPaid: false,
      );
    }

    // Midtrans sometimes returns status_code "404" in JSON even with HTTP 200.
    if (decoded['status_code']?.toString() == '404') {
      return MidtransTransactionStatus(
        orderId: orderId,
        transactionStatus: 'not_found',
        isPaid: false,
      );
    }

    final txStatus = (decoded['transaction_status'] as String?)?.trim() ?? 'pending';
    final fraudStatus = (decoded['fraud_status'] as String?)?.trim();
    final paymentType = (decoded['payment_type'] as String?)?.trim();
    return MidtransTransactionStatus(
      orderId: orderId,
      transactionStatus: txStatus,
      fraudStatus: fraudStatus,
      paymentType: paymentType,
      isPaid: isPaidStatus(txStatus, fraudStatus: fraudStatus),
    );
  }
}
