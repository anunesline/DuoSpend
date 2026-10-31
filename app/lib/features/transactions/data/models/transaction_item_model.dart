import '../../domain/purchase/models/item_consumption.dart';

class TransactionItemModel {
  final String id;
  final String transactionId;
  final String? productId;
  /// Optional global catalog identity. Legacy items keep these fields null.
  final String? canonicalProductId;
  final String? variantId;
  final String? merchantId;

  final String name;
  final String brand;
  final double quantity;
  final String unit;
  final double unitPrice;
  final double totalPrice;

  /// Código de barras confirmado pelo usuário; nunca é o cProd fiscal.
  final String? barcode;

  /// Código impresso no documento fiscal, sem semântica de GTIN/EAN.
  final String? printedCode;

  /// Desconto próprio do item, quando a origem o fornece estruturalmente.
  final double? discount;

  final String taxonomyId;

  // Classificação financeira/contextual
  final String category;
  final String subcategory;

  // Classificação real do produto
  final String productCategoryId;
  final String productCategoryName;

  final List<ItemConsumption> consumptions;

  final DateTime createdAt;

  const TransactionItemModel({
    required this.id,
    required this.transactionId,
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
    required this.category,
    required this.subcategory,
    required this.productCategoryId,
    required this.productCategoryName,
    this.consumptions = const [],
    required this.createdAt,
  });

  bool get hasConsumptionData => consumptions.isNotEmpty;

  List<String> get consumerIds => consumptions
      .map((consumption) => consumption.consumerId)
      .where((id) => id.isNotEmpty)
      .toSet()
      .toList();

  TransactionItemModel copyWith({
    String? transactionId,
    String? productId,
    String? canonicalProductId,
    String? variantId,
    String? merchantId,
    String? barcode,
    String? printedCode,
    double? discount,
    List<ItemConsumption>? consumptions,
  }) {
    return TransactionItemModel(
      id: id,
      transactionId: transactionId ?? this.transactionId,
      productId: productId ?? this.productId,
      canonicalProductId: canonicalProductId ?? this.canonicalProductId,
      variantId: variantId ?? this.variantId,
      merchantId: merchantId ?? this.merchantId,
      name: name,
      brand: brand,
      quantity: quantity,
      unit: unit,
      unitPrice: unitPrice,
      totalPrice: totalPrice,
      barcode: barcode ?? this.barcode,
      printedCode: printedCode ?? this.printedCode,
      discount: discount ?? this.discount,
      taxonomyId: taxonomyId,
      category: category,
      subcategory: subcategory,
      productCategoryId: productCategoryId,
      productCategoryName: productCategoryName,
      consumptions: consumptions ?? this.consumptions,
      createdAt: createdAt,
    );
  }

  Map<String, dynamic> toMap() {
    return {
      'id': id,
      'transactionId': transactionId,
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
      'category': category,
      'subcategory': subcategory,
      'productCategoryId': productCategoryId,
      'productCategoryName': productCategoryName,
      'consumptions': consumptions
          .map((consumption) => consumption.toMap())
          .toList(),
      'createdAt': createdAt.toIso8601String(),
    };
  }

  factory TransactionItemModel.fromMap(Map<String, dynamic> map) {
    return TransactionItemModel(
      id: map['id'] ?? '',
      transactionId: map['transactionId'] ?? '',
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
      category: map['category'] ?? 'Sem categoria',
      subcategory: map['subcategory'] ?? 'Sem subcategoria',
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
      createdAt: DateTime.parse(map['createdAt']),
    );
  }
}
