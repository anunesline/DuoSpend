import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:firebase_auth_mocks/firebase_auth_mocks.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:app/features/transactions/data/models/transaction_model.dart';
import 'package:app/features/transactions/data/repositories/transaction_repository.dart';

void main() {
  const userId = 'creator-user';

  MockFirebaseAuth auth() =>
      MockFirebaseAuth(mockUser: MockUser(uid: userId), signedIn: true);

  TransactionModel transaction({
    required String id,
    String? createdByUserId,
  }) {
    return TransactionModel(
      id: id,
      description: 'Conta de teste',
      value: 25,
      type: 'expense',
      date: DateTime(2026, 10, 1),
      walletId: 'principal',
      createdByUserId: createdByUserId,
      category: 'Casa',
      subcategory: 'Contas',
      financialStatus: 'pending',
    );
  }
  test('single and batch creation send authorship to the backend', () async {
    final firestore = FakeFirebaseFirestore();
    final calls = <Map<String, dynamic>>[];
    final repository = TransactionRepository(
      firestore: firestore,
      auth: auth(),
      financialCallable: (name, payload) async {
        expect(name, 'createUnpostedTransactions');
        calls.add(payload);
        return {'count': (payload['transactions'] as List).length};
      },
    );
    await repository.addTransaction(transaction(id: 'tx-single'));
    await repository.addTransactions([
      transaction(id: 'tx-explicit', createdByUserId: userId),
      transaction(id: 'tx-missing'),
    ]);
    expect(calls, hasLength(2));
    for (final call in calls) {
      expect(call['sharedWalletId'], isNull);
      for (final row in call['transactions'] as List) {
        expect(row['createdByUserId'], userId);
      }
    }
    expect(
      (await firestore.collection('users').doc(userId).collection('transactions').get()).docs,
      isEmpty,
    );
  });
}
