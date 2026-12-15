import 'package:app/features/transactions/domain/services/pending_settlement_creation_store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  const command = PendingSettlementCreation(uid: 'owner', walletId: 'shared',
    sourceKind: 'financial-creation', sourceKey: 'transaction-1', commands: [
      {'name': 'createFinancialTransactions', 'payload': {
        'transactionWalletId': 'shared', 'financialWalletId': 'principal',
        'transactions': [{'id': 'transaction-1', 'value': 12.34}],
      }},
    ]);

  test('stores exact payload before call and recovers through a new store instance', () async {
    const first = PendingSettlementCreationStore();
    await first.stage(command);
    final second = const PendingSettlementCreationStore();
    final persisted = await second.load('owner', 'shared');
    expect(persisted?.toMap(), command.toMap());
    final sent = <String>[];
    final status = await second.recover(persisted!, currentUid: () => 'owner',
      callable: (name, payload) async {
        sent.add(name);
        if (name == 'createFinancialTransactions') {
          expect(payload, command.commands.single['payload']);
          return {'idempotent': true, 'reconciliationStatus': 'pending'};
        }
        expect(payload, {'walletId': 'shared', 'sourceKind': 'financial-creation',
          'sourceKey': 'transaction-1'});
        return {'status': 'applied', 'idempotent': true};
      });
    expect(status, 'applied');
    expect(sent, ['createFinancialTransactions', 'reconcileSharedSettlementSource']);
    expect(await second.load('owner', 'shared'), isNull);
  });

  test('response loss preserves payload and a divergent new action is blocked', () async {
    const store = PendingSettlementCreationStore();
    await store.stage(command);
    final persisted = (await store.load('owner', 'shared'))!;
    await expectLater(store.recover(persisted, currentUid: () => 'owner',
      callable: (_, _) => throw StateError('Resposta perdida')), throwsStateError);
    expect((await store.load('owner', 'shared'))?.toMap(), command.toMap());
    await expectLater(store.stage(PendingSettlementCreation(uid: 'owner',
      walletId: 'shared', sourceKind: 'financial-creation',
      sourceKey: 'transaction-2', commands: command.commands)), throwsStateError);
    expect((await store.load('owner', 'shared'))?.toMap(), command.toMap());
  });

  test('UID and wallet isolate the command and session switch blocks replay', () async {
    const store = PendingSettlementCreationStore();
    await store.stage(command);
    expect(await store.load('other', 'shared'), isNull);
    expect(await store.load('owner', 'other-wallet'), isNull);
    await expectLater(store.recover(command, currentUid: () => 'other',
      callable: (_, _) => throw StateError('Não deve chamar backend')),
      throwsStateError);
    expect((await store.load('owner', 'shared'))?.toMap(), command.toMap());
  });

  test('credit purchase awaiting acceptance confirms replay without premature settlement', () async {
    const store = PendingSettlementCreationStore();
    const purchase = PendingSettlementCreation(uid: 'owner', walletId: 'shared',
      sourceKind: 'credit-card-purchase', sourceKey: 'card:transaction',
      commands: [
        {'name': 'registerCreditCardPurchase', 'payload': {
          'cardId': 'card', 'transactionWalletId': 'shared',
          'transaction': {'id': 'transaction', 'value': 12.34},
        }},
      ]);
    await store.stage(purchase);
    final calls = <String>[];
    final status = await store.recover(purchase, currentUid: () => 'owner',
      callable: (name, payload) async {
        calls.add(name);
        expect(payload, purchase.commands.single['payload']);
        return {'idempotent': true, 'reconciliationStatus': 'notRequired'};
      });
    expect(status, 'notRequired');
    expect(calls, ['registerCreditCardPurchase']);
    expect(await store.load('owner', 'shared'), isNull);
  });

  test('credit purchase with unresolved reconciliation retains its command', () async {
    const store = PendingSettlementCreationStore();
    const purchase = PendingSettlementCreation(uid: 'owner', walletId: 'shared',
      sourceKind: 'credit-card-purchase', sourceKey: 'card:transaction',
      commands: [
        {'name': 'registerCreditCardPurchase', 'payload': {
          'cardId': 'card', 'transactionWalletId': 'shared',
          'transaction': {'id': 'transaction', 'value': 12.34},
        }},
      ]);
    await store.stage(purchase);
    final status = await store.recover(purchase, currentUid: () => 'owner',
      callable: (name, _) async => name == 'registerCreditCardPurchase'
        ? {'idempotent': true, 'reconciliationStatus': 'pending'}
        : {'status': 'pending'});
    expect(status, 'pending');
    expect((await store.load('owner', 'shared'))?.toMap(), purchase.toMap());
  });
}
