import 'purchase_item_model.dart';

class PurchaseModel {
  final String id;
  final String userId;
  final String walletId;

  /// Contexto de consumo da compra. Compras antigas podem não ter escopo.
  final String? scopeId;

  final String? merchantId;
  final String merchantName;

  final String financialCategory;
  final String financialSubcategory;

  final List<PurchaseItemModel> items;

  final double subtotal;
  final double discount;
  final double total;

  final DateTime purchaseDate;
  final DateTime createdAt;
  final DateTime updatedAt;

  const PurchaseModel({
    required this.id,
    required this.userId,
    required this.walletId,
    this.scopeId,
    this.merchantId,
    required this.merchantName,
    required this.financialCategory,
    required this.financialSubcategory,
    required this.items,
    required this.subtotal,
    required this.discount,
    required this.total,
    required this.purchaseDate,
    required this.createdAt,
    required this.updatedAt,
  });

  PurchaseModel copyWith({
    String? id,
    String? userId,
    String? walletId,
    String? scopeId,
    String? merchantId,
    String? merchantName,
    String? financialCategory,
    String? financialSubcategory,
    List<PurchaseItemModel>? items,
    double? subtotal,
    double? discount,
    double? total,
    DateTime? purchaseDate,
    DateTime? createdAt,
    DateTime? updatedAt,
  }) {
    return PurchaseModel(
      id: id ?? this.id,
      userId: userId ?? this.userId,
      walletId: walletId ?? this.walletId,
      scopeId: scopeId ?? this.scopeId,
      merchantId: merchantId ?? this.merchantId,
      merchantName: merchantName ?? this.merchantName,
      financialCategory: financialCategory ?? this.financialCategory,
      financialSubcategory: financialSubcategory ?? this.financialSubcategory,
      items: items ?? this.items,
      subtotal: subtotal ?? this.subtotal,
      discount: discount ?? this.discount,
      total: total ?? this.total,
      purchaseDate: purchaseDate ?? this.purchaseDate,
      createdAt: createdAt ?? this.createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
    );
  }

  Map<String, dynamic> toMap() {
    return {
      'id': id,
      'userId': userId,
      'walletId': walletId,
      'scopeId': scopeId,
      'merchantId': merchantId,
      'merchantName': merchantName,
      'financialCategory': financialCategory,
      'financialSubcategory': financialSubcategory,
      'items': items.map((item) => item.toMap()).toList(),
      'subtotal': subtotal,
      'discount': discount,
      'total': total,
      'purchaseDate': purchaseDate.toIso8601String(),
      'createdAt': createdAt.toIso8601String(),
      'updatedAt': updatedAt.toIso8601String(),
    };
  }

  factory PurchaseModel.fromMap(Map<String, dynamic> map) {
    return PurchaseModel(
      id: map['id'] ?? '',
      userId: map['userId'] ?? '',
      walletId: map['walletId'] ?? '',
      scopeId: _optionalText(map['scopeId']),
      merchantId: map['merchantId'],
      merchantName: map['merchantName'] ?? '',
      financialCategory: map['financialCategory'] ?? 'Sem categoria',
      financialSubcategory: map['financialSubcategory'] ?? 'Sem subcategoria',
      items: (map['items'] as List<dynamic>? ?? [])
          .map(
            (item) =>
                PurchaseItemModel.fromMap(Map<String, dynamic>.from(item)),
          )
          .toList(),
      subtotal: (map['subtotal'] ?? 0).toDouble(),
      discount: (map['discount'] ?? 0).toDouble(),
      total: (map['total'] ?? 0).toDouble(),
      purchaseDate: _dateTime(map['purchaseDate']),
      createdAt: _dateTime(map['createdAt']),
      updatedAt: _dateTime(map['updatedAt']),
    );
  }

  bool get hasItems => items.isNotEmpty;

  int get itemCount => items.length;

  static String? _optionalText(dynamic value) {
    final text = value?.toString().trim();
    return text == null || text.isEmpty ? null : text;
  }

  static DateTime _dateTime(dynamic value) {
    if (value is DateTime) {
      return value;
    }
    return DateTime.tryParse(value?.toString() ?? '') ??
        DateTime.fromMillisecondsSinceEpoch(0);
  }
}
