/// Estruturas neutras de OCR: nenhum tipo do ML Kit atravessa esta fronteira.
class ReceiptTextBounds {
  final double left;
  final double top;
  final double right;
  final double bottom;

  const ReceiptTextBounds({
    required this.left,
    required this.top,
    required this.right,
    required this.bottom,
  });

  double get width => right - left;
  double get centerX => (left + right) / 2;
  double get height => bottom - top;
  double get centerY => (top + bottom) / 2;
}

class ReceiptRecognizedElement {
  final String text;
  final ReceiptTextBounds bounds;
  final int? blockIndex;
  final int? lineIndex;

  const ReceiptRecognizedElement({
    required this.text,
    required this.bounds,
    this.blockIndex,
    this.lineIndex,
  });
}

class ReceiptRecognizedLine {
  final String text;
  final ReceiptTextBounds bounds;
  final List<ReceiptRecognizedElement> elements;
  final int? blockIndex;
  final int? lineIndex;

  const ReceiptRecognizedLine({
    required this.text,
    required this.bounds,
    this.elements = const [],
    this.blockIndex,
    this.lineIndex,
  });
}

class ReceiptTextRecognition {
  final String rawText;
  final List<ReceiptRecognizedLine> lines;

  const ReceiptTextRecognition({required this.rawText, this.lines = const []});
}
