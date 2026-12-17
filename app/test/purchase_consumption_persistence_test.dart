import 'dart:convert';

import 'package:app/features/consumption/presentation/controllers/purchase_consumption_controller.dart';
import 'package:app/features/transactions/data/repositories/firebase_purchase_repository.dart';
import 'fixtures/fake_purchase_repository.dart';
import 'package:app/features/transactions/data/models/transaction_model.dart';
import 'package:app/features/transactions/domain/purchase/models/item_consumption.dart';
import 'package:app/features/transactions/domain/purchase/models/purchase_item_metadata_update.dart';
import 'package:app/features/transactions/data/models/transaction_item_model.dart';
import 'package:app/features/transactions/domain/purchase/models/purchase_model.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:firebase_auth_mocks/firebase_auth_mocks.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fixtures/purchase_consumption_fixture.dart';

void main() {
  late FakeFirebaseFirestore firestore;
  late FirebasePurchaseRepository repository;
  late PurchaseModel original;

  Future<Map<String, dynamic>> rawPurchase() async =>
      (await firestore.doc('wallets/shared-wallet/purchases/purchase').get())
          .data()!;
  Future<Map<String, dynamic>> rawTransaction() async =>
      (await firestore.doc('wallets/shared-wallet/transactions/purchase').get())
          .data()!;
  List<Map<String, dynamic>> rawItems(Map<String, dynamic> data) =>
      (data['items'] as List)
          .map((entry) => Map<String, dynamic>.from(entry as Map))
          .toList();

  TransactionModel transactionWithItems() => consumptionTransaction().copyWith(
    items: [
      for (final item in original.items)
        TransactionItemModel(
          id: item.id,
          transactionId: 'purchase',
          productId: item.productId,
          merchantId: item.merchantId,
          name: item.name,
          brand: item.brand,
          quantity: item.quantity,
          unit: item.unit,
          unitPrice: item.unitPrice,
          totalPrice: item.totalPrice,
          barcode: item.barcode,
          printedCode: item.printedCode,
          discount: item.discount,
          taxonomyId: item.taxonomyId,
          category: item.financialCategory,
          subcategory: item.financialSubcategory,
          productCategoryId: item.productCategoryId,
          productCategoryName: item.productCategoryName,
          consumptions: item.consumptions,
          createdAt: item.createdAt,
        ),
    ],
  );

  setUp(() async {
    firestore = FakeFirebaseFirestore();
    repository = fakePurchaseRepository(
      firestore: firestore,
      auth: MockFirebaseAuth(
        mockUser: MockUser(uid: 'member-a'),
        signedIn: true,
      ),
    );
    original = consumptionPurchase();
    await firestore
        .doc('wallets/shared-wallet')
        .set(consumptionWallet().toMap());
    await repository.savePurchase(original);
  });

  test('alterar rascunho não grava antes da confirmação', () async {
    final before = firestore.dump();
    final draft = PurchaseConsumptionController(
      purchase: original,
      scopeId: consumptionScope,
      memberIds: const ['member-a', 'member-b'],
    );
    draft.selectMember('item-0', 'member-b');
    draft.selectBoth('item-1');
    expect(draft.hasChanges, isTrue);
    expect(firestore.dump(), before);
    expect(
      (await repository.getPurchaseById('purchase'))!.items.first.consumptions,
      isEmpty,
    );
  });

  test(
    'corrige metadados em Purchase e Transaction sem tocar no financeiro',
    () async {
      final transaction = transactionWithItems();
      await firestore
          .doc('wallets/shared-wallet/transactions/purchase')
          .set(transaction.toMap());
      await firestore.doc('budgets/budget').set({'amount': 500, 'spent': 35});
      final beforeWallet = await firestore.doc('wallets/shared-wallet').get();

      final updated = await repository.updateItemMetadata(
        original: original,
        transaction: transaction,
        scopeId: consumptionScope,
        updates: const [
          PurchaseItemMetadataUpdate(
            itemId: 'item-0',
            name: 'Café torrado',
            brand: 'Orbit Foods',
            barcode: '7890000000001',
          ),
        ],
      );

      expect(updated.items.first.name, 'Café torrado');
      expect(
        updated.items.first.consumptions,
        original.items.first.consumptions,
      );
      final purchaseItem = rawItems(await rawPurchase()).first;
      final transactionItem = rawItems(await rawTransaction()).first;
      for (final item in [purchaseItem, transactionItem]) {
        expect(item['name'], 'Café torrado');
        expect(item['brand'], 'Orbit Foods');
        expect(item['barcode'], '7890000000001');
        expect(item['quantity'], original.items.first.quantity);
        expect(item['unitPrice'], original.items.first.unitPrice);
        expect(item['totalPrice'], original.items.first.totalPrice);
        expect(
          item['consumptions'],
          original.items.first.toMap()['consumptions'],
        );
      }
      expect(
        (await firestore.doc('wallets/shared-wallet').get()).data(),
        beforeWallet.data(),
      );
      expect((await firestore.doc('budgets/budget').get()).data(), {
        'amount': 500,
        'spent': 35,
      });
    },
  );

  test(
    'salva classificação e consumo junto aos metadados sem tocar em valores',
    () async {
      final transaction = transactionWithItems();
      await firestore
          .doc('wallets/shared-wallet/transactions/purchase')
          .set(transaction.toMap());
      final beforeWallet = await firestore.doc('wallets/shared-wallet').get();

      final updated = await repository.updateItemMetadata(
        original: original,
        transaction: transaction,
        scopeId: consumptionScope,
        updates: const [
          PurchaseItemMetadataUpdate(
            itemId: 'item-0',
            name: 'Produto 0',
            brand: 'Marca',
            financialCategory: 'Alimentação',
            financialSubcategory: 'Mercado',
            productCategoryId: 'drinks',
            productCategoryName: 'Bebidas',
            taxonomyId: 'drinks',
            consumptions: consumptionSeventyThirty,
          ),
        ],
      );

      expect(updated.items.first.productCategoryName, 'Bebidas');
      expect(
        updated.items.first.consumptions
            .map((entry) => entry.toMap())
            .toList(),
        consumptionSeventyThirty.map((entry) => entry.toMap()).toList(),
      );
      final purchaseItem = rawItems(await rawPurchase()).first;
      final transactionItem = rawItems(await rawTransaction()).first;
      expect(purchaseItem['productCategoryName'], 'Bebidas');
      expect(purchaseItem['consumptions'], isNotEmpty);
      expect(transactionItem['category'], 'Alimentação');
      expect(transactionItem['subcategory'], 'Mercado');
      expect(transactionItem['productCategoryName'], 'Bebidas');
      expect(
        transactionItem['consumptions'],
        consumptionSeventyThirty.map((entry) => entry.toMap()).toList(),
      );
      expect(
        (await firestore.doc('wallets/shared-wallet').get()).data(),
        beforeWallet.data(),
      );
    },
  );

  test('conflito no item rejeita a correção sem escrita parcial', () async {
    final transaction = transactionWithItems();
    await firestore
        .doc('wallets/shared-wallet/transactions/purchase')
        .set(transaction.toMap());
    final purchase = await rawPurchase();
    final items = rawItems(purchase);
    items.first['name'] = 'Alterado por outra sessão';
    await firestore.doc('wallets/shared-wallet/purchases/purchase').update({
      'items': items,
    });
    final before = firestore.dump();

    await expectLater(
      repository.updateItemMetadata(
        original: original,
        transaction: transaction,
        scopeId: consumptionScope,
        updates: const [
          PurchaseItemMetadataUpdate(
            itemId: 'item-0',
            name: 'Nome local',
            brand: 'Marca local',
          ),
        ],
      ),
      throwsStateError,
    );

    expect(firestore.dump(), before);
  });

  test('correção cadastral efetivada não toca ledger ou saldo', () async {
    final transaction = transactionWithItems().copyWith(
      financialStatus: 'settled',
      financialSettledAt: consumptionDate,
      paymentSourceId: 'shared-wallet',
      paidByMemberId: 'member-a',
    );
    await firestore
        .doc('wallets/shared-wallet/transactions/purchase')
        .set(transaction.toMap());
    await firestore.doc('financialOperations/item-edit').set({
      'transactionId': 'purchase',
      'amount': 35,
      'type': 'expense',
    });
    final beforeWallet = await firestore.doc('wallets/shared-wallet').get();
    final beforeOperation = await firestore
        .doc('financialOperations/item-edit')
        .get();

    await repository.updateItemMetadata(
      original: original,
      transaction: transaction,
      scopeId: consumptionScope,
      updates: const [
        PurchaseItemMetadataUpdate(
          itemId: 'item-1',
          name: 'Produto corrigido',
          brand: 'Marca corrigida',
        ),
      ],
    );

    expect(
      rawItems(await rawPurchase())[1]['totalPrice'],
      original.items[1].totalPrice,
    );
    expect(
      (await firestore.doc('wallets/shared-wallet').get()).data(),
      beforeWallet.data(),
    );
    expect(
      (await firestore.doc('financialOperations/item-edit').get()).data(),
      beforeOperation.data(),
    );
  });

  test('correção Solo usa somente as projeções pessoais do titular', () async {
    final solo = consumptionPurchase(id: 'solo', scopeId: 'user:member-a');
    await repository.savePurchase(solo);
    final transaction = transactionWithItems().copyWith(id: 'solo');
    await firestore
        .doc('users/member-a/transactions/solo')
        .set(transaction.toMap());

    await repository.updateItemMetadata(
      original: solo,
      transaction: transaction,
      scopeId: 'user:member-a',
      updates: const [
        PurchaseItemMetadataUpdate(
          itemId: 'item-0',
          name: 'Item Solo corrigido',
          brand: 'Marca Solo',
        ),
      ],
    );

    final personal =
        (await firestore.doc('users/member-a/purchases/solo').get()).data()!;
    expect(rawItems(personal).first['name'], 'Item Solo corrigido');
    expect(
      rawItems(
        (await firestore.doc('users/member-a/transactions/solo').get()).data()!,
      ).first['name'],
      'Item Solo corrigido',
    );
  });

  test('membro sem acesso Nós não altera os itens', () async {
    final transaction = transactionWithItems();
    await firestore
        .doc('wallets/shared-wallet/transactions/purchase')
        .set(transaction.toMap());
    final intruder = fakePurchaseRepository(
      firestore: firestore,
      auth: MockFirebaseAuth(
        mockUser: MockUser(uid: 'intruder'),
        signedIn: true,
      ),
    );
    final before = firestore.dump();

    await expectLater(
      intruder.updateItemMetadata(
        original: original,
        transaction: transaction,
        scopeId: consumptionScope,
        updates: const [
          PurchaseItemMetadataUpdate(
            itemId: 'item-0',
            name: 'Tentativa indevida',
            brand: '',
          ),
        ],
      ),
      throwsStateError,
    );

    expect(firestore.dump(), before);
  });

  test('fallback de contexto não recria Purchase ausente', () async {
    final transaction = transactionWithItems();
    await firestore
        .doc('wallets/shared-wallet/transactions/purchase')
        .set(transaction.toMap());
    await firestore.doc('wallets/shared-wallet/purchases/purchase').delete();

    await expectLater(
      repository.updateItemMetadata(
        original: original,
        transaction: transaction,
        scopeId: consumptionScope,
        updates: const [
          PurchaseItemMetadataUpdate(
            itemId: 'item-0',
            name: 'Não recriar',
            brand: '',
          ),
        ],
      ),
      throwsStateError,
    );

    expect(
      await firestore.doc('wallets/shared-wallet/purchases/purchase').get(),
      isNotNull,
    );
    expect(
      (await firestore.doc('wallets/shared-wallet/purchases/purchase').get())
          .exists,
      isFalse,
    );
  });

  test('confirma conjunto e reabre 70/30 sem tocar no financeiro', () async {
    final transaction = transactionWithItems();
    await firestore
        .doc('wallets/shared-wallet/transactions/purchase')
        .set(transaction.toMap());
    await firestore
        .doc('users/member-a/transactions/purchase')
        .set(transaction.toMap());
    await firestore
        .doc('wallets/shared-wallet')
        .set(consumptionWallet().toMap());
    await firestore.doc('budgets/budget').set({'amount': 500, 'spent': 35});
    final before = jsonDecode(firestore.dump()) as Map<String, dynamic>;
    final updated = await repository.updateItemConsumptions(
      original: original,
      scopeId: consumptionScope,
      assignments: {
        'item-0': consumptionSeventyThirty,
        'item-1': const [
          ItemConsumption(consumerId: 'member-b', percentage: 1),
        ],
      },
    );
    final reopened = (await repository.getPurchaseById('purchase'))!;
    expect(reopened.toMap(), updated.toMap());
    expect(
      reopened.items.first.consumptions.map((entry) => entry.toMap()).toList(),
      consumptionSeventyThirty.map((entry) => entry.toMap()).toList(),
    );
    final expected = original.toMap();
    final expectedItems = rawItems(expected);
    expectedItems[0]['consumptions'] = consumptionSeventyThirty
        .map((entry) => entry.toMap())
        .toList();
    expectedItems[1]['consumptions'] = [
      const ItemConsumption(consumerId: 'member-b', percentage: 1).toMap(),
    ];
    expected['items'] = expectedItems;
    expect(await rawPurchase(), expected);
    for (final path in [
      'wallets/shared-wallet/transactions/purchase',
      'users/member-a/transactions/purchase',
    ]) {
      expect((await firestore.doc(path).get()).data(), transaction.toMap());
    }
    expect(
      (await firestore.doc('wallets/shared-wallet').get()).data(),
      consumptionWallet().toMap(),
    );
    expect((await firestore.doc('budgets/budget').get()).data(), {
      'amount': 500,
      'spent': 35,
    });
    final after = jsonDecode(firestore.dump()) as Map<String, dynamic>;
    expect(after.keys.toSet(), before.keys.toSet());
    expect(reopened.total, 35);
    expect(reopened.discount, 5);
    expect(reopened.walletId, 'shared-wallet');
  });

  test(
    'conflito em item alterado rejeita todo o conjunto atomicamente',
    () async {
      final data = await rawPurchase();
      final items = rawItems(data);
      items[1]['quantity'] = 3;
      await firestore.doc('wallets/shared-wallet/purchases/purchase').update({
        'items': items,
      });
      final before = firestore.dump();
      await expectLater(
        repository.updateItemConsumptions(
          original: original,
          scopeId: consumptionScope,
          assignments: {
            'item-0': consumptionSeventyThirty,
            'item-1': consumptionSeventyThirty,
          },
        ),
        throwsStateError,
      );
      expect(firestore.dump(), before);
    },
  );

  test('alteração simultânea em outro item é preservada', () async {
    final data = await rawPurchase();
    final items = rawItems(data);
    items[1]['name'] = 'Nome atualizado em outra sessão';
    items[1]['futureField'] = 'preservar';
    items[0]['futureField'] = {'nested': true};
    await firestore.doc('wallets/shared-wallet/purchases/purchase').update({
      'items': items,
    });
    await repository.updateItemConsumptions(
      original: original,
      scopeId: consumptionScope,
      assignments: {'item-0': consumptionSeventyThirty},
    );
    final saved = rawItems(await rawPurchase());
    expect(saved[1], items[1]);
    expect(saved[0]['futureField'], {'nested': true});
  });

  test('consumidor fora do contexto é rejeitado sem gravação', () async {
    final before = firestore.dump();
    await expectLater(
      repository.updateItemConsumptions(
        original: original,
        scopeId: consumptionScope,
        assignments: {
          'item-0': const [
            ItemConsumption(consumerId: 'intruder', percentage: 1),
          ],
        },
      ),
      throwsArgumentError,
    );
    expect(firestore.dump(), before);
  });

  test(
    'escopo ou proprietário incompatível é rejeitado sem gravação',
    () async {
      final before = firestore.dump();
      await expectLater(
        repository.updateItemConsumptions(
          original: original,
          scopeId: 'household:member-a|other-partner',
          assignments: {
            'item-0': const [
              ItemConsumption(consumerId: 'member-a', percentage: 1),
            ],
          },
        ),
        throwsStateError,
      );
      expect(firestore.dump(), before);
    },
  );

  test('compra removida não é recriada ao confirmar', () async {
    await firestore.doc('wallets/shared-wallet/purchases/purchase').delete();
    final before = firestore.dump();
    await expectLater(
      repository.updateItemConsumptions(
        original: original,
        scopeId: consumptionScope,
        assignments: {'item-0': consumptionSeventyThirty},
      ),
      throwsStateError,
    );
    expect(firestore.dump(), before);
    expect(await repository.getPurchaseById('purchase'), isNull);
  });

  test('compra antiga incompleta salva sem inventar campos ausentes', () async {
    final legacy = <String, dynamic>{
      'id': 'purchase',
      'walletId': 'shared-wallet',
      'items': [
        {
          'id': 'item-0',
          'name': 'Item antigo',
          'quantity': 2,
          'totalPrice': 20,
        },
      ],
      'total': 20,
    };
    await firestore.doc('users/member-a/purchases/purchase').set(legacy);
    final opened = (await repository.getPurchaseById('purchase'))!;
    expect(opened.id, 'purchase');
    expect(opened.scopeId, isNull);
    expect(opened.items.single.name, 'Item antigo');
    final reopened = (await repository.getPurchaseById('purchase'))!;
    expect(reopened.scopeId, isNull);
    expect(reopened.merchantName, isEmpty);
    expect(reopened.items.single.productId, isNull);
  });
}
