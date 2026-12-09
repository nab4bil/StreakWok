import 'package:flutter/material.dart';
import 'package:webview_flutter/webview_flutter.dart';
import '../../../core/constants/app_colors.dart';
import '../../../core/services/midtrans_sandbox_service.dart';

/// Prompts for a Midtrans Sandbox Server Key only when none was configured
/// at build time (`--dart-define=MIDTRANS_SERVER_KEY=...`) or saved locally.
Future<String?> promptSandboxServerKeyIfNeeded(
  BuildContext context,
  MidtransSandboxService service,
) async {
  final existing = await service.getEffectiveServerKey();
  if (existing != null && existing.isNotEmpty) return existing;
  if (!context.mounted) return null;

  final controller = TextEditingController();
  String? errorText;

  return showDialog<String>(
    context: context,
    builder: (dialogContext) => StatefulBuilder(
      builder: (ctx, setDialogState) => AlertDialog(
        key: const Key('midtrans_key_dialog'),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: const Text(
          'Midtrans Sandbox Setup',
          style: TextStyle(
            fontWeight: FontWeight.w800,
            color: AppColors.textMain,
          ),
        ),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'Masukkan Server Key Sandbox dari dashboard.sandbox.midtrans.com (Settings > Access Keys). Key ini hanya disimpan lokal untuk testing Sandbox.',
                style: TextStyle(
                  fontSize: 12,
                  color: AppColors.textMuted,
                  height: 1.4,
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                key: const Key('midtrans_server_key_field'),
                controller: controller,
                autocorrect: false,
                enableSuggestions: false,
                decoration: InputDecoration(
                  labelText: 'Sandbox Server Key',
                  hintText: 'SB-Mid-server-...',
                  errorText: errorText,
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(null),
            child: const Text('Cancel', style: TextStyle(color: AppColors.textMuted)),
          ),
          ElevatedButton(
            key: const Key('save_midtrans_key_btn'),
            onPressed: () async {
              final raw = controller.text.trim();
              if (!MidtransSandboxService.isValidSandboxServerKey(raw)) {
                setDialogState(() {
                  errorText = 'Format key harus diawali SB-Mid-server-...';
                });
                return;
              }
              await service.saveSandboxServerKey(raw);
              if (dialogContext.mounted) {
                Navigator.of(dialogContext).pop(raw);
              }
            },
            style: ElevatedButton.styleFrom(
              backgroundColor: AppColors.primary,
              foregroundColor: Colors.white,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(10),
              ),
            ),
            child: const Text('Continue'),
          ),
        ],
      ),
    ),
  );
}

/// In-app WebView checkout page for Midtrans Snap Sandbox with status polling.
class MidtransCheckoutScreen extends StatefulWidget {
  const MidtransCheckoutScreen({
    super.key,
    required this.snapRedirectUrl,
    required this.orderId,
    required this.planLabel,
    required this.serverKey,
    this.service,
  });

  final String snapRedirectUrl;
  final String orderId;
  final String planLabel;
  final String serverKey;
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
                        'Gunakan metode VA / QRIS / simulator langsung di halaman Sandbox.',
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
      final status = await _service.fetchTransactionStatus(
        orderId: widget.orderId,
        serverKey: widget.serverKey,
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
                'Status saat ini: ${status.transactionStatus}. Selesaikan pembayaran Sandbox lalu tekan Cek Status.',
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
      final status = await _service.fetchTransactionStatus(
        orderId: widget.orderId,
        serverKey: widget.serverKey,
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
                'Midtrans Sandbox',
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
                  'Cek Status',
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
