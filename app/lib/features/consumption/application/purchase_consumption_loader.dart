import '../../auth/data/repositories/user_repository.dart';
import '../../home/data/models/wallet_model.dart';
import '../../home/data/repositories/wallet_repository.dart';
import '../../household_routines/domain/services/household_scope_id.dart';
import '../../transactions/data/models/transaction_model.dart';
import '../../transactions/domain/purchase/models/purchase_model.dart';
import '../../transactions/domain/purchase/models/purchase_item_model.dart';
import '../../transactions/domain/purchase/repositories/purchase_repository.dart';

/// Presentation context for the persisted purchase; no duplicate item storage.
class PurchaseConsumptionData {
  const PurchaseConsumptionData({
    required this.purchase,
    required this.scopeId,
    required this.members,
    this.walletName,
    this.wallet,
    this.availableWallets = const [],
  });

  final PurchaseModel purchase;
  final String scopeId;
  final String? walletName;
  final WalletModel? wallet;
  final List<WalletModel> availableWallets;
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
      profiles = await users.getWalletProfileSummaries(wallet, ids);
    } catch (_) {
      // Missing profile/photo does not prevent assigning to verified members.
    }
    return PurchaseConsumptionData(
      purchase: purchase,
      walletName: wallet.name,
      wallet: wallet,
      availableWallets: await _availableWallets(
        currentUserId: currentUserId,
        current: wallet,
      ),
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

  /// Resolves the rich purchase when it exists and otherwise builds a
  /// presentation-only view from the transaction. The fallback is never
  /// persisted and therefore cannot create consumption history.
  Future<PurchaseConsumptionData> loadForDetail({
    required TransactionModel transaction,
    required String currentUserId,
  }) async {
    try {
      return await load(transaction: transaction, currentUserId: currentUserId);
    } catch (_) {
      final wallet = await wallets.getWalletById(transaction.walletId);
      if (wallet == null || !wallet.hasMember(currentUserId)) rethrow;
      final scopeId = HouseholdScopeId.forContext(
        currentUserId: currentUserId,
        isShared: wallet.isShared,
        memberIds: wallet.memberIds,
      );
      final memberIds = wallet.memberIds.toSet().toList()..sort();
      Map<String, UserProfileSummary> profiles = const {};
      try {
        profiles = await users.getWalletProfileSummaries(wallet, memberIds);
      } catch (_) {}
      final purchaseId = transaction.isInstallment
          ? transaction.installmentGroupId?.trim()
          : transaction.id;
      final resolvedId = purchaseId == null || purchaseId.isEmpty
          ? transaction.id
          : purchaseId;
      final items = transaction.items
          .map(
            (item) => PurchaseItemModel(
              id: item.id,
              purchaseId: resolvedId,
              productId: item.productId,
              canonicalProductId: item.canonicalProductId,
              variantId: item.variantId,
              merchantId: item.merchantId,
              name: item.name,
              brand: item.brand,
              quantity: item.quantity,
              unit: item.unit,
              unitPrice: item.unitPrice,
              totalPrice: item.totalPrice,
              barcode: item.barcode,
              printedCode: item.printedCode,
              discount: item.discount,
              taxonomyId: item.taxonomyId,
              financialCategory: item.category,
              financialSubcategory: item.subcategory,
              productCategoryId: item.productCategoryId,
              productCategoryName: item.productCategoryName,
              consumptions: item.consumptions,
              createdAt: item.createdAt,
            ),
          )
          .toList(growable: false);
      return PurchaseConsumptionData(
        purchase: PurchaseModel(
          id: resolvedId,
          userId: transaction.createdByUserId ?? '',
          walletId: transaction.walletId,
          scopeId: scopeId,
          merchantName: transaction.description,
          financialCategory: transaction.category,
          financialSubcategory: transaction.subcategory,
          items: items,
          subtotal: items.isEmpty
              ? transaction.value
              : items.fold(0, (sum, item) => sum + item.totalPrice),
          discount: 0,
          total: transaction.value,
          purchaseDate: transaction.date,
          createdAt: transaction.createdAt,
          updatedAt: transaction.createdAt,
        ),
        walletName: wallet.name,
        wallet: wallet,
        availableWallets: await _availableWallets(
          currentUserId: currentUserId,
          current: wallet,
        ),
        scopeId: scopeId,
        members: List.unmodifiable([
          for (final id in memberIds)
            profiles[id] ??
                UserProfileSummary(
                  userId: id,
                  displayName: id == currentUserId ? 'Você' : 'Parceiro',
                ),
        ]),
      );
    }
  }

  Future<List<WalletModel>> _availableWallets({
    required String currentUserId,
    required WalletModel current,
  }) async {
    try {
      final loaded = await wallets.getAllUserWallets();
      final authorized = loaded
          .where(
            (wallet) => wallet.isShared
                ? wallet.hasMember(currentUserId)
                : wallet.isOwner(currentUserId),
          )
          .toList(growable: true);
      if (!authorized.any((wallet) => wallet.id == current.id)) {
        authorized.add(current);
      }
      return List.unmodifiable(authorized);
    } catch (_) {
      return List.unmodifiable([current]);
    }
  }
}
