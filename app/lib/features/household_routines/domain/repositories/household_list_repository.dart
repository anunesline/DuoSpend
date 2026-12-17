import '../models/household_list.dart';
import '../models/household_list_item.dart';

abstract class HouseholdListRepository {
  Future<void> saveList(HouseholdList list);
  Future<HouseholdList?> getListById(String listId);
  Future<List<HouseholdList>> getListsByScope(
    String scopeId, {
    bool includeArchived = false,
  });
  Future<void> deleteList(String listId);
  Future<void> shareListWithScope({
    required HouseholdList list,
    required String targetScopeId,
  });

  Future<void> saveItem(HouseholdListItem item);
  Future<void> deleteItem(String itemId);
  Future<List<HouseholdListItem>> getItemsByList(String listId);
  Future<void> markItemPurchased({
    required HouseholdListItem item,
    required HouseholdListItemPurchaseEvent event,
  });
  Future<bool> markItemPurchasedFromFinancialTransaction({
    required HouseholdListItem item,
    required HouseholdListItemPurchaseEvent event,
  });
  Future<List<HouseholdListItemPurchaseEvent>> getPurchaseEvents({
    required String scopeId,
    String? identityKey,
  });
  Future<List<HouseholdListItemPurchaseEvent>> getPurchaseEventsByList({
    required String scopeId,
    required String listId,
  });
}

/// Optional capability: un-checks a purchased item and appends its reversal
/// in one atomic write. The reversal id is derived from the purchase id, so
/// at most one reversal exists per purchase even when two devices un-check
/// at the same time.
abstract class HouseholdPurchaseReversalStore {
  /// Returns false when the purchase was already reverted (the item is still
  /// saved as pending and no second event is written).
  Future<bool> revertPurchase({
    required HouseholdListItem item,
    required HouseholdListItemPurchaseEvent reversal,
  });
}
