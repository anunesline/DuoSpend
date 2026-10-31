import 'receipt_scan_result.dart';
import 'receipt_text_recognition.dart';
import '../services/receipt_spatial_layout_reconstructor.dart';

/// Captura temporária de QA do reconhecimento, antes de qualquer revisão ou
/// persistência. A geometria é uma cópia neutra da porta ML Kit.
class ReceiptRecognitionDiagnostic {
  final String rawText;
  final ReceiptScanResult parsedResult;
  final List<ReceiptRecognizedLine> recognizedLines;
  final ReceiptSpatialLayout spatialLayout;

  const ReceiptRecognitionDiagnostic({
    required this.rawText,
    required this.parsedResult,
    this.recognizedLines = const [],
    this.spatialLayout = const ReceiptSpatialLayout(),
  });
}
