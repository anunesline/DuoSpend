import 'dart:io';

import 'package:app/features/home/data/repositories/credit_card_repository.dart';
import 'package:app/features/home/data/repositories/invoice_command_store.dart';
import 'package:app/features/wallet/presentation/controllers/credit_card_controller.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'firebase_emulator_bootstrap.dart';

const _prefix = 'orbit.a02.responsibility.restart.v1';
const _walletId = 'a02-responsibility-r6-wallet';
const _cardId = 'a02-responsibility-r6-card';
const _purchaseId = 'a02-responsibility-r6-purchase';
const _ownerUid = 'a02-responsibility-r6-owner';
const _memberUid = 'a02-responsibility-r6-member';
const _password = 'OrbitA02Demo2026!';

Future<Map<String, dynamic>> _call(String name, Map<String, dynamic> payload) async {
  final response = await FirebaseFunctions.instance.httpsCallable(name).call(payload);
  return Map<String, dynamic>.from(response.data as Map);
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('shared responsibility survives real Android force-stop', (tester) async {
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
    await initializeOrbitEmulators(name: 'a02-responsibility-preflight');
    final prefs = await SharedPreferences.getInstance();
    final store = SharedPreferencesInvoiceCommandStore();
    final currentPid = pid;

    if (!prefs.containsKey('$_prefix.pid')) {
      await auth.signInWithEmailAndPassword(
        email: 'a02-responsibility-r6-owner@example.test', password: _password);
      expect(auth.currentUser?.uid, _ownerUid);
      var nativeCommitCalls = 0;
      final repository = CreditCardRepository(firestore: db, auth: auth,
        invoiceCommandStore: store, callable: (name, payload) async {
          final result = await _call(name, payload);
          if (name == 'defineCardPurchaseResponsibilities') {
            nativeCommitCalls++;
            throw const SocketException('Resposta descartada após commit');
          }
          return result;
        });
      final card = await repository.getCardById(_cardId);
      expect(card, isNotNull);
      final purchases = await repository.getCardPurchases(cardId: _cardId);
      final purchase = purchases.singleWhere((item) => item.id == _purchaseId);
      final controller = CreditCardController(repository: repository);
      final updated = await controller.definePurchaseResponsibilities(
        card: card!, purchase: purchase,
        memberShares: const {_ownerUid: 25, _memberUid: 75},
        reason: 'Responsabilidade conferida pelo titular');
      expect(updated, isNull);
      expect(nativeCommitCalls, 1);
      final pending = await store.findUnresolved(uid: _ownerUid,
        walletId: _walletId, operation: 'defineCardPurchaseResponsibilities');
      expect(pending, isNotNull);
      expect(pending?.payload?['commandId'], pending?.commandId);
      expect(pending?.payload?['transactionId'], _purchaseId);
      expect(pending?.payload?['transactionWalletId'], _walletId);
      expect(pending?.payload?['expectedRevision'], 0);
      expect(pending?.payload?['memberShares'], {_ownerUid: 25.0, _memberUid: 75.0});
      expect((await db.doc('wallets/$_walletId/transactions/$_purchaseId')
        .get()).data()?['financialRevision'], 1);
      expect(await prefs.setInt('$_prefix.pid', currentPid), isTrue);
      // ignore: avoid_print
      print('A02_RESPONSIBILITY_WRITE_PASS pid=$currentPid uid=$_ownerUid '
        'wallet=$_walletId purchase=$_purchaseId command=${pending?.commandId}');
      return;
    }

    final oldPid = prefs.getInt('$_prefix.pid')!;
    expect(currentPid, isNot(oldPid));
    await auth.signInWithEmailAndPassword(
      email: 'a02-responsibility-r6-member@example.test', password: _password);
    expect(auth.currentUser?.uid, _memberUid);
    expect(await store.findUnresolved(uid: _memberUid, walletId: _walletId,
      operation: 'defineCardPurchaseResponsibilities'), isNull);
    await auth.signInWithEmailAndPassword(
      email: 'a02-responsibility-r6-owner@example.test', password: _password);
    expect(auth.currentUser?.uid, _ownerUid);
    final pending = await store.findUnresolved(uid: _ownerUid,
      walletId: _walletId, operation: 'defineCardPurchaseResponsibilities');
    expect(pending, isNotNull);
    final commandId = pending!.commandId;
    final repository = CreditCardRepository(firestore: db, auth: auth,
      invoiceCommandStore: store, callable: _call);
    final recovered = await repository.recoverPendingPurchaseResponsibilities(
      walletId: _walletId);
    expect(recovered?['reconciliationStatus'], 'applied');
    expect((recovered?['transaction'] as Map)['financialRevision'], 1);
    expect(await store.findUnresolved(uid: _ownerUid, walletId: _walletId,
      operation: 'defineCardPurchaseResponsibilities'), isNull);
    expect(await prefs.remove('$_prefix.pid'), isTrue);
    // ignore: avoid_print
    print('A02_RESPONSIBILITY_RECOVER_PASS oldPid=$oldPid pid=$currentPid '
      'uid=$_ownerUid wallet=$_walletId purchase=$_purchaseId command=$commandId');
  });
}
