import 'package:app/features/receipt_scanner/domain/models/receipt_transaction_draft.dart';
import 'package:app/features/receipt_scanner/domain/services/receipt_text_parser.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fixtures/receipt_condor_ocr_fixture.dart';

void main() {
  const parser = ReceiptTextParser();

  test(
    'fixture sanitizado preserva razão social, endereço e CNPJ separados',
    () {
      final result = parser.parse(receiptCondorOcrSanitized);

      expect(result.merchant, 'SUPERMERCADO EXEMPLO LTDA');
      expect(result.merchant, isNot(contains('RUA EXEMPLO')));
      expect(result.merchantTaxId, '00000000000100');
      expect(result.merchantAddress, contains('R RUA EXEMPLO'));
    },
  );

  test(
    'fixture reconstrói linhas adjacentes sem transformar fiscal em produto',
    () {
      final result = parser.parse(receiptCondorOcrSanitized);

      expect(result.totalAmount, 43.97);
      expect(result.discount, 1);
      expect(result.paymentMethodSuggestion, 'debitCard');
      expect(result.items, hasLength(3));
      expect(
        result.items.map((item) => item.description),
        containsAll(<String>[
          'LEITE TIROL',
          'CREME DE LEITE 200G',
          'ARROZ TIPO 1',
        ]),
      );
      expect(result.items.first.quantity, 1);
      expect(result.items.first.unit, 'UN');
      expect(result.items.first.unitPrice, 7.99);
      expect(result.items.first.totalPrice, 7.99);
      expect(result.items.first.discount, 1);
      expect(
        result.items.map((item) => item.description),
        isNot(contains('CHAVE DE ACESSO')),
      );
      expect(
        result.items.map((item) => item.description),
        isNot(contains('PROTOCOLO DE AUTORIZACAO')),
      );
      expect(
        result.items.map((item) => item.description),
        isNot(contains('TRIBUTOS APROXIMADOS')),
      );
    },
  );

  test(
    'código impresso permanece separado e não vira barcode ou productId',
    () {
      final result = parser.parse(receiptCondorOcrSanitized);
      final first = result.items.first;

      expect(first.printedCode, '7001');
      expect(first.productId, isNull);
      expect(first.originalDescription, contains('7001'));
    },
  );

  test('item desconhecido continua no draft sem depender do catálogo', () {
    final result = parser.parse(receiptCondorOcrSanitized);
    final draft = ReceiptTransactionDraft.fromScanResult(result);

    expect(draft.items, hasLength(3));
    expect(draft.items.every((item) => item.productId == null), isTrue);
    expect(draft.items.first.description, 'LEITE TIROL');
  });

  test('padrão genérico CNPJ e razão social na mesma linha', () {
    final result = parser.parse('''
CNPJ 12.345.678/0001-90 MERCADO DO BAIRRO LTDA
AV. CENTRAL, 10
1 UN X 5,00 5,00
VALOR A PAGAR R\$ 5,00
''');

    expect(result.merchant, 'MERCADO DO BAIRRO LTDA');
    expect(result.merchantTaxId, '12345678000190');
    expect(result.merchantAddress, 'AV. CENTRAL, 10');
    expect(result.items, hasLength(0));
  });
}
