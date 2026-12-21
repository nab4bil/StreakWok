import 'dart:convert';
import 'package:http/http.dart' as http;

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
    this.fulfilled = false,
  });

  final String orderId;
  final String transactionStatus;
  final String? fraudStatus;
  final String? paymentType;
  final bool isPaid;
  final bool fulfilled;
}

class MidtransException implements Exception {
  const MidtransException(this.message, {this.isUnauthorized = false});

  final String message;
  final bool isUnauthorized;

  @override
  String toString() => message;
}

/// Client for the StreakWok Cloudflare Workers Midtrans proxy.
/// The Midtrans Server Key lives exclusively in backend secrets — never in the
/// APK, memory, or local SharedPreferences.
///
/// Configure the deployed Worker URL at build time via:
/// `--dart-define=MIDTRANS_BACKEND_URL=https://streakwok-midtrans-proxy.<subdomain>.workers.dev`
class MidtransSandboxService {
  MidtransSandboxService({
    http.Client? client,
    String? backendBaseUrl,
  })  : _client = client ?? http.Client(),
        _backendBaseUrl = backendBaseUrl ?? compileTimeBackendUrl;

  static final MidtransSandboxService instance = MidtransSandboxService();

  static const String compileTimeBackendUrl =
      String.fromEnvironment('MIDTRANS_BACKEND_URL');

  final http.Client _client;
  final String _backendBaseUrl;

  String get _normalizedBaseUrl {
    final trimmed = _backendBaseUrl.trim();
    if (trimmed.isEmpty) return '';
    return trimmed.replaceAll(RegExp(r'/+$'), '');
  }

  bool get isConfigured => _normalizedBaseUrl.isNotEmpty;

  static int amountForPlan(String planLabel) {
    final normalized = planLabel.trim().toLowerCase();
    return normalized == 'monthly' ? 29000 : 199000;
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

  String _requireBaseUrl() {
    final base = _normalizedBaseUrl;
    if (base.isEmpty) {
      throw const MidtransException(
        "Checkout isn't set up on this build yet. Please try again later.",
      );
    }
    return base;
  }

  String _readServerError(String body, String fallback) {
    try {
      final decoded = jsonDecode(body);
      if (decoded is Map<String, dynamic>) {
        final msg = (decoded['error'] as String?)?.trim();
        if (msg != null && msg.isNotEmpty) return msg;
      }
    } catch (_) {
      // Fall back to default user-friendly message.
    }
    return fallback;
  }

  Future<MidtransSnapTransaction> createSnapTransaction({
    required String idToken,
    required String planLabel,
    String? customerName,
    String? customerEmail,
  }) async {
    final base = _requireBaseUrl();
    final cleanToken = idToken.trim();
    if (cleanToken.isEmpty) {
      throw const MidtransException(
        'Please sign in again before starting checkout.',
        isUnauthorized: true,
      );
    }

    final uri = Uri.parse('$base/create-transaction');
    final payload = <String, dynamic>{
      'planLabel': planLabel.trim(),
      if (customerName != null && customerName.trim().isNotEmpty)
        'customerName': customerName.trim(),
      if (customerEmail != null && customerEmail.trim().isNotEmpty)
        'customerEmail': customerEmail.trim(),
    };

    final http.Response response;
    try {
      response = await _client
          .post(
            uri,
            headers: {
              'Authorization': 'Bearer $cleanToken',
              'Content-Type': 'application/json',
              'Accept': 'application/json',
            },
            body: jsonEncode(payload),
          )
          .timeout(const Duration(seconds: 25));
    } catch (_) {
      throw const MidtransException(
        "Couldn't connect to checkout right now. Check your internet and try again.",
      );
    }

    if (response.statusCode == 401) {
      throw MidtransException(
        _readServerError(
          response.body,
          'Your session expired. Please sign in again.',
        ),
        isUnauthorized: true,
      );
    }

    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw MidtransException(
        _readServerError(
          response.body,
          "Couldn't start checkout right now. Please try again in a moment.",
        ),
      );
    }

    final decoded = jsonDecode(response.body);
    if (decoded is! Map<String, dynamic>) {
      throw const MidtransException(
        'Received an unexpected checkout response. Please try again.',
      );
    }

    final orderId = (decoded['orderId'] as String?)?.trim() ?? '';
    final token = (decoded['token'] as String?)?.trim() ?? '';
    final redirectUrl = (decoded['redirectUrl'] as String?)?.trim() ?? '';
    if (orderId.isEmpty || token.isEmpty || redirectUrl.isEmpty) {
      throw const MidtransException(
        "Checkout link wasn't ready. Please try again.",
      );
    }

    return MidtransSnapTransaction(
      orderId: orderId,
      token: token,
      redirectUrl: redirectUrl,
    );
  }

  Future<MidtransTransactionStatus> fetchTransactionStatus({
    required String orderId,
    required String idToken,
  }) async {
    final base = _requireBaseUrl();
    final cleanToken = idToken.trim();
    if (cleanToken.isEmpty) {
      throw const MidtransException(
        'Please sign in again to check payment status.',
        isUnauthorized: true,
      );
    }

    final uri = Uri.parse('$base/order-status').replace(
      queryParameters: {'order_id': orderId.trim()},
    );

    final http.Response response;
    try {
      response = await _client
          .get(
            uri,
            headers: {
              'Authorization': 'Bearer $cleanToken',
              'Accept': 'application/json',
            },
          )
          .timeout(const Duration(seconds: 20));
    } catch (_) {
      throw const MidtransException(
        "Couldn't check payment status right now. Check your internet and try again.",
      );
    }

    if (response.statusCode == 401) {
      throw MidtransException(
        _readServerError(
          response.body,
          'Your session expired. Please sign in again.',
        ),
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
      throw MidtransException(
        _readServerError(
          response.body,
          "Couldn't read payment status right now. Please try again.",
        ),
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

    final txStatus =
        (decoded['transactionStatus'] as String?)?.trim() ?? 'pending';
    final fraudStatus = (decoded['fraudStatus'] as String?)?.trim();
    final paymentType = (decoded['paymentType'] as String?)?.trim();
    final fulfilled = (decoded['fulfilled'] as bool?) ?? false;
    final paidFlag = decoded['isPaid'] as bool?;

    return MidtransTransactionStatus(
      orderId: orderId,
      transactionStatus: txStatus,
      fraudStatus: fraudStatus,
      paymentType: paymentType,
      isPaid: paidFlag ?? isPaidStatus(txStatus, fraudStatus: fraudStatus),
      fulfilled: fulfilled,
    );
  }
}
