import 'dart:convert';
import 'dart:io';

import 'package:app/features/transactions/domain/services/pending_settlement_creation_store.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:integration_test/integration_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'firebase_emulator_bootstrap.dart';

const _walletId = 'a02-settlement-process-restart';
const _transactionId = 'a02-settlement-process-transaction';
const _payerEmail = 'a02-settlement-process-payer@example.test';
const _receiverEmail = 'a02-settlement-process-receiver@example.test';
const _password = 'OrbitA02Demo2026!';
const _pidKey = 'orbit.a02.settlement.process.v2.pid';
const _uidKey = 'orbit.a02.settlement.process.v2.uid';

Future<Map<String, dynamic>> _callDemo(FirebaseAuth auth, String name,
    Map<String, dynamic> payload) async {
  final token = await auth.currentUser!.getIdToken();
  final response = await http.post(Uri.http('$emulatorHost:$emulatorFunctionsPort',
      '/$emulatorProjectId/us-central1/$name'),
    headers: {'Content-Type': 'application/json',
      'Authorization': 'Bearer $token'},
    body: jsonEncode({'data': payload}));
  if (response.statusCode != 200) {
    throw StateError('$name returned HTTP ${response.statusCode}: ${response.body}');
  }
  return Map<String, dynamic>.from(
      (jsonDecode(response.body) as Map)['result'] as Map);
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  const configuredPhase = String.fromEnvironment('ORBIT_A02_PHASE', defaultValue: 'auto');

  testWidgets('A02 committed source survives Android process restart',
      (tester) async {
    expect(Platform.isAndroid, true);
    if (!Firebase.apps.any((app) => app.name == '[DEFAULT]')) {
      await Firebase.initializeApp(options: const FirebaseOptions(
        apiKey: 'demo-orbit-security-key',
        appId: 'demo-orbit-security-flutter-test',
        messagingSenderId: 'demo-orbit-security-sender',
        projectId: emulatorProjectId,
      ));
    }
    final app = await initializeOrbitEmulators(name: 'a02-process-demo');
    final auth = FirebaseAuth.instanceFor(app: app);
    final db = FirebaseFirestore.instanceFor(app: app);
    final prefs = await SharedPreferences.getInstance();
    const store = PendingSettlementCreationStore();
    final phase = configuredPhase == 'auto'
        ? (prefs.containsKey(_pidKey) ? 'recover' : 'write')
        : configuredPhase;
    expect(['write', 'recover'], contains(phase));

    if (phase == 'write') {
      expect(prefs.containsKey(_pidKey), false,
          reason: 'O teste não pode sobrescrever uma execução anterior.');
      final payer = await auth.createUserWithEmailAndPassword(
          email: _payerEmail, password: _password);
      final payerUid = payer.user!.uid;
      final receiver = await auth.createUserWithEmailAndPassword(
          email: _receiverEmail, password: _password);
      final receiverUid = receiver.user!.uid;
      await auth.signInWithEmailAndPassword(
          email: _payerEmail, password: _password);
      final wallet = db.collection('wallets').doc(_walletId);
      await db.doc('users/$payerUid').set({'uid': payerUid});
      await wallet.set({'type': 'shared', 'ownerId': payerUid,
        'memberIds': [payerUid, receiverUid]});
      await db.doc('users/$payerUid/wallets/principal').set({
        'type': 'individual', 'ownerId': payerUid, 'memberIds': [payerUid],
        'balance': 100.0,
      });
      final payload = <String, dynamic>{
        'transactionWalletId': _walletId, 'financialWalletId': 'principal',
        'transactions': [<String, dynamic>{
          'id': _transactionId, 'walletId': _walletId, 'type': 'expense',
          'value': 12.34, 'date': '2026-12-11T00:00:00.000Z',
          'financialStatus': 'settled', 'paidByMemberId': payerUid,
          'createdByUserId': payerUid,
          'memberShares': {receiverUid: 12.34},
          'confirmationStatus': 'accepted',
        }],
      };
      final command = PendingSettlementCreation(uid: payerUid,
        walletId: _walletId, sourceKind: 'financial-creation',
        sourceKey: _transactionId, commands: [
          {'name': 'createFinancialTransactions', 'payload': payload},
        ]);
      await store.stage(command);
      expect((await store.load(payerUid, _walletId))?.toMap(), command.toMap());
      await _callDemo(auth, 'createFinancialTransactions', payload);
      // Deliberately discard a successful response after the durable commit.
      try {
        throw const SocketException('Resposta descartada após commit');
      } on SocketException {
        expect((await store.load(payerUid, _walletId))?.sourceKey,
            _transactionId);
      }
      expect((await db.doc('users/$payerUid/wallets/principal').get())
          .data()?['balance'], closeTo(87.66, 0.001));
      expect(await prefs.setString(_uidKey, payerUid), true);
      expect(await prefs.setInt(_pidKey, pid), true);
      // Host-driven ADB execution observes this marker before force-stop.
      // ignore: avoid_print
      print('A02_ANDROID_WRITE_PASS pid=$pid uid=$payerUid source=$_transactionId');
      return;
    }

    final previousPid = prefs.getInt(_pidKey);
    final payerUid = prefs.getString(_uidKey);
    expect(previousPid, isNotNull);
    expect(payerUid, isNotNull);
    expect(pid, isNot(previousPid),
        reason: 'Recriar apenas o controller não comprova reinício.');
    await auth.signInWithEmailAndPassword(
        email: _payerEmail, password: _password);
    expect(auth.currentUser?.uid, payerUid);
    final command = await store.load(payerUid!, _walletId);
    expect(command?.sourceKey, _transactionId);
    final calls = <String>[];
    final status = await store.recover(command!, currentUid: () => auth.currentUser?.uid,
      callable: (name, payload) async {
        calls.add(name);
        final data = await _callDemo(auth, name, payload);
        if (name == 'createFinancialTransactions') {
          expect(data['idempotent'], true);
        }
        return data;
      });
    expect(status, 'applied');
    expect(calls, ['createFinancialTransactions',
      'reconcileSharedSettlementSource']);
    expect(await store.load(payerUid, _walletId), isNull);
    final wallet = db.collection('wallets').doc(_walletId);
    final listed = await _callDemo(auth, 'listMySettlements',
        {'walletId': _walletId});
    final settlements = listed['settlements'] as List;
    expect(settlements.length, 1);
    expect((settlements.single as Map)['amount'], closeTo(12.34, 0.001));
    expect((await db.doc('users/$payerUid/wallets/principal').get())
        .data()?['balance'], closeTo(87.66, 0.001));
    final walletState = (await wallet.get()).data()!;
    expect(walletState['pendingSettlementReconciliationId'], isNull);
    final reconciliationId = walletState['lastAppliedSettlementReconciliationId'] as String;
    final recovered = await _callDemo(auth, 'reconcileSharedSettlementSource',
        {'walletId': _walletId, 'sourceKind': command.sourceKind,
          'sourceKey': command.sourceKey});
    expect(recovered['status'], 'applied');
    expect(recovered['reconciliationId'], reconciliationId);
    expect(await prefs.remove(_pidKey), true);
    expect(await prefs.remove(_uidKey), true);
    // ignore: avoid_print
    print('A02_ANDROID_RECOVER_PASS oldPid=$previousPid pid=$pid '
        'source=$_transactionId settlement=$reconciliationId');
  });
}
