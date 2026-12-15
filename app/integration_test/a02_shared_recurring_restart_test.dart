import 'dart:io';

import 'package:app/features/home/data/models/wallet_model.dart';
import 'package:app/features/home/data/repositories/wallet_repository.dart';
import 'package:app/features/transactions/data/models/transaction_model.dart';
import 'package:app/features/transactions/data/repositories/transaction_repository.dart';
import 'package:app/features/transactions/domain/calendar/financial_calendar_entry.dart';
import 'package:app/features/transactions/domain/services/pending_settlement_creation_store.dart';
import 'package:app/features/transactions/presentation/controllers/financial_calendar_controller.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'firebase_emulator_bootstrap.dart';

const _prefix = 'orbit.a02.recurring.restart.v1';
const _walletId = 'a02-recurring-r4-wallet';
const _templateId = 'a02-recurring-r4-template';
const _occurrenceDate = '2026-12-11T00:00:00.000Z';
const _occurrenceId = '$_templateId-$_occurrenceDate';
const _payerUid = 'a02-recurring-r4-payer';
const _receiverUid = 'a02-recurring-r4-receiver';
const _payerEmail = 'a02-recurring-r4-payer@example.test';
const _password = 'OrbitA02Demo2026!';

Future<Map<String, dynamic>> _call(String name, Map<String, dynamic> payload) async {
  final response = await FirebaseFunctions.instance.httpsCallable(name).call(payload);
  return Map<String, dynamic>.from(response.data as Map);
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('shared recurrence survives Android force-stop', (tester) async {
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
    await initializeOrbitEmulators(name: 'a02-recurring-preflight');
    final prefs = await SharedPreferences.getInstance();
    const store = PendingSettlementCreationStore();
    await auth.signInWithEmailAndPassword(email: _payerEmail,
      password: _password);
    expect(auth.currentUser?.uid, _payerUid);
    final pid = pidFromAndroid();

    if (!prefs.containsKey('$_prefix.pid')) {
      final wallet = WalletModel(id: _walletId, name: 'A02 recorrência',
        balance: 0, type: WalletType.shared, ownerId: _payerUid,
        memberIds: [_payerUid, _receiverUid]);
      final template = TransactionModel.fromMap({
        'id': _templateId, 'walletId': _walletId,
        'description': 'A02 recorrência', 'type': 'expense', 'value': 6.43,
        'date': '2026-11-11T00:00:00.000Z',
        'financialStatus': 'pending', 'isRecurring': true,
        'recurringId': _templateId, 'paymentMethod': 'pix',
        'paymentSourceId': 'principal',
        'paidByMemberId': _payerUid, 'createdByUserId': _payerUid,
        'memberShares': {_receiverUid: 6.43},
        'confirmationStatus': 'accepted',
      });
      final entry = FinancialCalendarEntry(
        id: _occurrenceId, title: 'A02 recorrência', value: 6.43,
        type: 'expense', date: DateTime.parse(_occurrenceDate),
        kind: FinancialCalendarEntryKind.recurring, isProjected: true,
        transaction: template);
      var committedCalls = 0;
      final repository = TransactionRepository(firestore: db, auth: auth,
        financialCallable: (name, payload) async {
          final result = await _call(name, payload);
          if (name == 'settleRecurringOccurrence') {
            committedCalls++;
            throw const SocketException('Resposta descartada após commit');
          }
          return result;
        });
      final controller = FinancialCalendarController(
        transactionRepository: repository,
        walletRepository: WalletRepository(firestore: db, auth: auth));
      final settled = await controller.settleEntry(
        entry: entry, transactionWallet: wallet);
      expect(settled, isFalse);
      expect(controller.errorMessage, contains('ainda não foi confirmado'));
      expect(committedCalls, 1);
      final pending = await store.load(_payerUid, _walletId);
      expect(pending?.sourceKind, 'recurring-settlement');
      expect(pending?.sourceKey, _occurrenceId);
      expect(pending?.commands.single['name'], 'settleRecurringOccurrence');
      final payload = Map<String, dynamic>.from(
        pending?.commands.single['payload'] as Map);
      expect(payload['occurrenceId'], _occurrenceId);
      expect(payload['occurrenceDate'], _occurrenceDate);
      expect(payload['recurringTemplateId'], _templateId);
      expect(payload['transactionWalletId'], _walletId);
      expect(payload['financialWalletId'], 'principal');
      expect(payload['settledAt'], isA<String>());
      expect((await db.doc('wallets/$_walletId/transactions/$_occurrenceId')
        .get()).data()?['financialStatus'], 'settled');
      expect(await prefs.setInt('$_prefix.pid', pid), isTrue);
      // ignore: avoid_print
      print('A02_RECURRING_WRITE_PASS pid=$pid uid=$_payerUid '
        'wallet=$_walletId occurrence=$_occurrenceId settledAt=${payload['settledAt']}');
      return;
    }

    final oldPid = prefs.getInt('$_prefix.pid')!;
    expect(pid, isNot(oldPid));
    final pending = await store.load(_payerUid, _walletId);
    expect(pending?.sourceKey, _occurrenceId);
    final status = await store.recover(pending!,
      currentUid: () => auth.currentUser?.uid);
    expect(status, 'applied');
    expect(await store.load(_payerUid, _walletId), isNull);
    final principal = (await db.doc('users/$_payerUid/wallets/principal')
      .get()).data()!;
    expect(principal['balance'], closeTo(93.57, 0.001));
    final wallet = (await db.doc('wallets/$_walletId').get()).data()!;
    expect(wallet['settlementGraphRevision'], 1);
    expect(wallet['pendingSettlementReconciliationId'], isNull);
    expect(await prefs.remove('$_prefix.pid'), isTrue);
    // ignore: avoid_print
    print('A02_RECURRING_RECOVER_PASS oldPid=$oldPid pid=$pid '
      'wallet=$_walletId occurrence=$_occurrenceId settlement=$status');
  });
}

int pidFromAndroid() => pid;
