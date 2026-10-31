import 'package:app/features/receipt_scanner/application/receipt_transaction_item_mapper.dart';
import 'package:app/features/receipt_scanner/domain/models/receipt_scan_item.dart';
import 'package:app/features/transactions/domain/purchase/mappers/purchase_item_mapper.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('converte itens temporários para a estrutura real sem persistir', () {
    final result = const ReceiptTransactionItemMapper().map(
      items: const [
        ReceiptScanItem(
          description: 'Arroz',
          quantity: 2,
          unit: 'UN',
          unitPrice: 10,
          totalPrice: 20,
        ),
      ],
      category: 'Alimentação',
      subcategory: 'Mercado',
      taxonomyId: 'mercado',
      createdAt: DateTime(2026, 8, 26),
    );

    expect(result, hasLength(1));
    expect(result.single.name, 'Arroz');
    expect(result.single.quantity, 2);
    expect(result.single.totalPrice, 20);
    expect(result.single.category, 'Alimentação');
  });

  test('deriva preço unitário quando o OCR reconhece apenas o total', () {
    final result = const ReceiptTransactionItemMapper().map(
      items: const [
        ReceiptScanItem(
          description: 'Leite',
          quantity: 2,
          unit: 'UN',
          totalPrice: 15.98,
        ),
      ],
      category: 'Alimentação',
      subcategory: 'Mercado',
      taxonomyId: 'mercado',
      createdAt: DateTime(2026, 10, 30),
    );

    expect(result, hasLength(1));
    expect(result.single.unitPrice, 7.99);
    expect(result.single.totalPrice, 15.98);
  });

  test('descarta item incompleto em vez de inventar valor', () {
    final result = const ReceiptTransactionItemMapper().map(
      items: const [ReceiptScanItem(description: 'Item ilegível')],
      category: 'Alimentação',
      subcategory: 'Mercado',
      taxonomyId: 'mercado',
      createdAt: DateTime(2026, 8, 26),
    );

    expect(result, isEmpty);
  });

  test('leva identidade confirmada e preserva marca e unidade', () {
    final mapped = const ReceiptTransactionItemMapper().map(
      items: const [
        ReceiptScanItem(
          description: 'Arroz Buriti 5 kg',
          brand: 'Buriti',
          productId: 'buriti-5kg',
          quantity: 2,
          unit: 'UN',
          unitPrice: 12.5,
          totalPrice: 25,
        ),
      ],
      category: 'Alimentação',
      subcategory: 'Mercado',
      taxonomyId: 'mercado',
      createdAt: DateTime(2026, 9, 23),
    );
    expect(mapped.single.productId, 'buriti-5kg');
    expect(mapped.single.brand, 'Buriti');
    expect(mapped.single.quantity, 2);
  });

  test(
    'preserva barcode confirmado, código impresso e desconto até a edição',
    () {
      final receiptItem = const ReceiptScanItem(
        description: 'Leite Condensado',
        barcodeCandidate: '7896256604962',
        printedCode: '1322637',
        quantity: 1,
        unit: 'UN',
        unitPrice: 7.89,
        totalPrice: 7.89,
        discount: 2.98,
      );
      final transactionItem = const ReceiptTransactionItemMapper()
          .map(
            items: [receiptItem],
            category: 'Alimentação',
            subcategory: 'Mercado',
            taxonomyId: 'mercado',
            createdAt: DateTime(2026, 10, 4),
          )
          .single;
      final purchaseItem = const PurchaseItemMapper().fromTransactionItem(
        transactionItem,
      );
      final edited = const PurchaseItemMapper().toTransactionItem(
        item: purchaseItem.copyWith(barcode: '7896256604993'),
        transactionId: 'draft-transaction',
      );

      expect(transactionItem.barcode, '7896256604962');
      expect(purchaseItem.printedCode, '1322637');
      expect(purchaseItem.discount, 2.98);
      expect(edited.barcode, '7896256604993');
      expect(edited.printedCode, '1322637');
      expect(edited.discount, 2.98);
    },
  );

  test('código impresso permanece separado de barcode ausente', () {
    final item = const ReceiptTransactionItemMapper()
        .map(
          items: const [
            ReceiptScanItem(
              description: 'Produto fiscal',
              printedCode: '1000001',
              quantity: 1,
              unit: 'UN',
              unitPrice: 4.99,
              totalPrice: 4.99,
            ),
          ],
          category: 'Alimentação',
          subcategory: 'Mercado',
          taxonomyId: 'mercado',
          createdAt: DateTime(2026, 10, 4),
        )
        .single;

    expect(item.printedCode, '1000001');
    expect(item.barcode, isNull);
  });
}
