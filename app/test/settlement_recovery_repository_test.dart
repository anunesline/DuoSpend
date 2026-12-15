import 'package:app/features/transactions/data/repositories/balance_settlement_repository.dart';
import 'package:firebase_auth_mocks/firebase_auth_mocks.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('recovers a persisted legacy reconciliation through the authorized callable', () async {
    final calls = <String>[];
    final repository = BalanceSettlementRepository(
      auth: MockFirebaseAuth(mockUser: MockUser(uid: 'owner'), signedIn: true),
      recoveryCallable: (name, payload) async {
        calls.add(name);
        if (name == 'recoverSharedSettlementSource') {
          expect(payload, {'walletId': 'shared'});
          return {'status': 'pending', 'requiresLegacyReconciliation': true,
            'reconciliationId': 'shared:transaction:1'};
        }
        expect(name, 'reconcileSettlementAmendment');
        expect(payload, {'reconciliationId': 'shared:transaction:1'});
        return {'reconciliation': {'status': 'applied'}};
      },
    );
    expect(await repository.recoverPendingReconciliation('shared'), 'applied');
    expect(calls, ['recoverSharedSettlementSource', 'reconcileSettlementAmendment']);
  });

  test('does not apply a legacy reconciliation from another wallet', () async {
    final calls = <String>[];
    final repository = BalanceSettlementRepository(
      auth: MockFirebaseAuth(mockUser: MockUser(uid: 'owner'), signedIn: true),
      recoveryCallable: (name, _) async {
        calls.add(name);
        return {'status': 'pending', 'requiresLegacyReconciliation': true,
          'reconciliationId': 'other:transaction:1'};
      },
    );
    await expectLater(repository.recoverPendingReconciliation('shared'),
        throwsFormatException);
    expect(calls, ['recoverSharedSettlementSource']);
  });

  test('failed legacy reconciliation remains visibly non-final', () async {
    final repository = BalanceSettlementRepository(
      auth: MockFirebaseAuth(mockUser: MockUser(uid: 'owner'), signedIn: true),
      recoveryCallable: (name, _) async => name == 'recoverSharedSettlementSource'
          ? {'status': 'pending', 'requiresLegacyReconciliation': true,
              'reconciliationId': 'shared:transaction:1'}
          : {'reconciliation': {'status': 'failed'}},
    );
    expect(await repository.recoverPendingReconciliation('shared'), 'failed');
  });
}
