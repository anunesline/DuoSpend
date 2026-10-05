import 'dart:convert';

import 'package:app/features/consumption/presentation/controllers/purchase_consumption_controller.dart';
import 'package:app/features/transactions/data/repositories/firebase_purchase_repository.dart';
import 'package:app/features/transactions/domain/purchase/models/item_consumption.dart';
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
  List<Map<String, dynamic>> rawItems(Map<String, dynamic> data) =>
      (data['items'] as List)
          .map((entry) => Map<String, dynamic>.from(entry as Map))
          .toList();

  setUp(() async {
    firestore = FakeFirebaseFirestore();
    repository = FirebasePurchaseRepository(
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

  test('confirma conjunto e reabre 70/30 sem tocar no financeiro', () async {
    final transaction = consumptionTransaction();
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
