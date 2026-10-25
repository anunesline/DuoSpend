enum CatalogReviewStatus { candidate, published, rejected }

class CatalogAlias {
  const CatalogAlias({required this.value, required this.normalizedValue});

  final String value;
  final String normalizedValue;

  Map<String, dynamic> toMap() => {
    'value': value,
    'normalizedValue': normalizedValue,
  };

  factory CatalogAlias.fromMap(Map<String, dynamic> map) => CatalogAlias(
    value: map['value']?.toString() ?? '',
    normalizedValue: map['normalizedValue']?.toString() ?? '',
  );
}

class CatalogProduct {
  const CatalogProduct({
    required this.id,
    required this.name,
    required this.normalizedName,
    required this.categoryId,
    required this.categoryName,
    this.aliases = const [],
    this.reviewStatus = CatalogReviewStatus.candidate,
    required this.createdAt,
    required this.updatedAt,
  });

  final String id;
  final String name;
  final String normalizedName;
  final String categoryId;
  final String categoryName;
  final List<CatalogAlias> aliases;
  final CatalogReviewStatus reviewStatus;
  final DateTime createdAt;
  final DateTime updatedAt;

  Map<String, dynamic> toMap() => {
    'id': id,
    'name': name,
    'normalizedName': normalizedName,
    'categoryId': categoryId,
    'categoryName': categoryName,
    'aliases': aliases.map((alias) => alias.toMap()).toList(),
    'reviewStatus': reviewStatus.name,
    'createdAt': createdAt.toIso8601String(),
    'updatedAt': updatedAt.toIso8601String(),
  };

  factory CatalogProduct.fromMap(Map<String, dynamic> map) => CatalogProduct(
    id: map['id']?.toString() ?? '',
    name: map['name']?.toString() ?? '',
    normalizedName: map['normalizedName']?.toString() ?? '',
    categoryId: map['categoryId']?.toString() ?? '',
    categoryName: map['categoryName']?.toString() ?? '',
    aliases: (map['aliases'] as List<dynamic>? ?? const [])
        .whereType<Map>()
        .map((value) => CatalogAlias.fromMap(Map<String, dynamic>.from(value)))
        .toList(growable: false),
    reviewStatus: _status(map['reviewStatus']),
    createdAt: _date(map['createdAt']),
    updatedAt: _date(map['updatedAt']),
  );

  static CatalogReviewStatus _status(dynamic value) => CatalogReviewStatus.values.firstWhere(
    (status) => status.name == value?.toString(),
    orElse: () => CatalogReviewStatus.candidate,
  );

  static DateTime _date(dynamic value) => DateTime.tryParse(value?.toString() ?? '') ?? DateTime.fromMillisecondsSinceEpoch(0);
}

class CatalogVariant {
  const CatalogVariant({
    required this.id,
    required this.canonicalProductId,
    required this.brand,
    required this.presentation,
    required this.nominalQuantity,
    required this.unit,
    this.barcode,
    this.aliases = const [],
    this.reviewStatus = CatalogReviewStatus.candidate,
    required this.createdAt,
    required this.updatedAt,
  });

  final String id;
  final String canonicalProductId;
  final String brand;
  final String presentation;
  final double? nominalQuantity;
  final String unit;
  final String? barcode;
  final List<CatalogAlias> aliases;
  final CatalogReviewStatus reviewStatus;
  final DateTime createdAt;
  final DateTime updatedAt;

  Map<String, dynamic> toMap() => {
    'id': id,
    'canonicalProductId': canonicalProductId,
    'brand': brand,
    'presentation': presentation,
    'nominalQuantity': nominalQuantity,
    'unit': unit,
    'barcode': barcode,
    'aliases': aliases.map((alias) => alias.toMap()).toList(),
    'reviewStatus': reviewStatus.name,
    'createdAt': createdAt.toIso8601String(),
    'updatedAt': updatedAt.toIso8601String(),
  };

  factory CatalogVariant.fromMap(Map<String, dynamic> map) => CatalogVariant(
    id: map['id']?.toString() ?? '',
    canonicalProductId: map['canonicalProductId']?.toString() ?? '',
    brand: map['brand']?.toString() ?? '',
    presentation: map['presentation']?.toString() ?? '',
    nominalQuantity: (map['nominalQuantity'] as num?)?.toDouble(),
    unit: map['unit']?.toString() ?? 'un',
    barcode: _optionalText(map['barcode']),
    aliases: (map['aliases'] as List<dynamic>? ?? const [])
        .whereType<Map>()
        .map((value) => CatalogAlias.fromMap(Map<String, dynamic>.from(value)))
        .toList(growable: false),
    reviewStatus: CatalogProduct._status(map['reviewStatus']),
    createdAt: CatalogProduct._date(map['createdAt']),
    updatedAt: CatalogProduct._date(map['updatedAt']),
  );

  static String? _optionalText(dynamic value) {
    final text = value?.toString().trim();
    return text == null || text.isEmpty ? null : text;
  }
}

class CatalogCandidate {
  const CatalogCandidate({
    required this.id,
    required this.product,
    required this.variant,
    required this.submittedBy,
    required this.submittedAt,
  });

  final String id;
  final CatalogProduct product;
  final CatalogVariant variant;
  final String submittedBy;
  final DateTime submittedAt;

  Map<String, dynamic> toMap() => {
    'id': id,
    'product': product.toMap(),
    'variant': variant.toMap(),
    'submittedBy': submittedBy,
    'submittedAt': submittedAt.toIso8601String(),
  };

  factory CatalogCandidate.fromMap(Map<String, dynamic> map) => CatalogCandidate(
    id: map['id']?.toString() ?? '',
    product: CatalogProduct.fromMap(
      Map<String, dynamic>.from(map['product'] as Map? ?? const {}),
    ),
    variant: CatalogVariant.fromMap(
      Map<String, dynamic>.from(map['variant'] as Map? ?? const {}),
    ),
    submittedBy: map['submittedBy']?.toString() ?? '',
    submittedAt: CatalogProduct._date(map['submittedAt']),
  );
}
