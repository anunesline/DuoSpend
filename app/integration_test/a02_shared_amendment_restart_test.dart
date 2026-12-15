import 'dart:io';

import 'package:app/features/home/data/repositories/wallet_repository.dart';
import 'package:app/features/transactions/data/models/transaction_model.dart';
import 'package:app/features/transactions/domain/services/financial_command_store.dart';
import 'package:app/features/transactions/domain/services/transaction_maintenance_service.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'firebase_emulator_bootstrap.dart';

const _prefix = 'orbit.a02.amendment.restart.v1';
const _walletId = 'a02-amendment-r5-wallet';
const _transactionId = 'a02-amendment-r5-transaction';
const _alternateId = 'a02-amendment-r5-alternate';
const _payerUid = 'a02-amendment-r5-payer';
const _payerEmail = 'a02-amendment-r5-payer@example.test';
const _password = 'OrbitA02Demo2026!';

Future<Map<String, dynamic>> _call(String name, Map<String, dynamic> payload) async {
  final response = await FirebaseFunctions.instance.httpsCallable(name).call(payload);
  return Map<String, dynamic>.from(response.data as Map);
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('shared amendment survives real Android force-stop', (tester) async {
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
        messagingSenderId: '123456789012', projectId: emulatorProjectId,
      ));
    }
    expect(Firebase.app().options.projectId, emulatorProjectId);
    final auth = FirebaseAuth.instance;
    final db = FirebaseFirestore.instance;
    await auth.useAuthEmulator(emulatorHost, emulatorAuthPort);
    db.useFirestoreEmulator(emulatorHost, emulatorFirestorePort);
    FirebaseFunctions.instance.useFunctionsEmulator(emulatorHost, emulatorFunctionsPort);
    await initializeOrbitEmulators(name: 'a02-amendment-preflight');
    await auth.signInWithEmailAndPassword(email: _payerEmail, password: _password);
    expect(auth.currentUser?.uid, _payerUid);
    final prefs = await SharedPreferences.getInstance();
    final store = SharedPreferencesFinancialCommandStore();
    final currentPid = pid;

    if (!prefs.containsKey('$_prefix.pid')) {
      final original = TransactionModel.fromMap((await db.doc(
        'wallets/$_walletId/transactions/$_transactionId').get()).data()!);
      var nativeCommitCalls = 0;
      final service = TransactionMaintenanceService(
        firestore: db, auth: auth,
        walletRepository: WalletRepository(firestore: db, auth: auth),
        financialCommandStore: store,
        financialCallable: (name, payload) async {
          final result = await _call(name, payload);
          if (name == 'amendSettledTransaction') {
            nativeCommitCalls++;
            throw const SocketException('Resposta da emenda descartada após commit');
          }
          return result;
        },
      );
      await expectLater(service.updateFinancialAssignment(
        original: original, payerMemberId: _payerUid,
        financialWalletId: _alternateId,
        financialReason: 'Fonte conferida pelo titular',
      ), throwsA(isA<SocketException>()));
      expect(nativeCommitCalls, 1);
      final pending = await store.findUnresolved(uid: _payerUid, walletId: _walletId);
      expect(pending, isNotNull);
      expect(pending!.transactionId, _transactionId);
      expect(pending.payload?['commandId'], pending.commandId);
      expect(pending.payload?['transactionWalletId'], _walletId);
      expect(pending.payload?['expectedRevision'], 0);
      expect(Map<String, dynamic>.from(pending.payload?['amendment'] as Map),
        {'paymentSourceId': _alternateId, 'paidByMemberId': _payerUid});
      expect((await db.doc('wallets/$_walletId/transactions/$_transactionId')
        .get()).data()?['financialRevision'], 1);
      expect(await prefs.setInt('$_prefix.pid', currentPid), isTrue);
      // ignore: avoid_print
      print('A02_AMENDMENT_WRITE_PASS pid=$currentPid uid=$_payerUid wallet=$_walletId '
        'transaction=$_transactionId command=${pending.commandId}');
      return;
    }

    final oldPid = prefs.getInt('$_prefix.pid')!;
    expect(currentPid, isNot(oldPid));
    final pending = await store.findUnresolved(uid: _payerUid, walletId: _walletId);
    expect(pending, isNotNull);
    final commandId = pending!.commandId;
    final service = TransactionMaintenanceService(firestore: db, auth: auth,
      walletRepository: WalletRepository(firestore: db, auth: auth),
      financialCommandStore: store, financialCallable: _call);
    final recovered = await service.recoverPendingSettledAmendment(walletId: _walletId);
    expect(recovered?.financialRevision, 1);
    expect(recovered?.paymentSourceId, _alternateId);
    expect(await store.findUnresolved(uid: _payerUid, walletId: _walletId), isNull);
    expect((await db.doc('wallets/$_walletId').get()).data()?['settlementGraphRevision'], 2);
    expect(await prefs.remove('$_prefix.pid'), isTrue);
    // ignore: avoid_print
    print('A02_AMENDMENT_RECOVER_PASS oldPid=$oldPid pid=$currentPid '
      'uid=$_payerUid wallet=$_walletId transaction=$_transactionId command=$commandId');
  });
}
