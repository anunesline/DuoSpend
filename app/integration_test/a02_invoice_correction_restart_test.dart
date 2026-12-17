import 'dart:io';

import 'package:app/features/auth/presentation/pages/auth_gate.dart';
import 'package:app/features/home/data/repositories/wallet_repository.dart';
import 'package:app/features/transactions/data/models/transaction_model.dart';
import 'package:app/features/transactions/domain/services/financial_command_store.dart';
import 'package:app/features/transactions/domain/services/transaction_maintenance_service.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'firebase_emulator_bootstrap.dart';

const _injectReconciliationFailure = bool.fromEnvironment(
  'R7_INJECT_RECONCILIATION_FAILURE');
const _prefix = _injectReconciliationFailure
    ? 'orbit.a02.invoice.r7.reconciliation.failure.v1'
    : 'orbit.a02.invoice.r7.restart.v1';
const _walletId = 'a02-invoice-r7-wallet';
const _purchaseId = 'a02-invoice-r7-purchase';
const _owner = 'a02-invoice-r7-owner';
const _member = 'a02-invoice-r7-member';
const _password = 'OrbitA02Demo2026!';

Future<Map<String, dynamic>> _call(String name, Map<String, dynamic> payload) async {
  final response = await FirebaseFunctions.instance.httpsCallable(name).call(payload);
  return Map<String, dynamic>.from(response.data as Map);
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('invoice correction recovers automatically after Android force-stop', (tester) async {
    expect(Platform.isAndroid, isTrue);
    final probe = HttpClient();
    try {
      for (final port in [emulatorAuthPort, emulatorFirestorePort, emulatorFunctionsPort]) {
        final response = await (await probe.getUrl(Uri.http('$emulatorHost:$port', '/'))).close();
        expect(response.statusCode, lessThan(500));
        await response.drain<void>();
      }
    } finally { probe.close(force: true); }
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
    await initializeOrbitEmulators(name: 'a02-invoice-r7-preflight');
    final prefs = await SharedPreferences.getInstance();
    final store = SharedPreferencesFinancialCommandStore();
    final currentPid = pid;

    if (!prefs.containsKey('$_prefix.pid')) {
      await auth.signInWithEmailAndPassword(
        email: 'a02-invoice-r7-owner@example.test', password: _password);
      expect(auth.currentUser?.uid, _owner);
      final original = TransactionModel.fromMap((await db.doc(
        'wallets/$_walletId/transactions/$_purchaseId').get()).data()!);
      var committed = 0;
      final service = TransactionMaintenanceService(
        firestore: db, auth: auth,
        walletRepository: WalletRepository(firestore: db, auth: auth),
        financialCommandStore: store,
        financialCallable: (name, payload) async {
          final result = await _call(name, payload);
          if (name == 'amendReopenedCreditCardPurchase') {
            committed++;
            if (_injectReconciliationFailure) {
              final hook = HttpClient();
              try {
                final request = await hook.postUrl(
                  Uri.http('$emulatorHost:8318', '/activate'));
                final response = await request.close();
                expect(response.statusCode, 200);
                await response.drain<void>();
              } finally { hook.close(force: true); }
              return result;
            }
            throw const SocketException('Resposta descartada após commit');
          }
          return result;
        },
      );
      await expectLater(service.updateTransaction(
        original: original, description: 'Compra corrigida', value: 800,
        date: original.date, dueDate: original.dueDate,
        category: original.category, subcategory: original.subcategory,
        notes: original.notes, financialReason: 'Correção validada',
        invoiceMemberSharesCents: const {_owner: 32000, _member: 48000},
      ), throwsA(_injectReconciliationFailure
          ? isA<FirebaseFunctionsException>() : isA<SocketException>()));
      expect(committed, 1);
      final pending = await store.findUnresolved(uid: _owner, walletId: _walletId);
      expect(pending, isNotNull);
      expect(pending?.payload?['commandId'], pending?.commandId);
      expect(pending?.payload?['expectedRevision'], 1);
      expect(pending?.payload?['memberShares'], {_owner: 32000, _member: 48000});
      expect(await prefs.setInt('$_prefix.pid', currentPid), isTrue);
      // ignore: avoid_print
      print('A02_INVOICE_R7_${_injectReconciliationFailure ? 'RECONCILIATION_FAILURE' : 'WRITE'}_PASS pid=$currentPid uid=$_owner wallet=$_walletId '
        'purchase=$_purchaseId command=${pending?.commandId}');
      return;
    }

    final oldPid = prefs.getInt('$_prefix.pid')!;
    expect(currentPid, isNot(oldPid));
    await auth.signInWithEmailAndPassword(
      email: 'a02-invoice-r7-member@example.test', password: _password);
    expect(await store.findUnresolved(uid: _member, walletId: _walletId), isNull);
    await auth.signInWithEmailAndPassword(
      email: 'a02-invoice-r7-owner@example.test', password: _password);
    expect(auth.currentUser?.uid, _owner);
    final pending = await store.findUnresolved(uid: _owner, walletId: _walletId);
    expect(pending, isNotNull);
    final commandId = pending!.commandId;
    await tester.pumpWidget(MaterialApp(home: InvoiceCorrectionRecoveryGate(
      userId: _owner, child: const Scaffold(body: Text('Recuperação autenticada')),
    )));
    for (var attempt = 0; attempt < 120; attempt++) {
      await tester.pump(const Duration(milliseconds: 500));
      if (await store.findUnresolved(uid: _owner, walletId: _walletId) == null) break;
    }
    expect(await store.findUnresolved(uid: _owner, walletId: _walletId), isNull);
    expect((await db.doc('wallets/$_walletId/transactions/$_purchaseId')
      .get()).data()?['financialRevision'], 1);
    expect(await prefs.remove('$_prefix.pid'), isTrue);
    // ignore: avoid_print
    print('A02_INVOICE_R7_RECOVER_PASS oldPid=$oldPid pid=$currentPid '
      'uid=$_owner wallet=$_walletId purchase=$_purchaseId command=$commandId');
  });
}
