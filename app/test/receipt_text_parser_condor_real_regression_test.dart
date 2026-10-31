import 'package:app/features/receipt_scanner/domain/models/receipt_transaction_draft.dart';
import 'package:app/features/receipt_scanner/domain/services/receipt_text_parser.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fixtures/receipt_condor_ocr_real_fixture.dart';

void main() {
  const parser = ReceiptTextParser();

  test('bruto real mantém os 26 candidatos e separa dados fiscais', () {
    final result = parser.parse(receiptCondorOcrReal);

    expect(result.merchant, 'Superaercado #ini Preco Ltda');
    expect(result.merchant, isNot(contains('Solin')));
    expect(result.merchantTaxId, '40789271000192');
    expect(result.merchantAddress, contains('R Rio SolinD8s'));
    expect(result.totalAmount, 253.26);
    expect(result.discount, 25.78);
    expect(result.paymentMethodSuggestion, 'debitCard');
    expect(result.items, hasLength(26));
  });

  test(
    'bruto real preserva descrições mesmo sem associação espacial segura',
    () {
      final result = parser.parse(receiptCondorOcrReal);
      final descriptions = result.items
          .map((item) => item.description)
          .toList();

      expect(descriptions.first, contains('Leite Cond 395g Tirol'));
      expect(descriptions, contains('Crene De Leite 200g Pi'));
      expect(descriptions, contains('Cafe Caboclo 500g'));
      expect(descriptions, isNot(contains('CNPJ')));
      expect(descriptions, isNot(contains('PROTOCOLO')));
      expect(descriptions, isNot(contains('OPERADOR')));
      expect(descriptions, isNot(contains('ECONOMIZOU')));
      expect(descriptions, isNot(contains('Mini Preso')));
      expect(descriptions.every((item) => !item.contains('Desconto')), isTrue);
    },
  );

  test('bruto real não transforma código interno em barcode ou productId', () {
    final result = parser.parse(receiptCondorOcrReal);

    expect(result.items.every((item) => item.productId == null), isTrue);
    expect(result.items.every((item) => item.printedCode != null), isTrue);
    expect(
      result.items.where((item) => item.quantity != null),
      isEmpty,
      reason:
          '25 linhas de preço não fecham com 26 candidatos e não devem ser pareadas cegamente',
    );
  });

  test('candidatos desconhecidos chegam ao draft para revisão humana', () {
    final result = parser.parse(receiptCondorOcrReal);
    final draft = ReceiptTransactionDraft.fromScanResult(result);

    expect(draft.items, hasLength(26));
    expect(draft.items.every((item) => item.productId == null), isTrue);
  });
}
