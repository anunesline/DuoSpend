import 'dart:io';

import 'package:app/features/home/data/models/wallet_model.dart';
import 'package:app/features/home/data/repositories/credit_card_repository.dart';
import 'package:app/features/home/data/repositories/wallet_repository.dart';
import 'package:app/features/transactions/data/repositories/transaction_repository.dart';
import 'package:app/features/transactions/domain/financial_split/financial_split_service.dart';
import 'package:app/features/transactions/domain/models/payment_method.dart';
import 'package:app/features/transactions/domain/purchase/services/balance_settlement_synchronizer.dart';
import 'package:app/features/transactions/domain/services/pending_settlement_creation_store.dart';
import 'package:app/features/transactions/transaction/usecases/create_transaction_usecase.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'firebase_emulator_bootstrap.dart';

const _prefix = 'orbit.a02.credit.restart.v2';
const _walletId = 'a02-credit-r5-wallet';
const _cardId = 'a02-credit-r5-card';
const _transactionId = 'a02-credit-r5-transaction';
const _ownerUid = 'a02-credit-r5-owner';
const _memberUid = 'a02-credit-r5-member';
const _ownerEmail = 'a02-credit-r5-owner@example.test';
const _password = 'OrbitA02Demo2026!';

Future<Map<String, dynamic>> _call(String name, Map<String, dynamic> payload) async {
  final response = await FirebaseFunctions.instance.httpsCallable(name).call(payload);
  return Map<String, dynamic>.from(response.data as Map);
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('shared credit purchase survives Android force-stop', (tester) async {
    expect(Platform.isAndroid, isTrue);
    final probe = HttpClient();
    try {
      for (final port in [emulatorAuthPort, emulatorFirestorePort,
          emulatorFunctionsPort]) {
        final response = await (await probe.getUrl(
          Uri.http('$emulatorHost:$port', '/'))).close();
        expect(response.statusCode, lessThan(500));
        await response.drain<void>();
      }
    } finally {
      probe.close(force: true);
    }
    if (Firebase.apps.every((app) => app.name != '[DEFAULT]')) {
      await Firebase.initializeApp(options: const FirebaseOptions(
        apiKey: 'AIzaSyAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA',
        appId: '1:123456789012:android:abcdef1234567890',
        messagingSenderId: '123456789012',
        projectId: emulatorProjectId,
      ));
    }
    expect(Firebase.app().options.projectId, emulatorProjectId);
    final auth = FirebaseAuth.instance;
    final db = FirebaseFirestore.instance;
    await auth.useAuthEmulator(emulatorHost, emulatorAuthPort);
    db.useFirestoreEmulator(emulatorHost, emulatorFirestorePort);
    FirebaseFunctions.instance.useFunctionsEmulator(emulatorHost, emulatorFunctionsPort);
    await initializeOrbitEmulators(name: 'a02-credit-preflight');
    final prefs = await SharedPreferences.getInstance();
    const store = PendingSettlementCreationStore();
    await auth.signInWithEmailAndPassword(email: _ownerEmail,
      password: _password);
    expect(auth.currentUser?.uid, _ownerUid);

    if (!prefs.containsKey('$_prefix.pid')) {
      final wallet = WalletModel(id: _walletId, name: 'A02 crédito',
        balance: 0, type: WalletType.shared, ownerId: _ownerUid,
        memberIds: [_ownerUid, _memberUid]);
      var committedCalls = 0;
      final cardRepository = CreditCardRepository(firestore: db, auth: auth,
        callable: (name, payload) async {
          final result = await _call(name, payload);
          if (name == 'registerCreditCardPurchase') {
            committedCalls++;
            throw const SocketException('Resposta descartada após commit');
          }
          return result;
        });
      final create = CreateTransactionUseCase(
        transactionRepository: TransactionRepository(firestore: db, auth: auth),
        walletRepository: WalletRepository(firestore: db, auth: auth),
        creditCardRepository: cardRepository,
        financialSplitService: const FinancialSplitService(),
        settlementSynchronizer: BalanceSettlementSynchronizer(),
      );
      Object? creationError;
      try {
        await create(
        transactionId: _transactionId, description: 'Compra A02',
        value: 12.34, type: 'expense', walletId: _walletId,
        category: 'Mercado', subcategory: 'Geral',
        paidByMemberId: _ownerUid, purchaseFor: 'both',
        partnerMemberId: _memberUid, items: const [], wallet: wallet,
        customMemberShares: const {_ownerUid: 4.0, _memberUid: 8.34},
        paymentMethod: PaymentMethod.creditCard, paymentSourceId: _cardId,
        transactionDate: DateTime.utc(2026, 12, 11),
        createdByUserId: _ownerUid,
        );
      } catch (error) {
        creationError = error;
      }
      // ignore: avoid_print
      print('A02_CREDIT_PHASE1_RESULT error=$creationError committedCalls=$committedCalls');
      expect(creationError, isA<StateError>());
      expect(committedCalls, 1);
      final pending = await store.load(_ownerUid, _walletId);
      expect(pending?.sourceKind, 'credit-card-purchase');
      expect(pending?.sourceKey, '$_cardId:$_transactionId');
      expect(pending?.commands.single['name'], 'registerCreditCardPurchase');
      final payload = Map<String, dynamic>.from(
        pending?.commands.single['payload'] as Map);
      expect(payload['cardId'], _cardId);
      expect(payload['transactionWalletId'], _walletId);
      expect((payload['transaction'] as Map)['id'], _transactionId);
      expect((await db.doc('wallets/$_walletId/transactions/$_transactionId')
        .get()).data()?['confirmationStatus'], 'pending');
      expect(await prefs.setInt('$_prefix.pid', pid), isTrue);
      // ignore: avoid_print
      print('A02_CREDIT_WRITE_PASS pid=$pid uid=$_ownerUid wallet=$_walletId '
        'card=$_cardId transaction=$_transactionId');
      return;
    }

    final oldPid = prefs.getInt('$_prefix.pid')!;
    expect(pid, isNot(oldPid));
    final pending = await store.load(_ownerUid, _walletId);
    expect(pending?.sourceKey, '$_cardId:$_transactionId');
    final status = await store.recover(pending!,
      currentUid: () => auth.currentUser?.uid);
    expect(status, 'notRequired');
    expect(await store.load(_ownerUid, _walletId), isNull);
    final transaction = (await db.doc(
      'wallets/$_walletId/transactions/$_transactionId').get()).data()!;
    expect(transaction['confirmationStatus'], 'pending');
    final wallet = (await db.doc('wallets/$_walletId').get()).data()!;
    expect(wallet['pendingSettlementReconciliationId'], isNull);
    expect(await prefs.remove('$_prefix.pid'), isTrue);
    // ignore: avoid_print
    print('A02_CREDIT_RECOVER_PASS oldPid=$oldPid pid=$pid '
      'wallet=$_walletId card=$_cardId transaction=$_transactionId '
      'settlement=notRequired');
  });
}
