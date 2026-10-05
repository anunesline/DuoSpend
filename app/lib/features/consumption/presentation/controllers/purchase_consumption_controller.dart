import '../../../household_routines/domain/services/household_scope_id.dart';
import '../../../transactions/domain/purchase/models/item_consumption.dart';
import '../../../transactions/domain/purchase/models/purchase_item_model.dart';
import '../../../transactions/domain/purchase/models/purchase_model.dart';

/// An in-memory draft. Only [editedAssignments] is passed to persistence after
/// the user explicitly confirms; the purchase and financial data stay intact.
class PurchaseConsumptionController {
  final PurchaseModel purchase;
  final String scopeId;
  final List<String> memberIds;
  late final List<PurchaseItemModel> _items;

  PurchaseConsumptionController({
    required this.purchase,
    required this.scopeId,
    required List<String> memberIds,
  }) : memberIds = List.unmodifiable(
         memberIds
             .map((id) => id.trim())
             .where(HouseholdScopeId.members(scopeId).contains)
             .where((id) => id.isNotEmpty)
             .toSet(),
       ) {
    _items = [
      for (final item in purchase.items)
        item.copyWith(consumptions: List.unmodifiable(item.consumptions)),
    ];
    if (isSolo) {
      for (var index = 0; index < _items.length; index++) {
        final item = _items[index];
        if (item.consumptions.isEmpty && canEditItem(item.id)) {
          _items[index] = item.copyWith(
            consumptions: List.unmodifiable([
              ItemConsumption(consumerId: this.memberIds.single, percentage: 1),
            ]),
          );
        }
      }
    }
  }

  List<PurchaseItemModel> get items => List.unmodifiable(_items);

  bool get isSolo => scopeId.startsWith('user:') && memberIds.length == 1;

  bool get canSelectBoth =>
      scopeId.startsWith('household:') && memberIds.length == 2;

  /// Legacy items without a unique ID remain visible but cannot be targeted
  /// safely for a consumption-only update.
  bool canEditItem(String itemId) =>
      memberIds.isNotEmpty &&
      itemId.trim().isNotEmpty &&
      _items.where((item) => item.id == itemId).length == 1;

  bool get hasChanges => editedAssignments.isNotEmpty;

  Map<String, List<ItemConsumption>> get editedAssignments {
    final changed = <String, List<ItemConsumption>>{};
    for (var index = 0; index < _items.length; index++) {
      final item = _items[index];
      if (canEditItem(item.id) &&
          !_sameAssignments(
            item.consumptions,
            purchase.items[index].consumptions,
          )) {
        changed[item.id] = List.unmodifiable(item.consumptions);
      }
    }
    return Map.unmodifiable(changed);
  }

  List<String> selectedMemberIds(String itemId) => List.unmodifiable(
    _item(itemId).consumptions.map((entry) => entry.consumerId).toSet(),
  );

  /// False also for legacy assignments whose percentages or membership are
  /// unknown. Their original data is preserved until an explicit selection.
  bool isAssigned(String itemId) => _hasValidAssignment(_item(itemId));

  void selectMember(String itemId, String memberId) {
    if (!memberIds.contains(memberId)) {
      throw ArgumentError.value(
        memberId,
        'memberId',
        'Membro fora do contexto',
      );
    }
    final index = _editableIndex(itemId);
    final existing = _items[index].consumptions;
    if (_hasValidAssignment(_items[index]) &&
        existing.length == 1 &&
        existing.single.consumerId == memberId) {
      return;
    }
    _items[index] = _items[index].copyWith(
      consumptions: List.unmodifiable([
        ItemConsumption(consumerId: memberId, percentage: 1),
      ]),
    );
  }

  void selectBoth(String itemId) {
    final consumptions = sharesForBoth(itemId);
    final index = _editableIndex(itemId);
    final current = _items[index];
    if (_isBoth(current)) return;

    _items[index] = current.copyWith(consumptions: consumptions);
  }

  /// The prospective shares shown by the selector match the shares applied by
  /// [selectBoth], including a custom persisted distribution.
  List<ItemConsumption> sharesForBoth(String itemId) {
    if (!canSelectBoth) {
      throw StateError('Ambos exige dois membros do contexto compartilhado.');
    }
    final index = _editableIndex(itemId);
    final current = _items[index];
    if (_isBoth(current)) return List.unmodifiable(current.consumptions);

    final original = purchase.items[index];
    // A persisted 70/30 (including its provenance) must survive selecting a
    // single member and then returning to "Ambos" before saving.
    if (_isBoth(original)) return List.unmodifiable(original.consumptions);
    return ItemConsumption.equallyBetween(memberIds[0], memberIds[1]);
  }

  PurchaseConsumptionSummary get summary {
    final values = {for (final id in memberIds) id: 0.0};
    final proportions = {for (final id in memberIds) id: 0.0};
    final quantities = {for (final id in memberIds) id: <String, double>{}};
    var unassignedValue = 0.0;
    var unassignedItemCount = 0;

    for (final item in _items) {
      if (!_hasValidAssignment(item)) {
        unassignedItemCount++;
        if (item.totalPrice.isFinite && item.totalPrice >= 0) {
          unassignedValue += item.totalPrice;
        }
        continue;
      }
      for (final entry in item.consumptions) {
        final percentage = entry.percentage!;
        final memberId = entry.consumerId;
        values[memberId] = values[memberId]! + item.totalPrice * percentage;
        proportions[memberId] = proportions[memberId]! + percentage;
        final unit = item.unit.trim();
        quantities[memberId]![unit] =
            (quantities[memberId]![unit] ?? 0) + item.quantity * percentage;
      }
    }

    return PurchaseConsumptionSummary(
      members: {
        for (final id in memberIds)
          id: MemberConsumptionSummary(
            value: values[id]!,
            quantitiesByUnit: quantities[id]!,
            equivalentItemCount: proportions[id]!,
          ),
      },
      unassignedValue: unassignedValue,
      unassignedItemCount: unassignedItemCount,
    );
  }

  PurchaseItemModel _item(String itemId) => _items.firstWhere(
    (item) => item.id == itemId,
    orElse: () =>
        throw ArgumentError.value(itemId, 'itemId', 'Item inexistente'),
  );

  int _editableIndex(String itemId) {
    if (!canEditItem(itemId)) {
      throw StateError(
        'O item não possui identidade única ou contexto válido.',
      );
    }
    return _items.indexWhere((item) => item.id == itemId);
  }

  bool _isBoth(PurchaseItemModel item) =>
      _hasValidAssignment(item) &&
      item.consumptions.length == 2 &&
      item.consumptions.every((entry) => memberIds.contains(entry.consumerId));

  bool _hasValidAssignment(PurchaseItemModel item) {
    if (item.consumptions.isEmpty ||
        !item.totalPrice.isFinite ||
        item.totalPrice < 0 ||
        !item.quantity.isFinite ||
        item.quantity < 0) {
      return false;
    }
    final consumers = <String>{};
    var totalPercentage = 0.0;
    for (final entry in item.consumptions) {
      final percentage = entry.percentage;
      if (!memberIds.contains(entry.consumerId) ||
          !consumers.add(entry.consumerId) ||
          percentage == null ||
          !percentage.isFinite ||
          percentage < 0 ||
          percentage > 1) {
        return false;
      }
      totalPercentage += percentage;
    }
    return (totalPercentage - 1).abs() < 0.000001;
  }

  static bool _sameAssignments(
    List<ItemConsumption> left,
    List<ItemConsumption> right,
  ) {
    if (left.length != right.length) return false;
    for (var index = 0; index < left.length; index++) {
      final a = left[index];
      final b = right[index];
      if (identical(a, b)) continue;
      if (a.consumerId != b.consumerId ||
          a.quantity != b.quantity ||
          a.percentage != b.percentage ||
          a.source != b.source ||
          a.confidence != b.confidence) {
        return false;
      }
    }
    return true;
  }
}

/// Read-only presentation values, calculated from the draft's ItemConsumption.
class PurchaseConsumptionSummary {
  final Map<String, MemberConsumptionSummary> members;
  final double unassignedValue;
  final int unassignedItemCount;

  PurchaseConsumptionSummary({
    required Map<String, MemberConsumptionSummary> members,
    required this.unassignedValue,
    required this.unassignedItemCount,
  }) : members = Map.unmodifiable(members);

  double get assignedValue =>
      members.values.fold(0, (total, member) => total + member.value);
}

class MemberConsumptionSummary {
  final double value;
  final Map<String, double> quantitiesByUnit;
  final double equivalentItemCount;

  MemberConsumptionSummary({
    required this.value,
    required Map<String, double> quantitiesByUnit,
    required this.equivalentItemCount,
  }) : quantitiesByUnit = Map.unmodifiable(quantitiesByUnit);
}
