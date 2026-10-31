import 'package:app/features/household_routines/domain/services/household_scope_id.dart';
import 'package:app/features/transactions/data/repositories/firebase_purchase_repository.dart';
import 'package:app/features/transactions/data/repositories/firestore_product_persistence_repository.dart';
import 'package:app/features/transactions/data/repositories/firestore_product_price_history_repository.dart';
import 'package:app/features/transactions/domain/purchase/commands/create_purchase_command.dart';
import 'package:app/features/transactions/domain/purchase/models/purchase_item_model.dart';
import 'package:app/features/transactions/domain/purchase/models/purchase_model.dart';
import 'package:app/features/transactions/domain/purchase/usecases/build_purchase_usecase.dart';
import 'package:app/features/transactions/presentation/controllers/purchase_controller.dart';
import 'package:app/shared/knowledge/products/product_memory.dart';
import 'package:app/shared/knowledge/products/product_price_observation.dart';
import 'package:app/shared/knowledge/products/product_repository.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:firebase_auth_mocks/firebase_auth_mocks.dart';
import 'package:flutter_test/flutter_test.dart';

PurchaseItemModel _item({double price = 10}) => PurchaseItemModel(
  id: 'item',
  purchaseId: '',
  productId: 'rice',
  name: 'Arroz',
  brand: '',
  quantity: 2,
  unit: 'un',
  unitPrice: price,
  totalPrice: price * 2,
  taxonomyId: '',
  financialCategory: 'Alimentação',
  financialSubcategory: 'Mercado',
  productCategoryId: '',
  productCategoryName: '',
  createdAt: DateTime(2026, 10, 1),
);

PurchaseModel _purchase({
  required String id,
  String? scopeId,
  double price = 10,
  int day = 1,
}) => const BuildPurchaseUseCase()(
  id: id,
  userId: 'alice',
  walletId: 'wallet',
  scopeId: scopeId,
  items: [_item(price: price)],
  merchantName: '',
  financialCategory: 'Alimentação',
  financialSubcategory: 'Mercado',
  purchaseDate: DateTime(2026, 10, day),
);

void main() {
  late FakeFirebaseFirestore firestore;
  late FirestoreProductPriceHistoryRepository history;
  late ProductRepository products;
  final solo = HouseholdScopeId.personal('alice');
  final household = HouseholdScopeId.shared(['alice', 'bob']);
  final otherHousehold = HouseholdScopeId.shared(['alice', 'charlie']);

  setUp(() {
    ProductMemory.clear();
    firestore = FakeFirebaseFirestore();
    history = FirestoreProductPriceHistoryRepository(firestore: firestore);
    products = ProductRepository(
      persistenceRepository: FirestoreProductPersistenceRepository(
        firestore: firestore,
      ),
      priceHistoryRepository: history,
    );
  });

  tearDown(ProductMemory.clear);

  test('command scope survives purchase save and price learning', () async {
    final purchases = FirebasePurchaseRepository(
      firestore: firestore,
      auth: MockFirebaseAuth(signedIn: true, mockUser: MockUser(uid: 'alice')),
    );
    final controller = PurchaseController(purchaseRepository: purchases);
    addTearDown(controller.dispose);
    controller.addPurchaseItem(_item());
    final purchase = controller.buildPurchase(
      CreatePurchaseCommand(
        id: 'saved',
        userId: 'alice',
        walletId: 'wallet',
        scopeId: household,
        purchaseDate: DateTime(2026, 10, 1),
      ),
    );

    await firestore.doc('wallets/wallet').set({
      'id': 'wallet',
      'type': 'shared',
      'memberIds': ['alice', 'bob'],
    });

    await purchases.savePurchase(purchase);
    final restored = await purchases.getPurchaseById('saved');
    expect(restored?.scopeId, household);
    expect(restored?.copyWith(merchantName: 'Mercado').scopeId, household);

    await products.learnFromPurchase(userId: 'alice', purchase: restored!);
    final observations = await history.getByProductId(
      userId: 'alice',
      productId: 'rice',
    );
    expect(observations.single.scopeId, household);
    final savedObservation = await firestore
        .doc('users/alice/products/rice/priceHistory/rice_saved')
        .get();
    expect(savedObservation.data()?['scopeId'], household);
  });

  test(
    'Solo and each household have independent metrics and evidence',
    () async {
      for (final purchase in [
        _purchase(id: 'solo', scopeId: solo, price: 10, day: 1),
        _purchase(id: 'shared-1', scopeId: household, price: 20, day: 8),
        _purchase(id: 'shared-2', scopeId: household, price: 24, day: 15),
        _purchase(id: 'other', scopeId: otherHousehold, price: 99, day: 22),
        _purchase(id: 'legacy', price: 500, day: 29),
      ]) {
        await products.learnFromPurchase(userId: 'alice', purchase: purchase);
      }

      final soloMetrics = await products.getPurchaseMetrics(
        userId: 'alice',
        productId: 'rice',
        scopeId: solo,
      );
      expect(soloMetrics.history.map((item) => item.purchaseId), ['solo']);
      expect(soloMetrics.averageUnitPrice, 10);
      expect(soloMetrics.totalSpent, 20);
      expect(soloMetrics.averagePurchaseInterval, isNull);
      expect(soloMetrics.probableRecurrence, isNull);

      final sharedMetrics = await products.getPurchaseMetrics(
        userId: 'alice',
        productId: 'rice',
        scopeId: household,
      );
      expect(sharedMetrics.history.map((item) => item.purchaseId), [
        'shared-1',
        'shared-2',
      ]);
      expect(sharedMetrics.averageUnitPrice, 22);
      expect(sharedMetrics.totalQuantity, 4);
      expect(sharedMetrics.totalSpent, 88);
      expect(sharedMetrics.percentagePriceVariation, 20);
      expect(sharedMetrics.averagePurchaseInterval, const Duration(days: 7));
      expect(sharedMetrics.probableRecurrence, isNull);

      final otherHistory = await products.getPriceHistory(
        userId: 'alice',
        productId: 'rice',
        scopeId: otherHousehold,
      );
      expect(otherHistory.map((item) => item.purchaseId), ['other']);
    },
  );

  test(
    'legacy observations are preserved but excluded from scoped queries',
    () async {
      final legacy = ProductPriceObservation(
        productId: 'rice',
        purchaseId: 'legacy',
        purchasedAt: DateTime(2026, 10, 1),
        unitPrice: 12,
        quantity: 1,
      ).toMap()..remove('scopeId');
      await firestore
          .doc('users/alice/products/rice/priceHistory/rice_legacy')
          .set(legacy);

      for (final scopeId in [solo, household, otherHousehold, '']) {
        final scopedHistory = await products.getPriceHistory(
          userId: 'alice',
          productId: 'rice',
          scopeId: scopeId,
        );
        expect(scopedHistory, isEmpty);
        final scopedMetrics = await products.getPurchaseMetrics(
          userId: 'alice',
          productId: 'rice',
          scopeId: scopeId,
        );
        expect(scopedMetrics.history, isEmpty);
        expect(scopedMetrics.lastUnitPrice, isNull);
      }
      final unscopedHistory = await products.getPriceHistory(
        userId: 'alice',
        productId: 'rice',
      );
      expect(unscopedHistory.single.purchaseId, 'legacy');
      expect(unscopedHistory.single.scopeId, isNull);
      final preserved = await firestore
          .doc('users/alice/products/rice/priceHistory/rice_legacy')
          .get();
      expect(preserved.data(), legacy);
    },
  );

  test(
    'incomplete legacy purchase keeps unknown scope and dates unknown',
    () async {
      final purchase = PurchaseModel.fromMap({
        'id': 'legacy',
        'userId': 'alice',
        'walletId': 'wallet',
        'items': [
          {'id': 'item', 'name': 'Arroz', 'quantity': 1, 'unitPrice': 10},
        ],
      });
      expect(purchase.scopeId, isNull);
      expect(purchase.merchantName, isEmpty);
      expect(purchase.items.single.productId, isNull);
      expect(purchase.items.single.productCategoryId, isEmpty);
      expect(purchase.items.single.consumptions, isEmpty);
      expect(purchase.purchaseDate.millisecondsSinceEpoch, 0);
      expect(purchase.createdAt.millisecondsSinceEpoch, 0);
      expect(purchase.updatedAt.millisecondsSinceEpoch, 0);

      await products.learnFromPurchase(userId: 'alice', purchase: purchase);
      expect(
        await products.getPriceHistory(userId: 'alice', productId: 'rice'),
        isEmpty,
      );
    },
  );
}
