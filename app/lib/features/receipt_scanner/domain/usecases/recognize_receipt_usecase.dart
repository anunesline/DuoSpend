import '../models/receipt_scan_image.dart';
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

  const RecognizeReceiptUseCase({
    required ReceiptTextRecognitionProvider recognitionProvider,
    ReceiptTextParser textParser = const ReceiptTextParser(),
    ReceiptSpatialLayoutReconstructor spatialReconstructor =
        const ReceiptSpatialLayoutReconstructor(),
  }) : _recognitionProvider = recognitionProvider,
       _textParser = textParser,
       _spatialReconstructor = spatialReconstructor;

  Future<ReceiptScanResult> call(ReceiptScanImage image) async {
    final recognition = await _recognitionProvider.recognizeText(image);
    if (recognition.rawText.trim().isEmpty) {
      throw StateError(
        'Não encontramos texto legível na imagem. Tente fotografar a nota '
        'mais de perto, com boa iluminação e sem cortar os itens.',
      );
    }

    final layout = _spatialReconstructor.reconstruct(recognition.lines);
    final result = _textParser.parse(
      recognition.rawText,
      spatialLayout: layout,
    );
    if (!result.hasRecognizedData) {
      throw StateError(
        'Não conseguimos identificar dados da nota. Tente outra foto ou '
        'revise a imagem antes de continuar.',
      );
    }
    return result;
  }
}
