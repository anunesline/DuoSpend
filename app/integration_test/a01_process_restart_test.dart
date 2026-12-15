import 'dart:convert';
import 'dart:io';

import 'package:app/features/home/data/models/wallet_model.dart';
import 'package:app/features/transactions/data/models/balance_settlement_model.dart';
import 'package:app/features/transactions/data/repositories/balance_settlement_repository.dart';
import 'package:app/features/transactions/data/repositories/transaction_repository.dart';
import 'package:app/features/transactions/domain/purchase/services/balance_settlement_synchronizer.dart';
import 'package:app/features/transactions/domain/purchase/services/settlement_payment_service.dart';
import 'package:app/features/transactions/domain/purchase/usecases/settle_balance_use_case.dart';
import 'package:app/features/transactions/presentation/controllers/balance_settlement_controller.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:integration_test/integration_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'firebase_emulator_bootstrap.dart';

const walletId = 'a01-lost';
const payer = '$walletId-payer';
const receiver = '$walletId-receiver';
const receiptKey = 'orbit.receipt.pending.$receiver/$walletId/$walletId';
const pidKey = 'orbit.a01.test.firstPid';

class _EmulatorRepository extends BalanceSettlementRepository {
  _EmulatorRepository(this.auth, FirebaseFirestore db) : super(auth: auth, firestore: db);
  final FirebaseAuth auth;
  int writes = 0;
  int reads = 0;
  bool offline = false;

  Future<Map> _call(String method, Map payload) async {
    final token = await auth.currentUser!.getIdToken();
    final reply = await http.post(Uri.http('$emulatorHost:$emulatorFunctionsPort', '/$emulatorProjectId/us-central1/$method'),
      headers: {'Content-Type': 'application/json', 'Authorization': 'Bearer $token'},
      body: jsonEncode({'data': payload})).timeout(const Duration(seconds: 30));
    final envelope = jsonDecode(reply.body) as Map;
    if (reply.statusCode != 200) throw StateError('${envelope['error']}');
    return envelope['result'] as Map;
  }

  @override
  Future<BalanceSettlementModel> confirmReceipt({required BalanceSettlementModel settlement,
    required String transactionId, required String receiverWalletId, DateTime? confirmedAt, String? notes}) async {
    writes++;
    final result = await _call('confirmSettlementReceipt', {'settlementWalletId': settlement.walletId,
      'settlementId': settlement.id, 'transactionId': transactionId, 'receiverWalletId': receiverWalletId});
    expect(result['settlement']['status'], 'settled');
    expect(result['idempotent'], false);
    throw const SocketException('Resposta descartada depois de confirmar o commit real');
  }

  @override
  Future<({String status, bool? destinationMatches})> getReceiptStatus({required String walletId,
    required String settlementId, String? receiverWalletId}) async {
    reads++;
    if (offline) throw const SocketException('Rede temporariamente indisponível');
    final result = await _call('getSettlementReceiptStatus', {'walletId': walletId, 'settlementId': settlementId,
      'receiverWalletId': ?receiverWalletId});
    expect(result['settlementId'], settlementId);
    return (status: result['status'] as String, destinationMatches: result['destinationMatches'] as bool?);
  }
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  const phase = String.fromEnvironment('ORBIT_A01_PHASE');
  testWidgets('A01 Android process $phase', (tester) async {
    expect(Platform.isAndroid, true);
    expect(['write', 'recover'], contains(phase));
    final app = await initializeOrbitEmulators(name: 'a01-process-demo', configureFunctions: false);
    final auth = FirebaseAuth.instanceFor(app: app);
    final db = FirebaseFirestore.instanceFor(app: app);
    final prefs = await SharedPreferences.getInstance();
    final repo = _EmulatorRepository(auth, db);
    BalanceSettlementController controller() {
      final tx = TransactionRepository(firestore: db, auth: auth);
      final controller = BalanceSettlementController(repository: repo, settleBalanceUseCase: SettleBalanceUseCase(
        paymentService: SettlementPaymentService(transactionRepository: tx, settlementRepository: repo),
        synchronizer: BalanceSettlementSynchronizer(transactionRepository: tx, settlementRepository: repo)));
      addTearDown(controller.dispose);
      return controller;
    }
    Future<void> login(String uid) async {
      await auth.signOut();
      await auth.signInWithEmailAndPassword(email: '$uid@example.test', password: 'OrbitA01Demo123!');
      expect(auth.currentUser?.uid, uid);
    }
    if (phase == 'write') {
      await login(receiver);
      expect(prefs.containsKey(receiptKey), false, reason: 'O teste não deve sobrescrever dados preexistentes');
      final c = controller();
      final row = BalanceSettlementModel.fromMap({'id': walletId, 'walletId': walletId,
        'fromMemberId': payer, 'toMemberId': receiver, 'payerWalletId': 'principal',
        'status': 'awaiting_confirmation', 'amount': 12.25});
      final wallet = WalletModel.fromMap({'id': walletId, 'type': 'shared', 'ownerId': payer, 'memberIds': [payer, receiver]});
      expect(await c.confirmReceipt(settlement: row, wallet: wallet, receiverWalletId: 'principal'), false);
      expect(c.isReceiptUnknown(row), true);
      expect(repo.writes, 1);
      expect(prefs.getString(receiptKey), 'principal');
      expect(await prefs.setInt(pidKey, pid), true);
      debugPrint('A01 WRITE pid=$pid pending=true confirmations=${repo.writes}');
      return;
    }

    final previous = prefs.getInt(pidKey);
    expect(previous, isNotNull);
    expect(pid, isNot(previous));
    expect(prefs.getString(receiptKey), 'principal');
    await login(payer);
    final payerController = controller();
    await payerController.loadSettlements(walletId: walletId);
    expect(repo.reads, 0, reason: 'A pendência do recebedor não pertence ao pagador');
    expect(prefs.getString(receiptKey), 'principal');
    final payerStatus = await repo.getReceiptStatus(walletId: walletId, settlementId: walletId, receiverWalletId: 'principal');
    expect(payerStatus.status, 'settled');
    expect(payerStatus.destinationMatches, isNull);

    await login(receiver);
    final receiverController = controller();
    repo.offline = true;
    await receiverController.loadSettlements(walletId: walletId);
    expect(prefs.getString(receiptKey), 'principal');
    expect(receiverController.receiptNoticeFor(walletId), startsWith('Ainda não'));
    repo.offline = false;
    await receiverController.loadSettlements(walletId: walletId);
    expect(receiverController.receiptNoticeFor(walletId), 'Recebimento confirmado no servidor.');
    expect(prefs.containsKey(receiptKey), false);
    expect(repo.writes, 0);
    debugPrint('A01 RECOVER previousPid=$previous currentPid=$pid payer=settled receiver=settled pending=false confirmations=${repo.writes}');
  });
}
