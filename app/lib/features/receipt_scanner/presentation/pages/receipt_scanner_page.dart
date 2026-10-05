import 'package:flutter/material.dart';
import '../../../../shared/knowledge/products/product_repository.dart';

import '../../data/providers/google_mlkit_receipt_text_recognition_provider.dart';
import '../../data/providers/image_picker_receipt_image_capture_provider.dart';
import '../../data/providers/parana_fiscal_qr_lookup_provider.dart';
import '../../domain/models/fiscal_qr_lookup_status.dart';
import '../../domain/models/receipt_capture_source.dart';
import '../../domain/models/receipt_recognition_diagnostic.dart';
import '../../domain/models/receipt_transaction_draft.dart';
import '../../domain/usecases/lookup_fiscal_qr_usecase.dart';
import '../../domain/usecases/recognize_receipt_usecase.dart';
import '../controllers/receipt_scanner_controller.dart';
import 'fiscal_qr_scanner_page.dart';
import 'receipt_ocr_diagnostic_page.dart';
import 'receipt_scan_review_page.dart';

class ReceiptScannerPage extends StatefulWidget {
  final ProductRepository? productRepository;
  const ReceiptScannerPage({super.key, this.productRepository});

  @override
  State<ReceiptScannerPage> createState() => _ReceiptScannerPageState();
}

class _ReceiptScannerPageState extends State<ReceiptScannerPage> {
  late final ReceiptScannerController _controller;
  String? _ocrRawText;
  ReceiptRecognitionDiagnostic? _ocrDiagnostic;

  @override
  void initState() {
    super.initState();
    _controller = ReceiptScannerController(
      captureProvider: ImagePickerReceiptImageCaptureProvider(),
      recognizeReceiptUseCase: RecognizeReceiptUseCase(
        recognitionProvider: GoogleMlKitReceiptTextRecognitionProvider(),
        // TEMPORÁRIO QA: remover após capturar a foto real do cupom.
        onRawText: (rawText) => _ocrRawText = rawText,
        onDiagnostic: (diagnostic) => _ocrDiagnostic = diagnostic,
      ),
      lookupFiscalQrUseCase: LookupFiscalQrUseCase(
        providers: [ParanaFiscalQrLookupProvider()],
      ),
    );
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _capture(ReceiptCaptureSource source) async {
    _ocrRawText = null;
    _ocrDiagnostic = null;
    final draft = await _controller.captureAndRecognize(source);
    if (!mounted || draft == null) return;
    final rawText = _ocrRawText;
    final result = _controller.result;
    if (rawText != null && result != null) {
      final diagnostic =
          _ocrDiagnostic ??
          ReceiptRecognitionDiagnostic(rawText: rawText, parsedResult: result);
      await Navigator.push<void>(
        context,
        MaterialPageRoute(
          builder: (_) => ReceiptOcrDiagnosticPage(diagnostic: diagnostic),
        ),
      );
      if (!mounted) return;
    }
    await _review(draft);
  }

  Future<void> _scanQr() async {
    final rawValue = await Navigator.push<String>(
      context,
      MaterialPageRoute(builder: (_) => const FiscalQrScannerPage()),
    );
    if (!mounted || rawValue == null) return;

    final lookup = await _controller.lookupFiscalQr(rawValue);
    if (!mounted) return;
    if (lookup.status == FiscalQrLookupStatus.resolved &&
        _controller.draft != null) {
      await _review(_controller.draft!);
      return;
    }

    final message = lookup.status == FiscalQrLookupStatus.invalid
        ? 'Não foi possível ler o QR corretamente. Aponte novamente para o código.'
        : 'Não foi possível consultar esta nota. Use uma foto da nota.';
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _review(ReceiptTransactionDraft draft) async {
    final reviewedDraft = await Navigator.push<ReceiptTransactionDraft>(
      context,
      MaterialPageRoute(
        builder: (_) => ReceiptScanReviewPage(
          draft: draft,
          productRepository: widget.productRepository,
        ),
      ),
    );
    if (!mounted || reviewedDraft == null) return;
    Navigator.pop(context, reviewedDraft);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Scanner fiscal')),
      body: AnimatedBuilder(
        animation: _controller,
        builder: (context, _) {
          final isLoading =
              _controller.state == ReceiptScannerState.capturing ||
              _controller.state == ReceiptScannerState.recognizing;
          return Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Text(
                  'Escolha uma imagem da nota. Você poderá revisar tudo antes de criar a transação.',
                ),
                const SizedBox(height: 24),
                if (_controller.canScanFiscalQr) ...[
                  FilledButton.icon(
                    onPressed: isLoading ? null : _scanQr,
                    icon: const Icon(Icons.qr_code_scanner_rounded),
                    label: const Text('Ler QR fiscal'),
                  ),
                  const SizedBox(height: 12),
                ],
                OutlinedButton.icon(
                  onPressed: isLoading
                      ? null
                      : () => _capture(ReceiptCaptureSource.camera),
                  icon: const Icon(Icons.camera_alt_outlined),
                  label: const Text('Fotografar nota'),
                ),
                const SizedBox(height: 12),
                OutlinedButton.icon(
                  onPressed: isLoading
                      ? null
                      : () => _capture(ReceiptCaptureSource.gallery),
                  icon: const Icon(Icons.photo_library_outlined),
                  label: const Text('Escolher da galeria'),
                ),
                if (isLoading) ...[
                  const SizedBox(height: 28),
                  const Center(child: CircularProgressIndicator()),
                ],
                const Spacer(),
                const Text(
                  'O scanner não cria, movimenta ou confirma dinheiro.',
                  textAlign: TextAlign.center,
                ),
              ],
            ),
          );
        },
      ),
    );
  }
}
