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
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:firebase_auth_mocks/firebase_auth_mocks.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

class EmulatorReceiptRepository extends BalanceSettlementRepository {
  EmulatorReceiptRepository(this.token, {required super.firestore, required super.auth});
  final String token;
  bool dropReply = false;
  Map<String, dynamic>? last;
  int? lastReadStatus;
  int confirmations = 0;

  @override
  Future<({String status, bool? destinationMatches})> getReceiptStatus({required String walletId,
    required String settlementId, String? receiverWalletId}) async {
    final response = await http.post(Uri.parse('http://127.0.0.1:5001/demo-orbit-security/us-central1/getSettlementReceiptStatus'),
      headers: {'Content-Type': 'application/json', 'Authorization': 'Bearer $token'},
      body: jsonEncode({'data': {'walletId': walletId, 'settlementId': settlementId,
        'receiverWalletId': ?receiverWalletId}}));
    final body = jsonDecode(response.body) as Map;
    if (response.statusCode != 200) throw StateError('${body['error']['message']}');
    final result = body['result'] as Map;
    expect(result.keys, everyElement(isIn(['settlementId', 'status', 'destinationMatches'])));
    expect(result['settlementId'], settlementId);
    return (status: result['status'] as String, destinationMatches: result['destinationMatches'] as bool?);
  }

  @override
  Future<List<BalanceSettlementModel>> getSettlements({required String walletId}) async {
    final uri = Uri.parse('http://127.0.0.1:8080/v1/projects/demo-orbit-security/databases/(default)/documents/wallets/$walletId/settlements');
    final read = await http.get(uri, headers: {'Authorization': 'Bearer $token'});
    lastReadStatus = read.statusCode;
    if (read.statusCode != 200) throw StateError('Firestore HTTP ${read.statusCode}');
    final documents = (jsonDecode(read.body) as Map)['documents'] as List? ?? [];
    return documents.map((doc) => BalanceSettlementModel.fromMap({
      for (final field in (doc['fields'] as Map).entries)
        field.key as String: (field.value as Map).values.first,
    })).toList();
  }

  @override
  Future<BalanceSettlementModel> confirmReceipt({required BalanceSettlementModel settlement,
    required String transactionId, required String receiverWalletId, DateTime? confirmedAt, String? notes}) async {
    confirmations++;
    final response = await http.post(Uri.parse('http://127.0.0.1:5001/demo-orbit-security/us-central1/confirmSettlementReceipt'),
      headers: {'Content-Type': 'application/json', 'Authorization': 'Bearer $token'},
      body: jsonEncode({'data': {'settlementWalletId': settlement.walletId, 'settlementId': settlement.id,
        'transactionId': transactionId, 'receiverWalletId': receiverWalletId}}));
    final envelope = jsonDecode(response.body) as Map<String, dynamic>;
    last = envelope;
    if (response.statusCode != 200) throw StateError('${envelope['error']}');
    if (dropReply) throw const SocketException('Resposta descartada após o commit');
    return BalanceSettlementModel.fromMap(Map<String, dynamic>.from(envelope['result']['settlement'] as Map));
  }
}

class ProbeSynchronizer extends BalanceSettlementSynchronizer {
  ProbeSynchronizer({required super.transactionRepository, required super.settlementRepository});
  bool fail = false;
  @override
  Future<void> synchronize({required String walletId, WalletModel? wallet}) async {
    if (fail) throw const SocketException('Leitura posterior indisponível');
  }
}

Future<String> signIn(String uid) async {
  final response = await http.post(Uri.parse('http://127.0.0.1:9099/identitytoolkit.googleapis.com/v1/accounts:signInWithPassword?key=demo'),
    headers: {'Content-Type': 'application/json'}, body: jsonEncode({'email': '$uid@example.test',
      'password': 'OrbitA01Demo123!', 'returnSecureToken': true}));
  expect(response.statusCode, 200);
  return (jsonDecode(response.body) as Map)['idToken'] as String;
}

void main() {
  const enabled = bool.fromEnvironment('ORBIT_A01_EMULATOR');
  for (final mode in ['normal', 'before', 'sync', 'lost']) {
    test('A01 $mode, controller real e callable demo', () async {
      SharedPreferences.setMockInitialValues({});
      expect(Platform.environment['GCLOUD_PROJECT'], 'demo-orbit-security');
      expect(Platform.environment['FIRESTORE_EMULATOR_HOST'], '127.0.0.1:8080');
      expect(Platform.environment['FIREBASE_AUTH_EMULATOR_HOST'], '127.0.0.1:9099');
      final id = 'a01-$mode', payer = '$id-payer', receiver = '$id-receiver';
      final token = await signIn(receiver);
      final payerToken = await signIn(payer);
      final firestore = FakeFirebaseFirestore();
      final auth = MockFirebaseAuth(mockUser: MockUser(uid: receiver), signedIn: true);
      final repo = EmulatorReceiptRepository(token, firestore: firestore, auth: auth)..dropReply = mode == 'lost';
      final tx = TransactionRepository(firestore: firestore, auth: auth);
      final sync = ProbeSynchronizer(transactionRepository: tx, settlementRepository: repo)..fail = mode == 'sync';
      final controller = BalanceSettlementController(repository: repo, settleBalanceUseCase: SettleBalanceUseCase(
        paymentService: SettlementPaymentService(transactionRepository: tx, settlementRepository: repo), synchronizer: sync));
      addTearDown(controller.dispose);
      final wallet = WalletModel.fromMap({'id':id,'type':'shared','ownerId':payer,'memberIds':[payer, receiver]});
      final settlement = BalanceSettlementModel.fromMap({'id':id,'walletId':id,'status':'awaiting_confirmation',
        'fromMemberId':payer,'toMemberId':receiver,'payerWalletId':'principal','amount':12.25});
      Future<bool> confirm(String dest) => controller.confirmReceipt(settlement: settlement, wallet: wallet, receiverWalletId: dest);
      expect(await confirm(mode == 'before' ? 'missing' : 'principal'), ['normal', 'sync'].contains(mode));
      final saved = repo.last!;
      if (mode != 'before') expect(saved['result']['settlement']['status'], 'settled');
      if (mode == 'before') expect(saved['error']['message'], 'settlement_wallet_owner_invalid');
      if (mode == 'before') expect(controller.errorMessage, contains('Tente novamente'));
      if (mode == 'sync') {
        expect(controller.completedSettlements.single.id, id);
        expect(controller.receiptNoticeFor(id), startsWith('Recebimento confirmado'));
      }
      if (mode == 'lost') {
        expect(controller.isReceiptUnknown(settlement), true);
        expect(controller.errorMessage, isNull);
        expect(await confirm('principal'), false);
      }
      debugPrint('A01 $mode backend=${mode == 'before' ? saved['error']['message'] : saved['result']['settlement']['status']} UI=${controller.receiptNoticeFor(id) ?? controller.errorMessage ?? 'sucesso'}');
      repo.dropReply = false;
      sync.fail = false;
      if (mode != 'before') {
        await repo.confirmReceipt(settlement: settlement, transactionId: 'settlement_payment_$id', receiverWalletId: 'principal');
        expect(repo.last!['result']['idempotent'], true);
        if (mode != 'lost') await controller.loadSettlements(walletId: id);
        if (controller.completedSettlements.isNotEmpty || mode == 'sync') {
          expect(controller.completedSettlements.single.id, id);
        }
        if (mode == 'lost') expect(controller.isReceiptUnknown(settlement), true);
      }
      for (final (actor, actorToken) in [('payer', payerToken), ('receiver', token)]) {
        final reopenedAuth = MockFirebaseAuth(mockUser: MockUser(uid: actor == 'payer' ? payer : receiver), signedIn: true);
        final reopenedRepo = EmulatorReceiptRepository(actorToken, firestore: firestore, auth: reopenedAuth);
        final reopened = BalanceSettlementController(repository: reopenedRepo, settleBalanceUseCase: SettleBalanceUseCase(
          paymentService: SettlementPaymentService(transactionRepository: tx, settlementRepository: reopenedRepo), synchronizer: sync));
        addTearDown(reopened.dispose);
        await reopened.loadSettlements(walletId: id);
        if (mode == 'lost') {
          final status = await reopenedRepo.getReceiptStatus(walletId: id, settlementId: id, receiverWalletId: 'principal');
          expect(status.status, 'settled');
          expect(status.destinationMatches, actor == 'receiver' ? true : null);
          if (actor == 'receiver') expect(reopened.receiptNoticeFor(id), 'Recebimento confirmado no servidor.');
          expect(reopenedRepo.confirmations, 0);
        }
        debugPrint('A01 $mode reopen $actor=${reopenedRepo.lastReadStatus} UI=${reopened.errorMessage}');
        if (reopenedRepo.lastReadStatus == 200) {
          expect(reopened.settlements.single.status, mode == 'before' ? 'awaiting_confirmation' : 'settled');
        } else {
          expect(reopenedRepo.lastReadStatus, 403);
          expect(reopened.errorMessage, contains('Não foi possível carregar os acertos'));
        }
      }
      if (mode == 'lost') {
        final outsider = EmulatorReceiptRepository(await signIn('a01-normal-payer'), firestore: firestore, auth: auth);
        final otherMember = EmulatorReceiptRepository(await signIn('a01-other-member'), firestore: firestore, auth: auth);
        final unavailable = throwsA(isA<StateError>().having((e) => e.message, 'reason', 'settlement_status_unavailable'));
        await expectLater(outsider.getReceiptStatus(walletId: id, settlementId: id), unavailable);
        await expectLater(otherMember.getReceiptStatus(walletId: id, settlementId: id), unavailable);
        await expectLater(outsider.getReceiptStatus(walletId: 'a01-removed', settlementId: 'removed'), unavailable);
        await expectLater(repo.getReceiptStatus(walletId: 'a01-normal', settlementId: id), unavailable);
        final unauthenticated = EmulatorReceiptRepository('', firestore: firestore, auth: auth);
        await expectLater(unauthenticated.getReceiptStatus(walletId: id, settlementId: id), throwsStateError);
        expect((await repo.getReceiptStatus(walletId: id, settlementId: id, receiverWalletId: 'other')).destinationMatches, false);
      }
    }, skip: !enabled);
  }
}
