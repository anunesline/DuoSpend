import 'dart:typed_data';

import 'package:app/features/receipt_scanner/domain/models/receipt_scan_image.dart';
import 'package:app/features/receipt_scanner/domain/models/receipt_text_recognition.dart';
import 'package:app/features/receipt_scanner/domain/repositories/receipt_text_recognition_provider.dart';
import 'package:app/features/receipt_scanner/domain/usecases/recognize_receipt_usecase.dart';
import 'package:flutter_test/flutter_test.dart';

class _FakeRecognitionProvider implements ReceiptTextRecognitionProvider {
  ReceiptScanImage? receivedImage;
  final String result;

  _FakeRecognitionProvider(this.result);

  @override
  Future<ReceiptTextRecognition> recognizeText(ReceiptScanImage image) async {
    receivedImage = image;
    return ReceiptTextRecognition(rawText: result);
  }
}

void main() {
  test(
    'reconhece e converte uma imagem em prévia sem persistir transação',
    () async {
      final provider = _FakeRecognitionProvider(
        'LOJA DUO\n25/08/2026\nTOTAL 19,90',
      );
      final useCase = RecognizeReceiptUseCase(recognitionProvider: provider);
      final image = ReceiptScanImage(
        bytes: Uint8List.fromList([1, 2, 3]),
        mimeType: 'image/jpeg',
      );

      final result = await useCase(image);

      expect(provider.receivedImage, same(image));
      expect(result.merchant, 'LOJA DUO');
      expect(result.totalAmount, 19.90);
    },
  );

  test('preserva geometria até o parser sem parear linhas vizinhas', () async {
    final image = ReceiptScanImage(
      bytes: Uint8List.fromList([1]),
      mimeType: 'image/jpeg',
    );
    final diagnostics = <Object>[];

    final result = await RecognizeReceiptUseCase(
      recognitionProvider: _SpatialRecognitionProvider(),
      onDiagnostic: diagnostics.add,
    )(image);

    expect(result.items, hasLength(1));
    expect(result.items.single.description, 'Produto espacial');
    expect(result.items.single.totalPrice, 7.89);
    expect(diagnostics, hasLength(1));
  });
}

class _SpatialRecognitionProvider implements ReceiptTextRecognitionProvider {
  @override
  Future<ReceiptTextRecognition> recognizeText(ReceiptScanImage image) async {
    ReceiptTextBounds bounds(double left, double top) => ReceiptTextBounds(
      left: left,
      top: top,
      right: left + 20,
      bottom: top + 10,
    );
    ReceiptRecognizedElement cell(String text, double left, double top) =>
        ReceiptRecognizedElement(text: text, bounds: bounds(left, top));
    ReceiptRecognizedLine line(List<ReceiptRecognizedElement> elements) =>
        ReceiptRecognizedLine(
          text: elements.map((element) => element.text).join(' '),
          bounds: bounds(elements.first.bounds.left, elements.first.bounds.top),
          elements: elements,
        );
    return ReceiptTextRecognition(
      rawText: 'MERCADO DUO\nTOTAL 7,89',
      lines: [
        line([cell('CÓDIGO', 0, 10), cell('DESCRIÇÃO', 100, 10)]),
        line([
          cell('001', 0, 30),
          cell('7890000000000', 30, 30),
          cell('Produto', 160, 30),
          cell('espacial', 230, 30),
          cell('1', 450, 30),
          cell('UN', 480, 30),
          cell('X', 520, 30),
          cell('7,89', 550, 30),
          cell('7,89', 620, 30),
        ]),
        line([cell('Qtde', 0, 60), cell('total', 50, 60)]),
      ],
    );
  }
}
