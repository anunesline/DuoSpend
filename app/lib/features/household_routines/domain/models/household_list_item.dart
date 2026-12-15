import '../../../../core/app_version/client_build.dart';
import 'household_list.dart';
import 'household_timestamp.dart';

enum HouseholdListItemStatus { pending, purchased }

class HouseholdListItem {
  final String id;
  final String listId;
  final String scopeId;
  final String displayName;
  final String identityKey;
  final HouseholdListItemStatus status;
  final DateTime createdAt;
  final String? createdBy;
  final DateTime updatedAt;
  final DateTime? completedAt;
  final String? completedBy;
  final num? quantity;
  final String? unit;
  final String? productId;
  final String? financialReferenceId;

  const HouseholdListItem({
    required this.id,
    required this.listId,
    required this.scopeId,
    required this.displayName,
    required this.identityKey,
    required this.status,
    required this.createdAt,
    this.createdBy,
    required this.updatedAt,
    this.completedAt,
    this.completedBy,
    this.quantity,
    this.unit,
    this.productId,
    this.financialReferenceId,
  });

  bool get isPurchased => status == HouseholdListItemStatus.purchased;

  HouseholdListItem markPurchased({
    required DateTime at,
    String? by,
    String? financialReferenceId,
  }) =>
      HouseholdListItem(
        id: id,
        listId: listId,
        scopeId: scopeId,
        displayName: displayName,
        identityKey: identityKey,
        status: HouseholdListItemStatus.purchased,
        createdAt: createdAt,
        createdBy: createdBy,
        updatedAt: at,
        completedAt: at,
        completedBy: by,
        quantity: quantity,
        unit: unit,
        productId: productId,
        financialReferenceId:
            financialReferenceId ?? this.financialReferenceId,
      );

  HouseholdListItem markPending(DateTime at) => HouseholdListItem(
        id: id,
        listId: listId,
        scopeId: scopeId,
        displayName: displayName,
        identityKey: identityKey,
        status: HouseholdListItemStatus.pending,
        createdAt: createdAt,
        createdBy: createdBy,
        updatedAt: at,
        quantity: quantity,
        unit: unit,
        productId: productId,
        financialReferenceId: financialReferenceId,
      );

  HouseholdListItem edit({
    required String displayName,
    required String identityKey,
    num? quantity,
    String? unit,
    String? productId,
    required DateTime updatedAt,
  }) =>
      HouseholdListItem(
        id: id,
        listId: listId,
        scopeId: scopeId,
        displayName: displayName,
        identityKey: identityKey,
        status: status,
        createdAt: createdAt,
        createdBy: createdBy,
        updatedAt: updatedAt,
        completedAt: completedAt,
        completedBy: completedBy,
        quantity: quantity,
        unit: unit,
        productId: productId ?? this.productId,
        financialReferenceId: financialReferenceId,
      );

  Map<String, dynamic> toMap() => {
        'id': id,
        'listId': listId,
        'scopeId': scopeId,
        'displayName': displayName,
        'identityKey': identityKey,
        'status': status.name,
        'createdAt': HouseholdTimestamp.encodeCreatedAt(createdAt),
        'createdBy': createdBy,
        'updatedAt': HouseholdTimestamp.encodeUpdatedAt(updatedAt),
        'completedAt': completedAt?.toIso8601String(),
        'completedBy': completedBy,
        'quantity': quantity,
        'unit': unit,
        'productId': productId,
        'financialReferenceId': financialReferenceId,
        'clientBuild': kOrbitClientBuild,
      };

  factory HouseholdListItem.fromMap(Map<String, dynamic> map) {
    final times = HouseholdTimestamp.readPair(
      map['createdAt'],
      map['updatedAt'],
    );
    return HouseholdListItem(
        id: map['id']?.toString() ?? '',
        listId: map['listId']?.toString() ?? '',
        scopeId: map['scopeId']?.toString() ?? '',
        displayName: map['displayName']?.toString() ?? map['name']?.toString() ?? '',
        identityKey: map['identityKey']?.toString() ??
            HouseholdListItemIdentity.normalize(
              map['displayName']?.toString() ?? map['name']?.toString() ?? '',
            ),
        status: HouseholdListItemStatus.values.firstWhere(
          (value) => value.name == map['status']?.toString(),
          orElse: () => HouseholdListItemStatus.pending,
        ),
        createdAt: times.createdAt,
        createdBy: map['createdBy']?.toString(),
        updatedAt: times.updatedAt,
        completedAt: householdListDateFromValue(map['completedAt']),
        completedBy: map['completedBy']?.toString(),
        quantity: map['quantity'] as num?,
        unit: map['unit']?.toString(),
        productId: map['productId']?.toString(),
        financialReferenceId: map['financialReferenceId']?.toString(),
      );
  }
}

class HouseholdListItemPurchaseEvent {
  final String id;
  final String itemId;
  final String listId;
  final String scopeId;
  final String displayName;
  final String identityKey;
  final DateTime purchasedAt;
  final String? purchasedBy;
  final String? source;
  final String? sourceReferenceId;

  /// Set on a reversal event: the purchase event it cancels (A02/1B).
  final String? revertsEventId;

  static const reversalSource = 'reverted';

  /// Deterministic id of the reversal of [purchaseEventId]: one per purchase.
  static String reversalIdFor(String purchaseEventId) =>
      'reverted_$purchaseEventId';

  /// Deterministic id of the purchase of list item [listItemId] by financial
  /// transaction [transactionId]; the rules rebuild it to tie item and event.
  static String financialIdFor({
    required String transactionId,
    required String listItemId,
  }) => 'financial:$transactionId:$listItemId';

  const HouseholdListItemPurchaseEvent({
    required this.id,
    required this.itemId,
    required this.listId,
    required this.scopeId,
    required this.displayName,
    required this.identityKey,
    required this.purchasedAt,
    this.purchasedBy,
    this.source,
    this.sourceReferenceId,
    this.revertsEventId,
  });

  bool get isReversal => source == reversalSource;

  Map<String, dynamic> toMap() => {
        'id': id,
        'itemId': itemId,
        'listId': listId,
        'scopeId': scopeId,
        'displayName': displayName,
        'identityKey': identityKey,
        'purchasedAt': purchasedAt.toIso8601String(),
        'purchasedBy': purchasedBy,
        'source': source,
        'sourceReferenceId': sourceReferenceId,
        'clientBuild': kOrbitClientBuild,
        if (revertsEventId != null) 'revertsEventId': revertsEventId,
      };

  factory HouseholdListItemPurchaseEvent.fromMap(Map<String, dynamic> map) =>
      HouseholdListItemPurchaseEvent(
        id: map['id']?.toString() ?? '',
        itemId: map['itemId']?.toString() ?? '',
        listId: map['listId']?.toString() ?? '',
        scopeId: map['scopeId']?.toString() ?? '',
        displayName: map['displayName']?.toString() ?? '',
        identityKey: map['identityKey']?.toString() ?? '',
        purchasedAt: householdListDateFromValue(map['purchasedAt']) ?? DateTime.now(),
        purchasedBy: map['purchasedBy']?.toString(),
        source: map['source']?.toString(),
        sourceReferenceId: map['sourceReferenceId']?.toString(),
        revertsEventId: map['revertsEventId']?.toString(),
      );

  /// Purchase history as it stands: reversal events and the purchases they
  /// cancel are removed. The stored history itself stays append-only.
  static List<HouseholdListItemPurchaseEvent> effective(
    Iterable<HouseholdListItemPurchaseEvent> events,
  ) {
    final all = events.toList();
    final reverted = {
      for (final event in all)
        if (event.isReversal && event.revertsEventId != null)
          event.revertsEventId!,
    };
    return all
        .where((event) => !event.isReversal && !reverted.contains(event.id))
        .toList();
  }
}

class HouseholdListItemIdentity {
  const HouseholdListItemIdentity._();

  static String normalize(String value) => value
      .trim()
      .toLowerCase()
      .replaceAll(RegExp(r'\s+'), ' ');
}
