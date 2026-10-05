import 'dart:ui' show Rect;

import 'package:google_mlkit_text_recognition/google_mlkit_text_recognition.dart';

import '../../domain/models/receipt_scan_image.dart';
import '../../domain/models/receipt_text_recognition.dart';
import '../../domain/repositories/receipt_text_recognition_provider.dart';

class GoogleMlKitReceiptTextRecognitionProvider
    implements ReceiptTextRecognitionProvider {
  @override
  Future<ReceiptTextRecognition> recognizeText(ReceiptScanImage image) async {
    final filePath = image.filePath;
    if (filePath == null || filePath.isEmpty) {
      throw StateError(
        'A imagem selecionada não possui caminho local para OCR.',
      );
    }

    final recognizer = TextRecognizer(script: TextRecognitionScript.latin);
    try {
      final inputImage = InputImage.fromFilePath(filePath);
      final recognizedText = await recognizer.processImage(inputImage);
      return ReceiptTextRecognition(
        rawText: recognizedText.text,
        lines: [
          for (
            var blockIndex = 0;
            blockIndex < recognizedText.blocks.length;
            blockIndex++
          )
            for (
              var lineIndex = 0;
              lineIndex < recognizedText.blocks[blockIndex].lines.length;
              lineIndex++
            )
              ReceiptRecognizedLine(
                text: recognizedText.blocks[blockIndex].lines[lineIndex].text,
                bounds: _bounds(
                  recognizedText
                      .blocks[blockIndex]
                      .lines[lineIndex]
                      .boundingBox,
                ),
                blockIndex: blockIndex,
                lineIndex: lineIndex,
                elements: [
                  for (final element
                      in recognizedText
                          .blocks[blockIndex]
                          .lines[lineIndex]
                          .elements)
                    ReceiptRecognizedElement(
                      text: element.text,
                      bounds: _bounds(element.boundingBox),
                      blockIndex: blockIndex,
                      lineIndex: lineIndex,
                    ),
                ],
              ),
        ],
      );
    } finally {
      await recognizer.close();
    }
  }

  ReceiptTextBounds _bounds(Rect rect) => ReceiptTextBounds(
    left: rect.left,
    top: rect.top,
    right: rect.right,
    bottom: rect.bottom,
  );
}
