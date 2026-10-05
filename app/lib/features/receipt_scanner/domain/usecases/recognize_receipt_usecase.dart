import '../models/receipt_scan_image.dart';
import '../models/receipt_recognition_diagnostic.dart';
import '../models/receipt_scan_result.dart';
import '../repositories/receipt_text_recognition_provider.dart';
import '../services/receipt_text_parser.dart';
import '../services/receipt_spatial_layout_reconstructor.dart';

/// Orquestra somente reconhecimento e parsing para a prévia editável.
/// A confirmação financeira continua sendo responsabilidade do fluxo normal
/// de criação de transação.
class RecognizeReceiptUseCase {
  final ReceiptTextRecognitionProvider _recognitionProvider;
  final ReceiptTextParser _textParser;
  final ReceiptSpatialLayoutReconstructor _spatialReconstructor;
  // TEMPORÁRIO QA: remover após a captura do cupom real do Galaxy S20.
  final void Function(String rawText)? onRawText;
  // TEMPORÁRIO QA: remover após validar a geometria na foto real.
  final void Function(ReceiptRecognitionDiagnostic diagnostic)? onDiagnostic;

  const RecognizeReceiptUseCase({
    required ReceiptTextRecognitionProvider recognitionProvider,
    ReceiptTextParser textParser = const ReceiptTextParser(),
    ReceiptSpatialLayoutReconstructor spatialReconstructor =
        const ReceiptSpatialLayoutReconstructor(),
    this.onRawText,
    this.onDiagnostic,
  }) : _recognitionProvider = recognitionProvider,
       _textParser = textParser,
       _spatialReconstructor = spatialReconstructor;

  Future<ReceiptScanResult> call(ReceiptScanImage image) async {
    final recognition = await _recognitionProvider.recognizeText(image);
    // TEMPORÁRIO QA: captura antes de qualquer interpretação do parser.
    onRawText?.call(recognition.rawText);
    final layout = _spatialReconstructor.reconstruct(recognition.lines);
    final result = _textParser.parse(
      recognition.rawText,
      spatialLayout: layout,
    );
    onDiagnostic?.call(
      ReceiptRecognitionDiagnostic(
        rawText: recognition.rawText,
        parsedResult: result,
        recognizedLines: recognition.lines,
        spatialLayout: layout,
      ),
    );
    return result;
  }
}
