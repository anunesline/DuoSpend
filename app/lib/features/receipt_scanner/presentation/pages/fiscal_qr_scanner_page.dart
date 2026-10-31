import 'package:flutter/material.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

/// Captures the raw fiscal QR payload and returns it to the receipt workflow.
/// Fiscal lookup, review and transaction creation remain outside this page.
class FiscalQrScannerPage extends StatefulWidget {
  const FiscalQrScannerPage({super.key});

  @override
  State<FiscalQrScannerPage> createState() => _FiscalQrScannerPageState();
}

class _FiscalQrScannerPageState extends State<FiscalQrScannerPage> {
  final MobileScannerController _controller = MobileScannerController(
    formats: const [BarcodeFormat.qrCode],
  );
  bool _hasReadCode = false;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _onDetect(BarcodeCapture capture) {
    if (_hasReadCode) return;
    final rawValue = capture.barcodes
        .map((barcode) => barcode.rawValue)
        .whereType<String>()
        .map((value) => value.trim())
        .firstWhere((value) => value.isNotEmpty, orElse: () => '');
    if (rawValue.isEmpty) return;

    _hasReadCode = true;
    _controller.stop();
    Navigator.of(context).pop(rawValue);
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Ler QR fiscal')),
    body: Stack(
      fit: StackFit.expand,
      children: [
        MobileScanner(controller: _controller, onDetect: _onDetect),
        const IgnorePointer(
          child: Center(
            child: DecoratedBox(
              decoration: BoxDecoration(
                border: Border.fromBorderSide(
                  BorderSide(color: Colors.white, width: 3),
                ),
                borderRadius: BorderRadius.all(Radius.circular(16)),
              ),
              child: SizedBox(width: 230, height: 230),
            ),
          ),
        ),
        const Positioned(
          left: 24,
          right: 24,
          bottom: 40,
          child: Text(
            'Aponte para o QR Code da nota fiscal.',
            textAlign: TextAlign.center,
            style: TextStyle(color: Colors.white),
          ),
        ),
      ],
    ),
  );
}
