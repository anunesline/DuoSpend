import 'package:app/features/receipt_scanner/domain/models/receipt_text_recognition.dart';
import 'package:app/features/receipt_scanner/domain/services/receipt_spatial_layout_reconstructor.dart';
import 'package:flutter_test/flutter_test.dart';

ReceiptRecognizedElement _cell(
  String text,
  double left,
  double top, {
  double width = 28,
}) => ReceiptRecognizedElement(
  text: text,
  bounds: ReceiptTextBounds(
    left: left,
    top: top,
    right: left + width,
    bottom: top + 12,
  ),
);

ReceiptRecognizedLine _line(List<ReceiptRecognizedElement> elements) =>
    ReceiptRecognizedLine(
      text: elements.map((element) => element.text).join(' '),
      bounds: ReceiptTextBounds(
        left: elements.first.bounds.left,
        top: elements
            .map((element) => element.bounds.top)
            .reduce((a, b) => a < b ? a : b),
        right: elements.last.bounds.right,
        bottom: elements
            .map((element) => element.bounds.bottom)
            .reduce((a, b) => a > b ? a : b),
      ),
      elements: elements,
    );

void main() {
  const reconstructor = ReceiptSpatialLayoutReconstructor();

  test('reconstrói uma linha física com pequenas diferenças verticais', () {
    final layout = reconstructor.reconstruct([
      _line([_cell('CÓDIGO', 10, 30), _cell('DESCRIÇÃO', 120, 30)]),
      _line([
        _cell('001', 10, 60),
        _cell('7896256604962', 45, 62),
        _cell('Leite', 160, 59),
        _cell('Cond', 205, 61),
        _cell('395g', 248, 60),
        _cell('Tirol', 290, 62),
        _cell('1', 500, 59),
        _cell('UN', 530, 61),
        _cell('X', 565, 60),
        _cell('7,89', 600, 62),
        _cell('7,89', 680, 59),
      ]),
    ]);

    expect(layout.rows, hasLength(2));
    expect(layout.items, hasLength(1));
    final item = layout.items.single;
    expect(item.description, 'Leite Cond 395g Tirol');
    expect(item.printedCode, '7896256604962');
    expect(item.quantity, 1);
    expect(item.unit, 'UN');
    expect(item.unitPrice, 7.89);
    expect(item.totalPrice, 7.89);
  });

  test('mantém item parcial e não cruza preço da linha vizinha', () {
    final layout = reconstructor.reconstruct([
      _line([_cell('CÓDIGO', 10, 30), _cell('DESCRIÇÃO', 120, 30)]),
      _line([
        _cell('002', 10, 60),
        _cell('7898215151784', 45, 60),
        _cell('Creme', 160, 60),
        _cell('de', 220, 60),
        _cell('Leite', 250, 60),
      ]),
      _line([
        _cell('1', 500, 82),
        _cell('UN', 530, 82),
        _cell('X', 565, 82),
        _cell('4,99', 600, 82),
        _cell('4,99', 680, 82),
      ]),
    ]);

    final item = layout.items.single;
    expect(item.description, 'Creme de Leite');
    expect(item.quantity, isNull);
    expect(item.unitPrice, isNull);
    expect(item.totalPrice, isNull);
  });

  test('ignora ruído e desconto em faixa subsequente', () {
    final layout = reconstructor.reconstruct([
      _line([_cell('F2', 10, 5), _cell('HD080', 80, 5)]),
      _line([_cell('CÓDIGO', 10, 30), _cell('DESCRIÇÃO', 120, 30)]),
      _line([
        _cell('003', 10, 60),
        _cell('7898215151784', 45, 60),
        _cell('Descrição', 160, 60, width: 80),
        _cell('longa', 245, 60),
        _cell('1', 500, 60),
        _cell('UN', 530, 60),
        _cell('X', 565, 60),
        _cell('19,99', 600, 60),
        _cell('19,99', 680, 60),
      ]),
      _line([_cell('Desconto', 160, 82), _cell('-2,00', 680, 82)]),
      _line([_cell('Qtde', 10, 110), _cell('total', 60, 110)]),
    ]);

    expect(layout.items, hasLength(1));
    expect(layout.items.single.description, 'Descrição longa');
    expect(layout.items.single.totalPrice, 19.99);
  });
}
