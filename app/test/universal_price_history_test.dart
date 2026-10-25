import 'package:flutter_test/flutter_test.dart';

import 'package:app/features/transactions/data/models/product_model.dart';
import 'package:app/features/transactions/data/models/transaction_item_model.dart';
import 'package:app/features/transactions/domain/purchase/mappers/purchase_item_mapper.dart';
import 'package:app/features/transactions/domain/purchase/models/purchase_model.dart';
import 'package:app/shared/knowledge/products/product_memory.dart';
import 'package:app/shared/knowledge/products/product_persistence_repository.dart';
import 'package:app/shared/knowledge/products/product_price_history_repository.dart';
import 'package:app/shared/knowledge/products/product_price_observation.dart';
import 'package:app/shared/knowledge/products/product_repository.dart';

class _Products implements ProductPersistenceRepository {
  final values = <String, ProductModel>{};
  @override Future<void> delete({required String userId, required String productId}) async => values.remove(productId);
  @override Future<List<ProductModel>> getAll({required String userId}) async => values.values.toList();
  @override Future<ProductModel?> getById({required String userId, required String productId}) async => values[productId];
  @override Future<void> save({required String userId, required ProductModel product}) async { values[product.id] = product; }
}

class _History implements ProductPriceHistoryRepository {
  final values = <String, ProductPriceObservation>{};
  @override Future<List<ProductPriceObservation>> getByProductId({required String userId, required String productId}) async => values.values.where((value) => value.productId == productId).toList();
  @override Future<void> saveObservation({required String userId, required ProductPriceObservation observation}) async { values[observation.id] = observation; }
}

TransactionItemModel _transactionItem({
  String variantId = 'moca-395g',
  String brand = 'Moça',
  double unitPrice = 7.99,
}) => TransactionItemModel(
  id: 'item', transactionId: 'purchase', productId: null,
  canonicalProductId: 'condensed-milk', variantId: variantId,
  name: 'Leite condensado', brand: brand, quantity: 1, unit: 'un',
  unitPrice: unitPrice, totalPrice: unitPrice, taxonomyId: 'dairy',
  category: 'Alimentação', subcategory: 'Mercado', productCategoryId: 'dairy',
  productCategoryName: 'Laticínios', createdAt: DateTime(2026, 10, 1),
);

void main() {
  setUp(ProductMemory.clear);

  test('identidade universal sobrevive TransactionItem para PurchaseItem e Firestore map', () {
    final mapper = PurchaseItemMapper();
    final purchaseItem = mapper.fromTransactionItem(_transactionItem());
    final restored = mapper.toTransactionItem(
      item: purchaseItem,
      transactionId: 'purchase',
    );
    expect(purchaseItem.canonicalProductId, 'condensed-milk');
    expect(purchaseItem.variantId, 'moca-395g');
    expect(restored.canonicalProductId, 'condensed-milk');
    expect(restored.variantId, 'moca-395g');
    expect(purchaseItem.toMap()['variantId'], 'moca-395g');
  });

  test('variante universal sem productId privado cria associação e observação idempotente', () async {
    final products = _Products();
    final history = _History();
    final repository = ProductRepository(
      persistenceRepository: products,
      priceHistoryRepository: history,
    );
    final item = PurchaseItemMapper().fromTransactionItem(_transactionItem());
    final purchase = PurchaseModel(
      id: 'purchase', userId: 'u', walletId: 'wallet', scopeId: 'personal:u',
      merchantId: 'market', merchantName: 'Mercado', financialCategory: 'Alimentação',
      financialSubcategory: 'Mercado', items: [item], subtotal: 7.99, discount: 0,
      total: 7.99, purchaseDate: DateTime(2026, 10, 1),
      createdAt: DateTime(2026, 10, 1), updatedAt: DateTime(2026, 10, 1),
    );

    await repository.learnFromPurchase(userId: 'u', purchase: purchase);
    await repository.learnFromPurchase(userId: 'u', purchase: purchase);

    expect(products.values, hasLength(1));
    expect(history.values, hasLength(1));
    final observation = history.values.values.single;
    expect(observation.canonicalProductId, 'condensed-milk');
    expect(observation.variantId, 'moca-395g');
    final aggregate = await repository.getUniversalPriceHistory(
      userId: 'u', canonicalProductId: 'condensed-milk',
      filter: const UniversalPriceHistoryFilter(variantId: 'moca-395g', scopeId: 'personal:u'),
    );
    expect(aggregate, [observation]);
  });

  test('agregação canônica reúne variantes sem misturar filtro de variante', () async {
    final products = _Products();
    final history = _History();
    final repository = ProductRepository(
      persistenceRepository: products,
      priceHistoryRepository: history,
    );
    Future<void> learn(TransactionItemModel transactionItem, String purchaseId) {
      final item = PurchaseItemMapper().fromTransactionItem(transactionItem);
      return repository.learnFromPurchase(
        userId: 'u',
        purchase: PurchaseModel(
          id: purchaseId, userId: 'u', walletId: 'wallet', scopeId: 'personal:u',
          merchantId: 'market', merchantName: 'Mercado', financialCategory: 'Alimentação',
          financialSubcategory: 'Mercado', items: [item], subtotal: item.totalPrice,
          discount: 0, total: item.totalPrice, purchaseDate: DateTime(2026, 10, 1),
          createdAt: DateTime(2026, 10, 1), updatedAt: DateTime(2026, 10, 1),
        ),
      );
    }

    await learn(_transactionItem(), 'moca');
    await learn(_transactionItem(variantId: 'italac-395g', brand: 'Italac', unitPrice: 6.49), 'italac');

    final all = await repository.getUniversalPriceHistory(
      userId: 'u', canonicalProductId: 'condensed-milk',
    );
    final italac = await repository.getUniversalPriceHistory(
      userId: 'u', canonicalProductId: 'condensed-milk',
      filter: const UniversalPriceHistoryFilter(variantId: 'italac-395g', brand: 'Italac', merchantId: 'market'),
    );
    expect(all, hasLength(2));
    expect(italac.single.unitPrice, 6.49);
  });
}
