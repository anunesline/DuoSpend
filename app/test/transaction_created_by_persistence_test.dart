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

  test(
    'persists the authenticated creator and reloads it from Firestore',
    () async {
    final firestore = FakeFirebaseFirestore();
    final repository = TransactionRepository(firestore: firestore, auth: auth());

    await repository.addTransaction(transaction(id: 'tx-single'));

    final reloaded = await TransactionRepository(
      firestore: firestore,
      auth: auth(),
    ).getTransactions();

    expect(reloaded, hasLength(1));
    expect(reloaded.single.id, 'tx-single');
      expect(reloaded.single.createdByUserId, userId);
    },
  );

  test(
    'batch creation preserves an explicit creator and fills missing creators',
    () async {
    final firestore = FakeFirebaseFirestore();
    final repository = TransactionRepository(firestore: firestore, auth: auth());

    await repository.addTransactions([
      transaction(id: 'tx-explicit', createdByUserId: 'original-author'),
      transaction(id: 'tx-missing'),
    ]);

    final reloaded = await TransactionRepository(
      firestore: firestore,
      auth: auth(),
    ).getTransactions();
    final byId = {for (final item in reloaded) item.id: item};

      expect(byId['tx-explicit']?.createdByUserId, 'original-author');
      expect(byId['tx-missing']?.createdByUserId, userId);
    },
  );
}
