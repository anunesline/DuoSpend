import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:firebase_auth/firebase_auth.dart';

import '../models/balance_settlement_model.dart';

typedef SettlementRecoveryCallable = Future<Map<String, dynamic>> Function(
  String name, Map<String, dynamic> payload);

class BalanceSettlementRepository {
  static final _declarationRevisions = Expando<int>();

  final FirebaseAuth _auth;
  final SettlementRecoveryCallable? _recoveryCallable;
  String? get authenticatedUid => _auth.currentUser?.uid;

  Future<Map<String, dynamic>> _callRecovery(String name,
      Map<String, dynamic> payload) async {
    if (_recoveryCallable != null) return _recoveryCallable(name, payload);
    final response = await FirebaseFunctions.instance.httpsCallable(name).call(payload);
    return Map<String, dynamic>.from(response.data as Map);
  }

  Future<({String status, bool? destinationMatches})> getReceiptStatus({
    required String walletId,
    required String settlementId,
    String? receiverWalletId,
  }) async {
    _requireAuthenticatedUserId();
    final response = await FirebaseFunctions.instance
        .httpsCallable('getSettlementReceiptStatus').call({
          'walletId': walletId,
          'settlementId': settlementId,
          'receiverWalletId': ?receiverWalletId,
        });
    final data = Map<String, dynamic>.from(response.data as Map);
    if (data['settlementId'] != settlementId) throw const FormatException('Resposta de acerto inválida.');
    return (status: data['status'] as String, destinationMatches: data['destinationMatches'] as bool?);
  }

  Future<String> recoverPendingReconciliation(String walletId) async {
    final uid = _requireAuthenticatedUserId();
    final data = await _callRecovery('recoverSharedSettlementSource',
        {'walletId': walletId});
    if (authenticatedUid != uid) throw StateError('Sessão alterada.');
    if (data['requiresLegacyReconciliation'] == true) {
      final reconciliationId = data['reconciliationId']?.toString() ?? '';
      if (!reconciliationId.startsWith('$walletId:')) {
        throw const FormatException('Identidade de reconciliação inválida.');
      }
      final result = await _callRecovery('reconcileSettlementAmendment',
          {'reconciliationId': reconciliationId});
      if (authenticatedUid != uid) throw StateError('Sessão alterada.');
      final record = Map<String, dynamic>.from(result['reconciliation'] as Map);
      final status = record['status'];
      if (status != 'applied' && status != 'pending' && status != 'failed' &&
          status != 'superseded') {
        throw const FormatException('Estado legado de reconciliação inválido.');
      }
      return status as String;
    }
    final status = data['status'];
    if (status != 'applied' && status != 'notRequired' && status != 'pending' &&
        status != 'failed') {
      throw const FormatException('Estado de reconciliação inválido.');
    }
    return status as String;
  }

  BalanceSettlementRepository({
    FirebaseFirestore? firestore,
    FirebaseAuth? auth,
    this._recoveryCallable,
  }) : _auth = auth ?? FirebaseAuth.instance;

  BalanceSettlementModel _readSettlementSummary(Map data) {
    final summary = BalanceSettlementModel.fromMap(
      Map<String, dynamic>.from(data),
    );
    _declarationRevisions[summary] = (data['declarationRevision'] as num?)?.toInt() ?? 0;
    return summary;
  }

  Future<BalanceSettlementModel> _changeDeclaration(
    String callable,
    BalanceSettlementModel settlement,
    Map<String, dynamic> extra,
  ) async {
    final uid = _requireAuthenticatedUserId();
    final response = await FirebaseFunctions.instance.httpsCallable(callable).call({
      'walletId': settlement.walletId,
      'settlementId': settlement.id,
      'expectedRevision': _declarationRevisions[settlement] ?? 0,
      ...extra,
    });
    if (authenticatedUid != uid) throw StateError('Sessão alterada.');
    final row = (response.data as Map)['settlement'] as Map;
    if (row['id'] != settlement.id || row['walletId'] != settlement.walletId) {
      throw const FormatException('Resposta de acerto inválida.');
    }
    return _readSettlementSummary(row);
  }

  Future<void> saveSettlement(
    BalanceSettlementModel settlement,
  ) async {
    throw UnsupportedError('Acertos são criados exclusivamente pelo backend.');
  }

  Future<List<BalanceSettlementModel>> getSettlements({
    required String walletId,
  }) async {
    final uid = _requireAuthenticatedUserId();
    final normalizedWalletId = walletId.trim();
    if (normalizedWalletId.isEmpty) {
      throw ArgumentError.value(walletId, 'walletId');
    }
    final callable = FirebaseFunctions.instance.httpsCallable('listMySettlements');
    final rows = <BalanceSettlementModel>[];
    String? cursor;
    do {
      final result = await callable.call({
        'walletId': normalizedWalletId,
        'after': ?cursor,
      });
      if (authenticatedUid != uid) throw StateError('Sessão alterada.');
      final response = result.data as Map;
      rows.addAll((response['settlements'] as List).map((row) {
        return _readSettlementSummary(row as Map);
      }));
      final next = response['nextCursor'] as String?;
      if (next != null && next == cursor) {
        throw const FormatException('Cursor de acerto repetido.');
      }
      cursor = next;
    } while (cursor != null);
    rows.sort((a, b) => b.createdAt.compareTo(a.createdAt));
    return List.unmodifiable(rows);
  }

  // Legacy synchronizer needs the full projection, not the participant view.
  // It remains subject to existing Firestore Rules until migrated to backend.
  Future<List<BalanceSettlementModel>> getSettlementsForSynchronization({
    required String walletId,
  }) async {
    throw UnsupportedError('A reconciliação de acertos é exclusiva do backend.');
  }

  /// Retorna todos os acertos que ainda fazem parte
  /// do fluxo financeiro ativo.
  ///
  /// Inclui:
  /// - pending;
  /// - awaiting_confirmation.
  ///
  /// Acertos aguardando confirmação não podem ser ignorados,
  /// pois ainda não foram definitivamente concluídos.
  Future<List<BalanceSettlementModel>> getPendingSettlements({
    required String walletId,
  }) async {
    final settlements = await getSettlements(
      walletId: walletId,
    );

    return settlements
        .where(
          (settlement) =>
              settlement.isPending ||
              settlement.isAwaitingConfirmation,
        )
        .toList(growable: false);
  }

  Future<List<BalanceSettlementModel>> getCompletedSettlements({
    required String walletId,
  }) async {
    final settlements = await getSettlements(
      walletId: walletId,
    );

    return settlements
        .where((settlement) => settlement.isSettled)
        .toList(growable: false);
  }

  /// Registra que o membro devedor informou ter realizado
  /// o pagamento.
  ///
  /// O usuário autenticado precisa ser o fromMemberId
  /// do acerto.
  Future<BalanceSettlementModel> declarePayment({
    required BalanceSettlementModel settlement,
    required String payerWalletId,
    DateTime? declaredAt,
    String? notes,
  }) async {
    return _changeDeclaration('declareSettlementPayment', settlement, {
      'payerWalletId': payerWalletId.trim(),
      'notes': ?notes,
    });
  }

  /// Cancela a declaração de pagamento antes que
  /// o credor confirme o recebimento.
  ///
  /// Somente o membro devedor que informou o pagamento
  /// pode cancelar essa declaração.
  Future<BalanceSettlementModel> cancelPaymentDeclaration({
    required BalanceSettlementModel settlement,
  }) async {
    return _changeDeclaration(
      'cancelSettlementPaymentDeclaration', settlement, const {},
    );
  }

  /// Confirma que o membro credor recebeu o pagamento.
  ///
  /// O usuário autenticado precisa ser o toMemberId
  /// do acerto.
  ///
  /// O transactionId identifica a transação financeira
  /// criada para representar o pagamento no histórico.
  Future<BalanceSettlementModel> confirmReceipt({
    required BalanceSettlementModel settlement,
    required String transactionId,
    required String receiverWalletId,
    DateTime? confirmedAt,
    String? notes,
  }) async {
    _requireAuthenticatedUserId();
    final normalizedTransactionId = transactionId.trim();
    final normalizedReceiverWalletId = receiverWalletId.trim();

    if (normalizedTransactionId.isEmpty) {
      throw ArgumentError.value(
        transactionId,
        'transactionId',
        'O ID da transação do acerto não pode ficar vazio.',
      );
    }

    if (normalizedReceiverWalletId.isEmpty) {
      throw ArgumentError.value(
        receiverWalletId,
        'receiverWalletId',
        'A carteira que recebeu o pagamento não pode ficar vazia.',
      );
    }

    final confirmationDate = confirmedAt ?? DateTime.now();
    final result = await FirebaseFunctions.instance
        .httpsCallable('confirmSettlementReceipt')
        .call({
          'settlementWalletId': settlement.walletId.trim(),
          'settlementId': settlement.id.trim(),
          'transactionId': normalizedTransactionId,
          'receiverWalletId': normalizedReceiverWalletId,
          'expectedDeclarationRevision': _declarationRevisions[settlement] ?? 0,
          'confirmedAt': confirmationDate.toIso8601String(),
          'notes': notes,
        });
    final data = Map<String, dynamic>.from(result.data as Map);
    return _readSettlementSummary(data['settlement'] as Map);
  }

  /// Mantido temporariamente para compatibilidade
  /// com o fluxo anterior.
  ///
  /// O novo fluxo deve utilizar declarePayment()
  /// e confirmReceipt().
  Future<void> markAsSettled({
    required BalanceSettlementModel settlement,
    DateTime? settledAt,
    String? notes,
  }) async {
    throw UnsupportedError('Acertos liquidados são imutáveis no cliente.');
  }

  Future<void> deleteSettlement({
    required String walletId,
    required String settlementId,
  }) async {
    throw UnsupportedError('O histórico de acertos não pode ser excluído pelo cliente.');
  }

  String _requireAuthenticatedUserId() {
    final userId = _auth.currentUser?.uid.trim();

    if (userId == null || userId.isEmpty) {
      throw StateError(
        'É necessário estar autenticado para acessar os acertos.',
      );
    }

    return userId;
  }

}
