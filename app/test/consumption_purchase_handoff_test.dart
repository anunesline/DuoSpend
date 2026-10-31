import 'package:app/features/receipt_scanner/application/receipt_product_identity_resolver.dart';
import 'package:app/features/receipt_scanner/application/receipt_transaction_item_mapper.dart';
import 'package:app/features/receipt_scanner/domain/models/receipt_scan_item.dart';
import 'package:app/features/receipt_scanner/domain/models/receipt_scan_result.dart';
import 'package:app/features/receipt_scanner/domain/models/receipt_transaction_draft.dart';
import 'package:app/features/transactions/data/models/product_model.dart';
import 'package:app/features/transactions/data/repositories/firebase_purchase_repository.dart';
import 'package:app/features/transactions/domain/purchase/commands/create_purchase_command.dart';
import 'package:app/features/transactions/domain/purchase/models/purchase_item_model.dart';
import 'package:app/features/transactions/domain/purchase/models/purchase_model.dart';
import 'package:app/features/transactions/presentation/controllers/purchase_controller.dart';
import 'package:app/shared/knowledge/products/product_persistence_repository.dart';
import 'package:app/shared/knowledge/products/product_repository.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:firebase_auth_mocks/firebase_auth_mocks.dart';
import 'package:flutter_test/flutter_test.dart';

class _Products implements ProductPersistenceRepository {
  final saved = <String, ProductModel>{};

  @override
  Future<List<ProductModel>> getAll({required String userId}) async =>
      saved.values.toList();

  @override
  Future<ProductModel?> getById({
    required String userId,
    required String productId,
  }) async => saved[productId];

  @override
  Future<void> save({
    required String userId,
    required ProductModel product,
  }) async {
    saved[product.id] = product;
  }

  @override
  Future<void> delete({
    required String userId,
    required String productId,
  }) async {
    saved.remove(productId);
  }
}

ProductModel _product({String category = 'alimentos'}) => ProductModel(
  id: 'arroz',
  name: 'Arroz 5 kg',
  normalizedName: 'arroz 5 kg',
  brand: '',
  barcode: '',
  defaultUnit: 'UN',
  productCategoryId: category,
  productCategoryName: category.isEmpty ? '' : 'Alimentos',
  taxonomyId: category,
  averagePrice: 0,
  lastPrice: 0,
  lastMerchantId: '',
  favorite: false,
  createdAt: DateTime(2026, 9, 1),
  updatedAt: DateTime(2026, 9, 1),
);

PurchaseItemModel _importedItem({String? productId}) => PurchaseItemModel(
  id: 'item',
  purchaseId: '',
  productId: productId,
  name: 'Arroz 5 kg',
  brand: '',
  quantity: 2,
  unit: 'UN',
  unitPrice: 20,
  totalPrice: 40,
  taxonomyId: 'market',
  financialCategory: 'Alimentação',
  financialSubcategory: 'Mercado',
  productCategoryId: '',
  productCategoryName: '',
  createdAt: DateTime(2026, 10, 4),
);

ReceiptTransactionDraft _scanDraft({String? merchant}) =>
    ReceiptTransactionDraft.fromScanResult(
      ReceiptScanResult(
        rawText: '',
        merchant: merchant,
        date: DateTime(2026, 10, 4),
        totalAmount: 40,
        items: const [
          ReceiptScanItem(
            description: 'Arroz 5 kg',
            quantity: 2,
            unit: 'UN',
            unitPrice: 20,
            totalPrice: 40,
          ),
        ],
      ),
    );

Future<PurchaseModel> _savePurchase({
  required ReceiptTransactionDraft draft,
  String? manualMerchant,
}) async {
  final repository = FirebasePurchaseRepository(
    firestore: FakeFirebaseFirestore(),
    auth: MockFirebaseAuth(mockUser: MockUser(uid: 'user'), signedIn: true),
  );
  final controller = PurchaseController(purchaseRepository: repository);
  addTearDown(controller.dispose);
  final merchant = manualMerchant ?? draft.merchantName;
  if (merchant?.trim().isNotEmpty == true) {
    controller.setMerchant(merchantName: merchant!);
  }
  final items = const ReceiptTransactionItemMapper().map(
    items: draft.items,
    category: 'Alimentação',
    subcategory: 'Mercado',
    taxonomyId: 'market',
    createdAt: DateTime(2026, 10, 4),
  );
  for (final item in items) {
    controller.addTransactionItem(item);
  }
  final result = await controller.completePurchase(
    CreatePurchaseCommand(
      id: 'purchase',
      userId: 'user',
      walletId: 'wallet',
      scopeId: 'user:user',
      purchaseDate: draft.purchaseDate!,
    ),
  );
  expect(result, isNotNull, reason: controller.errorMessage);
  return (await repository.getPurchaseById('purchase'))!;
}

void main() {
  test(
    'estabelecimento explícito da Nova Transação chega à compra salva',
    () async {
      final purchase = await _savePurchase(
        draft: _scanDraft().copyWith(description: 'Compra da semana'),
        manualMerchant: '  Mercado informado  ',
      );
      expect(purchase.merchantName, 'Mercado informado');
      expect(purchase.scopeId, 'user:user');
      expect(purchase.items.single.totalPrice, 40);
    },
  );

  test('NFC-e preserva merchant mesmo após renomear a transação', () async {
    final draft = _scanDraft(
      merchant: 'Supermercado Mini Preco Ltda',
    ).copyWith(description: 'Compra da semana');
    expect(draft.description, 'Compra da semana');
    expect(draft.merchantName, 'Supermercado Mini Preco Ltda');
    final purchase = await _savePurchase(draft: draft);
    expect(purchase.merchantName, 'Supermercado Mini Preco Ltda');
  });

  test('merchant ausente não é inferido a partir do título', () async {
    final draft = _scanDraft().copyWith(description: 'Compra no mercado');
    expect(draft.merchantName, isNull);
    final purchase = await _savePurchase(draft: draft);
    expect(purchase.merchantName, isEmpty);
    expect(purchase.merchantId, isNull);
  });

  test('merchant vazio ou removido permanece ausente', () {
    expect(_scanDraft(merchant: '  ').merchantName, isNull);
    expect(
      _scanDraft(
        merchant: 'Mercado',
      ).copyWith(clearMerchantName: true).merchantName,
      isNull,
    );
  });

  group('categoria real no handoff dos itens fiscais', () {
    late _Products storage;
    late ProductRepository products;
    late ReceiptProductIdentityResolver resolver;

    setUp(() {
      storage = _Products();
      products = ProductRepository(persistenceRepository: storage)
        ..clearMemory();
      resolver = ReceiptProductIdentityResolver(products);
    });
    tearDown(() => products.clearMemory());

    for (final selected in [false, true]) {
      test(
        'reutiliza categoria do produto ${selected ? 'selecionado' : 'resolvido'}',
        () async {
          storage.saved['arroz'] = _product();
          await products.initialize(userId: 'user');
          final imported = _importedItem(productId: selected ? 'arroz' : null);
          final resolved = await resolver.resolvePurchaseItem(
            userId: 'user',
            item: imported,
          );
          expect(resolved.productId, 'arroz');
          expect(resolved.productCategoryId, 'alimentos');
          expect(resolved.productCategoryName, 'Alimentos');
          expect(storage.saved['arroz']!.productCategoryId, 'alimentos');
          expect(resolved.totalPrice, imported.totalPrice);
          expect(resolved.quantity, imported.quantity);
          expect(resolved.financialCategory, imported.financialCategory);
          expect(resolved.taxonomyId, imported.taxonomyId);
        },
      );
    }

    test('produto novo continua sem categoria quando desconhecida', () async {
      final resolved = await resolver.resolvePurchaseItem(
        userId: 'user',
        item: _importedItem(),
      );
      expect(resolved.productId, isNotEmpty);
      expect(resolved.productCategoryId, isEmpty);
      expect(resolved.productCategoryName, isEmpty);
      expect(storage.saved.values.single.productCategoryId, isEmpty);
    });

    test('catálogo sem categoria não apaga categoria válida do item', () async {
      storage.saved['arroz'] = _product(category: '');
      await products.initialize(userId: 'user');
      final resolved = await resolver.resolvePurchaseItem(
        userId: 'user',
        item: _importedItem(
          productId: 'arroz',
        ).copyWith(productCategoryId: 'graos', productCategoryName: 'Grãos'),
      );
      expect(resolved.productCategoryId, 'graos');
      expect(resolved.productCategoryName, 'Grãos');
    });
  });
}
