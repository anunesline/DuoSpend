import 'package:app/features/home/data/models/credit_card_model.dart';
import 'package:app/features/home/data/models/wallet_model.dart';
import 'package:app/features/home/data/repositories/credit_card_repository.dart';
import 'package:app/features/home/data/repositories/wallet_repository.dart';
import 'package:app/features/transactions/data/models/transaction_model.dart';
import 'package:app/features/transactions/data/repositories/transaction_repository.dart';
import 'package:app/features/transactions/domain/calendar/financial_calendar_entry.dart';
import 'package:app/features/transactions/presentation/controllers/financial_calendar_controller.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:firebase_auth_mocks/firebase_auth_mocks.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
    'Matheus paga compra Nós com VR compartilhado exatamente uma vez',
    () async {
      final firestore = FakeFirebaseFirestore();
      final auth = MockFirebaseAuth(
        mockUser: MockUser(uid: 'matheus'),
        signedIn: true,
      );
      final sharedWallet = WalletModel(
        id: 'nos',
        name: 'Nós',
        balance: 0,
        type: WalletType.shared,
        ownerId: 'aline',
        memberIds: const ['aline', 'matheus'],
      );
      final card = CreditCardModel(
        id: 'vr-matheus',
        ownerMemberId: 'matheus',
        name: 'VR Matheus',
        modality: CardModality.balance,
        balanceAmount: 500,
        sharedWithHousehold: true,
      );
      final purchase = TransactionModel(
        id: 'mercado-25326',
        description: 'Mercado',
        value: 253.26,
        type: 'expense',
        date: DateTime.now(),
        walletId: sharedWallet.id,
        paidByMemberId: 'matheus',
        purchaseFor: 'both',
        splitType: 'equal',
        memberShares: const {'aline': 126.63, 'matheus': 126.63},
        paymentMethod: 'creditCard',
        paymentSourceId: card.id,
        financialStatus: 'pending',
        category: 'Alimentação',
        subcategory: 'Mercado',
      );
      await firestore
          .collection('wallets')
          .doc(sharedWallet.id)
          .set(sharedWallet.toMap());
      await firestore.collection('creditCards').doc(card.id).set(card.toMap());
      await firestore
          .collection('wallets')
          .doc(sharedWallet.id)
          .collection('transactions')
          .doc(purchase.id)
          .set(purchase.toMap());
      final cardRepository = CreditCardRepository(
        firestore: firestore,
        auth: auth,
        callable: (name, data) async {
          if (name == 'listV1Cards') {
            expect(data, {'walletId': sharedWallet.id});
            final summary = card.toMap()
              ..remove('balanceAmount')
              ..remove('creditLimit')
              ..remove('usedLimit');
            return {'cards': [summary]};
          }
          expect(name, 'registerBalanceCardPurchase');
          final transaction = Map<String, dynamic>.from(
            data['transaction'] as Map,
          );
          final chargeReference = firestore
              .collection('creditCards')
              .doc(card.id)
              .collection('charges')
              .doc(transaction['id'] as String);
          if (!(await chargeReference.get()).exists) {
            await firestore.collection('creditCards').doc(card.id).update({
              'balanceAmount': 500 - (transaction['value'] as num).toDouble(),
            });
            await chargeReference.set({
              'transactionId': transaction['id'],
              'amount': transaction['value'],
            });
            await firestore
                .collection('wallets')
                .doc(sharedWallet.id)
                .collection('transactions')
                .doc(transaction['id'] as String)
                .set(transaction);
          }
          return const {};
        },
      );
      final controller = FinancialCalendarController(
        creditCardRepository: cardRepository,
        transactionRepository: TransactionRepository(
          firestore: firestore,
          auth: auth,
        ),
        walletRepository: WalletRepository(firestore: firestore, auth: auth),
      );
      final entry = FinancialCalendarEntry(
        id: purchase.id,
        title: purchase.description,
        value: purchase.value,
        type: purchase.type,
        date: purchase.date,
        kind: FinancialCalendarEntryKind.transaction,
        isProjected: true,
        transaction: purchase,
      );

      final eligible = await controller.eligibleBalanceCards(sharedWallet);
      expect(eligible.map((item) => item.id), contains(card.id));
      expect(
        await controller.settleEntry(
          entry: entry,
          transactionWallet: sharedWallet,
          balanceCard: card,
        ),
        isTrue,
      );
      expect(
        await controller.settleEntry(
          entry: entry,
          transactionWallet: sharedWallet,
          balanceCard: card,
        ),
        isTrue,
      );

      final savedCard = await firestore
          .collection('creditCards')
          .doc(card.id)
          .get();
      final charges = await firestore
          .collection('creditCards')
          .doc(card.id)
          .collection('charges')
          .get();
      final invoices = await firestore
          .collection('creditCards')
          .doc(card.id)
          .collection('invoices')
          .get();
      final savedPurchase = await firestore
          .collection('wallets')
          .doc(sharedWallet.id)
          .collection('transactions')
          .doc(purchase.id)
          .get();
      expect(savedCard.data()!['balanceAmount'], closeTo(246.74, .001));
      expect(charges.docs, hasLength(1));
      expect(invoices.docs, isEmpty);
      expect(savedPurchase.data()!['financialStatus'], 'settled');
      expect(savedPurchase.data()!['category'], 'Alimentação');
      expect(savedPurchase.data()!['walletId'], sharedWallet.id);
    },
  );
}
