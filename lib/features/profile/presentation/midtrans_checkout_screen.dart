import 'package:flutter/material.dart';
import 'package:webview_flutter/webview_flutter.dart';
import '../../../core/constants/app_colors.dart';
import '../../../core/services/midtrans_sandbox_service.dart';

/// In-app WebView checkout page for Midtrans Snap via the StreakWok backend proxy.
/// No Midtrans Server Key is ever sent to or stored on the device.
class MidtransCheckoutScreen extends StatefulWidget {
  const MidtransCheckoutScreen({
    super.key,
    required this.snapRedirectUrl,
    required this.orderId,
    required this.planLabel,
    required this.getIdToken,
    this.service,
  });

  final String snapRedirectUrl;
  final String orderId;
  final String planLabel;
  final Future<String?> Function() getIdToken;
  final MidtransSandboxService? service;

  @override
  State<MidtransCheckoutScreen> createState() => _MidtransCheckoutScreenState();
}

class _MidtransCheckoutScreenState extends State<MidtransCheckoutScreen> {
  late final WebViewController _webController;
  MidtransSandboxService get _service =>
      widget.service ?? MidtransSandboxService.instance;

  int _loadingProgress = 0;
  bool _isCheckingStatus = false;
  bool _hasPoppedResult = false;

  @override
  void initState() {
    super.initState();
    _webController = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..setBackgroundColor(Colors.white)
      ..setNavigationDelegate(
        NavigationDelegate(
          onProgress: (progress) {
            if (!mounted) return;
            setState(() => _loadingProgress = progress);
          },
          onNavigationRequest: (request) {
            final uri = Uri.tryParse(request.url);
            final scheme = uri?.scheme.toLowerCase() ?? '';
            if (scheme != 'http' && scheme != 'https') {
              if (mounted) {
                ScaffoldMessenger.of(context)
                  ..clearSnackBars()
                  ..showSnackBar(
                    const SnackBar(
                      content: Text(
                        'Use VA, QRIS, or the simulator right here on the checkout page.',
                      ),
                    ),
                  );
              }
              return NavigationDecision.prevent;
            }
            return NavigationDecision.navigate;
          },
          onUrlChange: (change) {
            final url = change.url;
            if (url != null) {
              _handleCallbackUrl(url);
            }
          },
        ),
      )
      ..loadRequest(Uri.parse(widget.snapRedirectUrl));
  }

  void _handleCallbackUrl(String rawUrl) {
    final lower = rawUrl.toLowerCase();
    final looksPaid = lower.contains('transaction_status=settlement') ||
        lower.contains('transaction_status=capture') ||
        (lower.contains('status_code=200') && lower.contains('order_id=')) ||
        lower.contains('#/success');
    final looksFailed = lower.contains('transaction_status=deny') ||
        lower.contains('transaction_status=cancel') ||
        lower.contains('transaction_status=expire');

    if (looksPaid) {
      _verifyStatus(autoCloseOnResult: true, expectedSuccess: true);
    } else if (looksFailed) {
      _verifyStatus(autoCloseOnResult: true, expectedSuccess: false);
    }
  }

  Future<void> _verifyStatus({
    bool autoCloseOnResult = false,
    bool? expectedSuccess,
  }) async {
    if (_isCheckingStatus || _hasPoppedResult) return;
    setState(() => _isCheckingStatus = true);
    try {
      final idToken = await widget.getIdToken();
      if (idToken == null || idToken.trim().isEmpty) {
        if (!mounted || autoCloseOnResult) return;
        ScaffoldMessenger.of(context)
          ..clearSnackBars()
          ..showSnackBar(
            const SnackBar(
              content: Text('Please sign in again to verify payment status.'),
              backgroundColor: Colors.redAccent,
            ),
          );
        return;
      }

      final status = await _service.fetchTransactionStatus(
        orderId: widget.orderId,
        idToken: idToken,
      );
      if (!mounted || _hasPoppedResult) return;

      if (status.isPaid) {
        _finishWithResult(true);
        return;
      }

      if (autoCloseOnResult && expectedSuccess == false) {
        _finishWithResult(false);
        return;
      }

      if (!autoCloseOnResult) {
        ScaffoldMessenger.of(context)
          ..clearSnackBars()
          ..showSnackBar(
            SnackBar(
              content: Text(
                'Current status: ${status.transactionStatus}. Finish payment first, then tap Check Status.',
              ),
              backgroundColor: const Color(0xFF1A1D1E),
            ),
          );
      }
    } on MidtransException catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
        ..clearSnackBars()
        ..showSnackBar(
          SnackBar(content: Text(e.message), backgroundColor: Colors.redAccent),
        );
    } finally {
      if (mounted) {
        setState(() => _isCheckingStatus = false);
      }
    }
  }

  Future<void> _handleClosePressed() async {
    if (_isCheckingStatus || _hasPoppedResult) return;
    setState(() => _isCheckingStatus = true);
    try {
      final idToken = await widget.getIdToken();
      if (idToken == null || idToken.trim().isEmpty) {
        _finishWithResult(false);
        return;
      }
      final status = await _service.fetchTransactionStatus(
        orderId: widget.orderId,
        idToken: idToken,
      );
      _finishWithResult(status.isPaid);
    } catch (_) {
      _finishWithResult(false);
    }
  }

  void _finishWithResult(bool success) {
    if (_hasPoppedResult || !mounted) return;
    _hasPoppedResult = true;
    Navigator.of(context).pop(success);
  }

  @override
  Widget build(BuildContext context) {
    final amount = MidtransSandboxService.amountForPlan(widget.planLabel);
    final amountText = amount == 29000 ? 'Rp 29.000' : 'Rp 199.000';

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) {
          _handleClosePressed();
        }
      },
      child: Scaffold(
        backgroundColor: Colors.white,
        appBar: AppBar(
          backgroundColor: Colors.white,
          foregroundColor: AppColors.textMain,
          elevation: 0,
          leading: IconButton(
            key: const Key('close_midtrans_checkout_btn'),
            icon: const Icon(Icons.close_rounded),
            onPressed: _handleClosePressed,
          ),
          title: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'Secure Checkout',
                style: TextStyle(fontSize: 15, fontWeight: FontWeight.w800),
              ),
              Text(
                '${widget.planLabel} • $amountText',
                style: const TextStyle(
                  fontSize: 11,
                  color: AppColors.textMuted,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
          actions: [
            Padding(
              padding: const EdgeInsets.only(right: 10),
              child: TextButton.icon(
                key: const Key('verify_midtrans_status_btn'),
                onPressed: _isCheckingStatus
                    ? null
                    : () => _verifyStatus(autoCloseOnResult: false),
                icon: _isCheckingStatus
                    ? const SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.verified_outlined, size: 16),
                label: const Text(
                  'Check Status',
                  style: TextStyle(fontWeight: FontWeight.w700, fontSize: 12),
                ),
              ),
            ),
          ],
          bottom: PreferredSize(
            preferredSize: const Size.fromHeight(3),
            child: _loadingProgress < 100
                ? LinearProgressIndicator(
                    value: _loadingProgress / 100.0,
                    minHeight: 3,
                    color: AppColors.primary,
                    backgroundColor: const Color(0xFFE6ECE8),
                  )
                : const Divider(height: 1, color: Color(0xFFE6ECE8)),
          ),
        ),
        body: WebViewWidget(controller: _webController),
      ),
    );
  }
}
