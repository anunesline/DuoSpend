import '../../auth/data/repositories/user_repository.dart';
import '../../home/data/repositories/wallet_repository.dart';
import '../../household_routines/domain/services/household_scope_id.dart';
import '../../transactions/data/models/transaction_model.dart';
import '../../transactions/domain/purchase/models/purchase_model.dart';
import '../../transactions/domain/purchase/repositories/purchase_repository.dart';

/// Presentation context for the persisted purchase; no duplicate item storage.
class PurchaseConsumptionData {
  const PurchaseConsumptionData({
    required this.purchase,
    required this.scopeId,
    required this.members,
    this.walletName,
  });

  final PurchaseModel purchase;
  final String scopeId;
  final String? walletName;
  final List<UserProfileSummary> members;
}

class PurchaseConsumptionLoader {
  const PurchaseConsumptionLoader({
    required this.purchases,
    required this.wallets,
    required this.users,
  });

  final PurchaseRepository purchases;
  final WalletRepository wallets;
  final UserRepository users;

  Future<PurchaseConsumptionData> load({
    required TransactionModel transaction,
    required String currentUserId,
  }) async {
    // A purchase is recorded once, even when its payment has installments.
    final purchaseId = transaction.isInstallment
        ? transaction.installmentGroupId?.trim()
        : transaction.id;
    if (purchaseId == null || purchaseId.isEmpty) {
      throw StateError('Esta transação não possui uma compra identificada.');
    }
    final wallet = await wallets.getWalletById(transaction.walletId);
    if (wallet == null ||
        wallet.id != transaction.walletId ||
        !wallet.hasMember(currentUserId)) {
      throw StateError('O contexto desta compra não está mais disponível.');
    }
    final walletScope = HouseholdScopeId.forContext(
      currentUserId: currentUserId,
      isShared: wallet.isShared,
      memberIds: wallet.memberIds,
    );
    // Old purchases can use their real wallet membership for this editor.
    // This does not backfill or relabel legacy price observations.
    final purchase = await purchases.getPurchaseByContext(
      purchaseId: purchaseId,
      walletId: transaction.walletId,
      scopeId: walletScope,
      allowLegacy: true,
    );
    if (purchase == null) {
      throw StateError(
        'Os itens desta compra não estão disponíveis neste usuário. '
        'Abra pelo usuário que registrou a compra.',
      );
    }
    if (purchase.walletId != transaction.walletId ||
        (!wallet.isShared &&
            purchase.userId.isNotEmpty &&
            purchase.userId != currentUserId)) {
      throw StateError('Não foi possível confirmar o contexto desta compra.');
    }
    final scopeId = purchase.scopeId ?? walletScope;
    if (scopeId != walletScope) {
      throw StateError('Os membros do contexto mudaram desde esta compra.');
    }
    final ids = HouseholdScopeId.members(scopeId).toList()
      ..sort(
        (a, b) => a == currentUserId
            ? -1
            : b == currentUserId
            ? 1
            : a.compareTo(b),
      );
    Map<String, UserProfileSummary> profiles = const {};
    try {
      profiles = await users.getUserProfileSummaries(ids);
    } catch (_) {
      // Missing profile/photo does not prevent assigning to verified members.
    }
    return PurchaseConsumptionData(
      purchase: purchase,
      walletName: wallet.name,
      scopeId: scopeId,
      members: List.unmodifiable([
        for (final id in ids)
          profiles[id] ??
              UserProfileSummary(
                userId: id,
                displayName: id == currentUserId ? 'Você' : 'Parceiro',
              ),
      ]),
    );
  }
}
