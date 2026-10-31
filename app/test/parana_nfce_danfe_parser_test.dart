import 'package:app/features/receipt_scanner/data/parsers/parana_nfce_danfe_parser.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fixtures/parana_nfce_danfe_fixture.dart';

void main() {
  const parser = ParanaNfceDanfeParser();

  test('DANFE PR sanitizada produz 26 itens e dados fiscais revisáveis', () {
    final result = parser.parseDanfe(
      html: paranaNfceDanfeFixture(),
      expectedAccessKey: paranaNfceAccessKey,
    );
    expect(result, isNotNull);
    expect(result!.items, hasLength(26));
    expect(result.merchant, 'Mercado Exemplo Ltda');
    expect(result.merchantTaxId, '40789271000192');
    expect(result.items.first.printedCode, '1000001');
    expect(result.items.first.barcodeCandidate, isNull);
    expect(result.items.first.productId, isNull);
    expect(result.items.first.quantity, 1);
    expect(result.subtotal, 279.04);
    expect(result.discount, 25.78);
    expect(result.totalAmount, 253.26);
    expect(result.paymentMethodSuggestion, 'debitCard');
  });

  test('falha fechada para total incompatível ou chave incompatível', () {
    expect(
      parser.parseDanfe(
        html: paranaNfceDanfeFixture(invalidTotal: true),
        expectedAccessKey: paranaNfceAccessKey,
      ),
      isNull,
    );
    expect(
      parser.parseDanfe(
        html: paranaNfceDanfeFixture(),
        expectedAccessKey: '0' * 44,
      ),
      isNull,
    );
  });
}
