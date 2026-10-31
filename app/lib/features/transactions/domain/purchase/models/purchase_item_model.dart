import 'item_consumption.dart';

class PurchaseItemModel {
  final String id;
  final String purchaseId;
  final String? productId;
  /// Optional identity from the published universal catalog.
  ///
  /// It complements, and never replaces, the user's private [productId].
  final String? canonicalProductId;
  final String? variantId;
  final String? merchantId;

  final String name;
  final String brand;
  final double quantity;
  final String unit;
  final double unitPrice;
  final double totalPrice;
  final String? barcode;
  final String? printedCode;
  final double? discount;

  final String taxonomyId;

  final String financialCategory;
  final String financialSubcategory;

  final String productCategoryId;
  final String productCategoryName;

  final List<ItemConsumption> consumptions;

  final DateTime createdAt;

  const PurchaseItemModel({
    required this.id,
    required this.purchaseId,
    this.productId,
    this.canonicalProductId,
    this.variantId,
    this.merchantId,
    required this.name,
    required this.brand,
    required this.quantity,
    required this.unit,
    required this.unitPrice,
    required this.totalPrice,
    this.barcode,
    this.printedCode,
    this.discount,
    required this.taxonomyId,
    required this.financialCategory,
    required this.financialSubcategory,
    required this.productCategoryId,
    required this.productCategoryName,
    this.consumptions = const [],
    required this.createdAt,
  });

  bool get hasConsumptionData => consumptions.isNotEmpty;

  List<String> get consumerIds {
    return consumptions
        .map((consumption) => consumption.consumerId)
        .where((consumerId) => consumerId.isNotEmpty)
        .toSet()
        .toList();
  }

  PurchaseItemModel copyWith({
    String? id,
    String? purchaseId,
    String? productId,
    String? canonicalProductId,
    String? variantId,
    String? merchantId,
    String? name,
    String? brand,
    double? quantity,
    String? unit,
    double? unitPrice,
    double? totalPrice,
    String? barcode,
    bool clearBarcode = false,
    String? printedCode,
    double? discount,
    String? taxonomyId,
    String? financialCategory,
    String? financialSubcategory,
    String? productCategoryId,
    String? productCategoryName,
    List<ItemConsumption>? consumptions,
    DateTime? createdAt,
  }) {
    return PurchaseItemModel(
      id: id ?? this.id,
      purchaseId: purchaseId ?? this.purchaseId,
      productId: productId ?? this.productId,
      canonicalProductId: canonicalProductId ?? this.canonicalProductId,
      variantId: variantId ?? this.variantId,
      merchantId: merchantId ?? this.merchantId,
      name: name ?? this.name,
      brand: brand ?? this.brand,
      quantity: quantity ?? this.quantity,
      unit: unit ?? this.unit,
      unitPrice: unitPrice ?? this.unitPrice,
      totalPrice: totalPrice ?? this.totalPrice,
      barcode: clearBarcode ? null : barcode ?? this.barcode,
      printedCode: printedCode ?? this.printedCode,
      discount: discount ?? this.discount,
      taxonomyId: taxonomyId ?? this.taxonomyId,
      financialCategory: financialCategory ?? this.financialCategory,
      financialSubcategory: financialSubcategory ?? this.financialSubcategory,
      productCategoryId: productCategoryId ?? this.productCategoryId,
      productCategoryName: productCategoryName ?? this.productCategoryName,
      consumptions: consumptions ?? this.consumptions,
      createdAt: createdAt ?? this.createdAt,
    );
  }

  Map<String, dynamic> toMap() {
    return {
      'id': id,
      'purchaseId': purchaseId,
      'productId': productId,
      'canonicalProductId': canonicalProductId,
      'variantId': variantId,
      'merchantId': merchantId,
      'name': name,
      'brand': brand,
      'quantity': quantity,
      'unit': unit,
      'unitPrice': unitPrice,
      'totalPrice': totalPrice,
      'barcode': barcode,
      'printedCode': printedCode,
      'discount': discount,
      'taxonomyId': taxonomyId,
      'financialCategory': financialCategory,
      'financialSubcategory': financialSubcategory,
      'productCategoryId': productCategoryId,
      'productCategoryName': productCategoryName,
      'consumptions': consumptions
          .map((consumption) => consumption.toMap())
          .toList(),
      'createdAt': createdAt.toIso8601String(),
    };
  }

  factory PurchaseItemModel.fromMap(Map<String, dynamic> map) {
    return PurchaseItemModel(
      id: map['id'] ?? '',
      purchaseId: map['purchaseId'] ?? '',
      productId: map['productId'],
      canonicalProductId: map['canonicalProductId']?.toString(),
      variantId: map['variantId']?.toString(),
      merchantId: map['merchantId'],
      name: map['name'] ?? '',
      brand: map['brand'] ?? '',
      quantity: (map['quantity'] ?? 0).toDouble(),
      unit: map['unit'] ?? 'un',
      unitPrice: (map['unitPrice'] ?? 0).toDouble(),
      totalPrice: (map['totalPrice'] ?? 0).toDouble(),
      barcode: map['barcode']?.toString(),
      printedCode: map['printedCode']?.toString(),
      discount: (map['discount'] as num?)?.toDouble(),
      taxonomyId: map['taxonomyId'] ?? '',
      financialCategory: map['financialCategory'] ?? 'Sem categoria',
      financialSubcategory: map['financialSubcategory'] ?? 'Sem subcategoria',
      productCategoryId: map['productCategoryId'] ?? '',
      productCategoryName: map['productCategoryName'] ?? '',
      consumptions:
          (map['consumptions'] as List<dynamic>?)
              ?.whereType<Map>()
              .map(
                (consumption) => ItemConsumption.fromMap(
                  Map<String, dynamic>.from(consumption),
                ),
              )
              .toList() ??
          const [],
      createdAt:
          DateTime.tryParse(map['createdAt']?.toString() ?? '') ??
          DateTime.fromMillisecondsSinceEpoch(0),
    );
  }
}
