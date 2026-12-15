import 'package:cloud_functions/cloud_functions.dart';

import '../../../../home/data/models/wallet_model.dart';
import '../../../data/repositories/balance_settlement_repository.dart';
import '../../../data/repositories/transaction_repository.dart';
import 'balance_engine.dart';

/// Processes a durable backend outbox entry. This client never reads or writes
/// settlement documents directly; a missing response cannot undo the source.
class BalanceSettlementSynchronizer {
  final Future<Map<String, dynamic>> Function(String walletId, String sourceKind, String sourceKey) _reconcile;

  BalanceSettlementSynchronizer({
    Future<Map<String, dynamic>> Function(String walletId, String sourceKind, String sourceKey)? reconcile,
    // Retained for source compatibility while existing callers migrate.
    TransactionRepository? transactionRepository,
    BalanceSettlementRepository? settlementRepository,
    BalanceEngine? balanceEngine,
  }) : _reconcile = reconcile ?? ((walletId, sourceKind, sourceKey) async {
          final response = await FirebaseFunctions.instance
              .httpsCallable('reconcileSharedSettlementSource')
              .call({'walletId': walletId, 'sourceKind': sourceKind, 'sourceKey': sourceKey});
          return Map<String, dynamic>.from(response.data as Map);
        });

  Future<String> synchronize({required String walletId, String? sourceKind,
    String? sourceKey, WalletModel? wallet}) async {
    final id = walletId.trim();
    if (id.isEmpty) throw ArgumentError.value(walletId, 'walletId');
    if (sourceKind == null && sourceKey == null) return 'notRequired';
    if (sourceKind == null || sourceKey == null) throw ArgumentError('Identidade incompleta.');
    final response = await _reconcile(id, sourceKind, sourceKey);
    final status = response['status'];
    if (status != 'applied' && status != 'notRequired') {
      throw StateError('Reconciliação de acertos ainda não concluída.');
    }
    return status as String;
  }
}
