import '../models/purchase_model.dart';
import '../models/item_consumption.dart';

abstract class PurchaseRepository {
  Future<void> savePurchase(PurchaseModel purchase);

  Future<PurchaseModel?> getPurchaseById(String purchaseId);

  /// Resolves a purchase through its logical identity and verified context.
  /// Legacy user-owned records are considered only when explicitly allowed.
  Future<PurchaseModel?> getPurchaseByContext({
    required String purchaseId,
    required String walletId,
    required String scopeId,
    bool allowLegacy = true,
  });

  /// Reads shared purchases from every authorized wallet in one logical scope.
  Future<List<PurchaseModel>> getPurchasesByScope({
    required String scopeId,
    DateTime? startDate,
    DateTime? endDate,
  });

  /// Confirms only the edited consumption assignments on an existing purchase.
  /// Financial transactions and all other purchase fields remain untouched.
  Future<PurchaseModel> updateItemConsumptions({
    required PurchaseModel original,
    required String scopeId,
    required Map<String, List<ItemConsumption>> assignments,
  });

  Future<List<PurchaseModel>> getPurchasesByWallet(String walletId);

  Future<List<PurchaseModel>> getPurchasesByMerchant(String merchantId);

  Future<List<PurchaseModel>> getPurchasesByDateRange({
    required String walletId,
    required DateTime startDate,
    required DateTime endDate,
  });

  Future<void> deletePurchase(String purchaseId);
}
