import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:firebase_auth_mocks/firebase_auth_mocks.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:app/features/home/data/models/wallet_model.dart';
import 'package:app/features/transactions/data/models/transaction_model.dart';
import 'package:app/features/transactions/data/repositories/balance_settlement_repository.dart';
import 'package:app/features/transactions/data/repositories/transaction_repository.dart';
import 'package:app/features/transactions/domain/purchase/services/balance_engine.dart';
import 'package:app/features/transactions/domain/purchase/services/balance_settlement_synchronizer.dart';

void main() {
  const aline = 'aline';
  const matheus = 'matheus';

  final wallet = WalletModel(
    id: 'shared',
    name: 'Nós',
    balance: 0,
    type: WalletType.shared,
    ownerId: aline,
    memberIds: const [aline, matheus],
  );

  TransactionModel expense({
    required String id,
    String? payer,
    String? plannedPayer,
    bool settled = true,
  }) => TransactionModel(
    id: id,
    description: id,
    value: 253.26,
    type: 'expense',
    date: DateTime(2026, 8, 10),
    walletId: wallet.id,
    paidByMemberId: payer,
    plannedPayerMemberId: plannedPayer,
    purchaseFor: 'both',
    splitType: 'equal',
    memberShares: const {aline: 126.63, matheus: 126.63},
    paymentMethod: settled ? 'creditCard' : null,
    paymentSourceId: settled ? 'vr-matheus' : null,
    financialStatus: settled ? 'settled' : 'pending',
    category: 'Casa',
    subcategory: 'Outros',
  );

  Future<({FakeFirebaseFirestore firestore, BalanceSettlementSynchronizer synchronizer})>
      fixture(List<TransactionModel> transactions) async {
    final firestore = FakeFirebaseFirestore();
    final auth = MockFirebaseAuth(
      mockUser: MockUser(uid: aline),
      signedIn: true,
    );
    await firestore.collection('wallets').doc(wallet.id).set(wallet.toMap());
    for (final transaction in transactions) {
      await firestore
          .collection('wallets')
          .doc(wallet.id)
          .collection('transactions')
          .doc(transaction.id)
          .set(transaction.toMap());
    }
    return (
      firestore: firestore,
      synchronizer: BalanceSettlementSynchronizer(
        transactionRepository: TransactionRepository(
          firestore: firestore,
          auth: auth,
        ),
        settlementRepository: BalanceSettlementRepository(
          firestore: firestore,
          auth: auth,
        ),
      ),
    );
  }

  test('responsável previsto pendente não vira acerto liquidável', () async {
    final data = await fixture([
      expense(id: 'pending', plannedPayer: matheus, settled: false),
    ]);
    final result = const BalanceEngine().calculate(
      transactions: [
        // plannedPayerMemberId is intentionally not a financial payer.
        TransactionModel(
          id: 'pending',
          description: 'pending',
          value: 253.26,
          type: 'expense',
          date: DateTime(2026, 8, 10),
          walletId: 'shared',
          plannedPayerMemberId: matheus,
          purchaseFor: 'both',
          splitType: 'equal',
          memberShares: {aline: 126.63, matheus: 126.63},
          financialStatus: 'pending',
          category: 'Casa',
          subcategory: 'Outros',
        ),
      ],
      walletId: wallet.id,
    );
    expect(result.transfers, isEmpty);
    await data.synchronizer.synchronize(walletId: wallet.id, wallet: wallet);
    expect(
      (await data.firestore.collection('wallets').doc(wallet.id).collection('settlements').get()).docs,
      isEmpty,
    );
  });

  test(r'pagamento pelo Matheus gera acerto de R$ 126,63 e é idempotente', () async {
    final data = await fixture([expense(id: 'paid-by-matheus', payer: matheus)]);
    final engine = const BalanceEngine().calculate(
      transactions: [expense(id: 'paid-by-matheus', payer: matheus)],
      walletId: wallet.id,
    );
    expect(engine.transfers.single.fromMemberId, aline);
    expect(engine.transfers.single.toMemberId, matheus);
    expect(engine.transfers.single.amount, 126.63);
    await data.synchronizer.synchronize(walletId: wallet.id, wallet: wallet);
    await data.synchronizer.synchronize(walletId: wallet.id, wallet: wallet);
    final settlements = await data.firestore
        .collection('wallets')
        .doc(wallet.id)
        .collection('settlements')
        .get();
    expect(settlements.docs, hasLength(1));
    expect(settlements.docs.single.data()['amount'], 126.63);
  });

  test('pagamento pela Aline prevalece sobre responsável previsto', () async {
    final data = await fixture([
      expense(id: 'paid-by-aline', payer: aline, plannedPayer: matheus),
    ]);
    await data.synchronizer.synchronize(walletId: wallet.id, wallet: wallet);
    final settlement = (await data.firestore
            .collection('wallets')
            .doc(wallet.id)
            .collection('settlements')
            .get())
        .docs
        .single
        .data();
    expect(settlement['fromMemberId'], matheus);
    expect(settlement['toMemberId'], aline);
    expect(settlement['amount'], 126.63);
  });

  test('origem VR não cria segundo débito; acerto usa somente divisão', () async {
    final data = await fixture([
      expense(id: 'vr-paid', payer: matheus),
    ]);
    await data.synchronizer.synchronize(walletId: wallet.id, wallet: wallet);
    final settlements = await data.firestore
        .collection('wallets')
        .doc(wallet.id)
        .collection('settlements')
        .get();
    expect(settlements.docs, hasLength(1));
    expect(settlements.docs.single.data()['amount'], 126.63);
  });
}
