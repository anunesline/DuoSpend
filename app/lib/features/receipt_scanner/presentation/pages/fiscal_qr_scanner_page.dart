import 'package:flutter/material.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

import '../../data/providers/parana_fiscal_qr_lookup_provider.dart';

/// Lê somente o conteúdo do QR. A consulta fiscal e qualquer fluxo
/// financeiro acontecem depois desta tela.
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
  ParanaFiscalQrDiagnostic? _diagnostic;
  final ParanaFiscalQrLookupProvider _provider = ParanaFiscalQrLookupProvider();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _onDetect(BarcodeCapture capture) {
    if (_hasReadCode) return;
    String? rawValue;
    for (final barcode in capture.barcodes) {
      final value = barcode.rawValue;
      if (value != null && value.trim().isNotEmpty) {
        rawValue = value;
        break;
      }
    }
    if (rawValue == null || rawValue.trim().isEmpty) return;

    _hasReadCode = true;
    _controller.stop();
    final diagnostic = _provider.diagnoseRaw(rawValue);
    debugPrint('QR_DIAGNOSTIC rawValue=${diagnostic.rawValue}');
    debugPrint(
      'QR_DIAGNOSTIC url=${diagnostic.uri?.toString() ?? '<invalid>'}',
    );
    debugPrint('QR_DIAGNOSTIC accessKey=${diagnostic.accessKey ?? '<none>'}');
    debugPrint('QR_DIAGNOSTIC version=${diagnostic.version ?? '<none>'}');
    debugPrint(
      'QR_DIAGNOSTIC environment=${diagnostic.environment ?? '<none>'}',
    );
    debugPrint('QR_DIAGNOSTIC parameterCount=${diagnostic.parameters.length}');
    for (var index = 0; index < diagnostic.parameters.length; index++) {
      debugPrint(
        'QR_DIAGNOSTIC parameter[$index]=${diagnostic.parameters[index]}',
      );
    }
    debugPrint(
      'QR_DIAGNOSTIC providerAccepts=${diagnostic.providerAccepts} '
      'reason=${diagnostic.rejectionReason ?? '<none>'}',
    );
    setState(() => _diagnostic = diagnostic);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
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
          if (_diagnostic != null)
            Positioned.fill(
              child: ColoredBox(
                color: Color(0xF003070C),
                child: SafeArea(
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: _DiagnosticPanel(
                      diagnostic: _diagnostic!,
                      onClose: () =>
                          Navigator.pop(context, _diagnostic!.rawValue),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _DiagnosticPanel extends StatelessWidget {
  final ParanaFiscalQrDiagnostic diagnostic;
  final VoidCallback onClose;

  const _DiagnosticPanel({required this.diagnostic, required this.onClose});

  @override
  Widget build(BuildContext context) {
    final uriText = diagnostic.uri?.toString() ?? '<URL inválida>';
    final reason =
        diagnostic.rejectionReason ??
        'Provider aceita o formato atual; nenhuma consulta foi executada.';
    return Card(
      color: const Color(0xFF101925),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Text(
              'Diagnóstico do QR fiscal',
              style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 8),
            const Text(
              'Nenhuma consulta, importação ou gravação foi executada.',
              style: TextStyle(color: Colors.white70),
            ),
            const SizedBox(height: 12),
            Expanded(
              child: SelectionArea(
                child: SingleChildScrollView(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      _DiagnosticValue(
                        label: 'rawValue completo',
                        value: diagnostic.rawValue,
                      ),
                      _DiagnosticValue(label: 'URL', value: uriText),
                      _DiagnosticValue(
                        label: 'Chave de acesso',
                        value: diagnostic.accessKey ?? '<não identificada>',
                      ),
                      _DiagnosticValue(
                        label: 'Versão',
                        value: diagnostic.version ?? '<não identificada>',
                      ),
                      _DiagnosticValue(
                        label: 'Ambiente',
                        value: diagnostic.environment ?? '<não identificado>',
                      ),
                      _DiagnosticValue(
                        label: 'Quantidade de parâmetros',
                        value: '${diagnostic.parameters.length}',
                      ),
                      for (
                        var index = 0;
                        index < diagnostic.parameters.length;
                        index++
                      )
                        _DiagnosticValue(
                          label: 'Parâmetro [$index]',
                          value: diagnostic.parameters[index],
                        ),
                      _DiagnosticValue(
                        label: 'Provider aceita?',
                        value: diagnostic.providerAccepts ? 'sim' : 'não',
                      ),
                      _DiagnosticValue(
                        label: 'Motivo da rejeição',
                        value: reason,
                      ),
                    ],
                  ),
                ),
              ),
            ),
            const SizedBox(height: 12),
            FilledButton(
              onPressed: onClose,
              child: const Text('Fechar diagnóstico'),
            ),
          ],
        ),
      ),
    );
  }
}

class _DiagnosticValue extends StatelessWidget {
  final String label;
  final String value;

  const _DiagnosticValue({required this.label, required this.value});

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 10),
    child: Text.rich(
      TextSpan(
        children: [
          TextSpan(
            text: '$label:\n',
            style: const TextStyle(fontWeight: FontWeight.w700),
          ),
          TextSpan(text: value),
        ],
      ),
    ),
  );
}
