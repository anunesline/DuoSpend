import 'dart:io';

import 'package:app/features/home/data/models/wallet_model.dart';
import 'package:app/features/transactions/data/models/transaction_model.dart';
import 'package:app/features/transactions/data/repositories/transaction_repository.dart';
import 'package:app/features/transactions/domain/purchase/services/balance_settlement_synchronizer.dart';
import 'package:app/features/transactions/domain/services/pending_settlement_creation_store.dart';
import 'package:app/features/transactions/transaction/usecases/accept_shared_transaction_usecase.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'firebase_emulator_bootstrap.dart';

const _prefix = 'orbit.a02.acceptance.restart.v1';
const _password = 'OrbitA02Demo2026!';
const _walletId = 'a02-acceptance-android-wallet';
const _txId = 'a02-acceptance-android-transaction';
const _payerUid = 'a02-acceptance-android-payer';
const _receiverUid = 'a02-acceptance-android-receiver';
const _payerEmail = 'a02-acceptance-android-payer@example.test';
const _receiverEmail = 'a02-acceptance-android-receiver@example.test';

Future<Map<String, dynamic>> _call(String name, Map<String, dynamic> payload) async {
  final response = await FirebaseFunctions.instance.httpsCallable(name).call(payload);
  return Map<String, dynamic>.from(response.data as Map);
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('shared acceptance survives a real Android force-stop', (tester) async {
    expect(Platform.isAndroid, isTrue);
    // Preflight local endpoints before any Firebase operation can access data.
    final probe = HttpClient();
    try {
      for (final port in [emulatorAuthPort, emulatorFirestorePort,
          emulatorFunctionsPort]) {
        final request = await probe.getUrl(Uri.http('$emulatorHost:$port', '/'));
        final response = await request.close();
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
    await initializeOrbitEmulators(name: 'a02-acceptance-preflight');
    final prefs = await SharedPreferences.getInstance();
    const store = PendingSettlementCreationStore();

    if (!prefs.containsKey('$_prefix.pid')) {
      const walletId = _walletId;
      const txId = _txId;
      const payerEmail = _payerEmail;
      const receiverEmail = _receiverEmail;
      const payerUid = _payerUid;
      const receiverUid = _receiverUid;
      await auth.signInWithEmailAndPassword(email: payerEmail, password: _password);
      expect(auth.currentUser?.uid, payerUid);
      final creation = await _call('createFinancialTransactions', {
        'transactionWalletId': walletId,
        'financialWalletId': 'principal',
        'transactions': [{
          'id': txId, 'walletId': walletId, 'type': 'expense',
          'value': 8.12, 'date': '2026-12-11T00:00:00.000Z',
          'financialStatus': 'settled', 'paidByMemberId': payerUid,
          'createdByUserId': payerUid,
          'memberShares': {receiverUid: 8.12},
          'confirmationStatus': 'pending', 'splitType': 'custom',
          'purchaseFor': 'both',
        }],
      });
      expect(creation['reconciliationStatus'], 'notRequired');
      final balanceAfterCreation = (await db.doc(
          'users/$payerUid/wallets/principal').get()).data()?['balance'];
      expect(balanceAfterCreation, closeTo(91.88, 0.001));
      await auth.signInWithEmailAndPassword(email: receiverEmail, password: _password);
      final wallet = WalletModel(id: walletId, name: 'A02', balance: 0,
        type: WalletType.shared, ownerId: payerUid,
        memberIds: [payerUid, receiverUid]);
      final tx = TransactionModel.fromMap((await db.doc(
          'wallets/$walletId/transactions/$txId').get()).data()!);
      var acceptedWrites = 0;
      final repository = TransactionRepository(firestore: db, auth: auth,
        financialCallable: (name, payload) async {
          final result = await _call(name, payload);
          if (name == 'updateTransactionDetails') {
            acceptedWrites++;
            throw const SocketException('Resposta descartada após commit');
          }
          return result;
        });
      final accept = AcceptSharedTransactionUseCase(
        transactionRepository: repository,
        settlementSynchronizer: BalanceSettlementSynchronizer(
          reconcile: (walletId, sourceKind, sourceKey) => _call(
            'reconcileSharedSettlementSource', {
              'walletId': walletId, 'sourceKind': sourceKind,
              'sourceKey': sourceKey,
            }),
        ),
      );
      await expectLater(accept(transaction: tx, wallet: wallet,
        respondingMemberId: receiverUid), throwsStateError);
      expect(acceptedWrites, 1);
      final pending = await store.load(receiverUid, walletId);
      expect(pending?.sourceKind, 'shared-acceptance');
      expect(pending?.sourceKey, txId);
      expect(pending?.commands.single['payload'], {
        'transactionId': txId, 'walletId': walletId, 'shared': true,
        'patch': {'confirmationStatus': 'accepted'},
      });
      expect((await db.doc('wallets/$walletId/transactions/$txId').get())
          .data()?['confirmationStatus'], 'accepted');
      expect(await prefs.setString('$_prefix.wallet', walletId), isTrue);
      expect(await prefs.setString('$_prefix.transaction', txId), isTrue);
      expect(await prefs.setString('$_prefix.receiverEmail', receiverEmail), isTrue);
      expect(await prefs.setString('$_prefix.receiverUid', receiverUid), isTrue);
      expect(await prefs.setString('$_prefix.payerEmail', payerEmail), isTrue);
      expect(await prefs.setString('$_prefix.payerUid', payerUid), isTrue);
      expect(await prefs.setInt('$_prefix.pid', pid), isTrue);
      // ignore: avoid_print
      print('A02_ACCEPTANCE_WRITE_PASS pid=$pid wallet=$walletId tx=$txId uid=$receiverUid');
      return;
    }

    final previousPid = prefs.getInt('$_prefix.pid')!;
    expect(pid, isNot(previousPid));
    final walletId = prefs.getString('$_prefix.wallet')!;
    final txId = prefs.getString('$_prefix.transaction')!;
    final receiverUid = prefs.getString('$_prefix.receiverUid')!;
    await auth.signInWithEmailAndPassword(
      email: prefs.getString('$_prefix.receiverEmail')!, password: _password);
    expect(auth.currentUser?.uid, receiverUid);
    final pending = await store.load(receiverUid, walletId);
    expect(pending?.sourceKey, txId);
    final replay = await store.recover(pending!,
      currentUid: () => auth.currentUser?.uid);
    expect(replay, 'applied');
    expect(await store.load(receiverUid, walletId), isNull);
    final tx = (await db.doc('wallets/$walletId/transactions/$txId').get()).data()!;
    expect(tx['confirmationStatus'], 'accepted');
    final settlements = await _call('listMySettlements', {'walletId': walletId});
    expect((settlements['settlements'] as List).length, 1);
    final walletState = (await db.doc('wallets/$walletId').get()).data()!;
    expect(walletState['pendingSettlementReconciliationId'], isNull);
    final reconciliationId = walletState['lastAppliedSettlementReconciliationId'];
    expect(reconciliationId, isNotNull);
    final again = await _call('reconcileSharedSettlementSource', {
      'walletId': walletId, 'sourceKind': pending.sourceKind,
      'sourceKey': pending.sourceKey,
    });
    expect(again['reconciliationId'], reconciliationId);
    await auth.signInWithEmailAndPassword(
      email: prefs.getString('$_prefix.payerEmail')!, password: _password);
    final payerUid = prefs.getString('$_prefix.payerUid')!;
    expect((await db.doc('users/$payerUid/wallets/principal').get())
        .data()?['balance'], closeTo(91.88, 0.001));
    for (final key in ['pid', 'wallet', 'transaction', 'receiverEmail',
      'receiverUid', 'payerEmail', 'payerUid']) {
      expect(await prefs.remove('$_prefix.$key'), isTrue);
    }
    // ignore: avoid_print
    print('A02_ACCEPTANCE_RECOVER_PASS oldPid=$previousPid pid=$pid '
      'wallet=$walletId tx=$txId reconciliation=$reconciliationId');
  });
}
