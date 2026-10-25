class CustomCategoryModel {
  const CustomCategoryModel({
    required this.id,
    required this.name,
    required this.scopeId,
    this.parentId,
    this.icon = '📁',
    this.isArchived = false,
    required this.createdAt,
    required this.updatedAt,
  });

  final String id;
  final String name;
  final String scopeId;
  final String? parentId;
  final String icon;
  final bool isArchived;
  final DateTime createdAt;
  final DateTime updatedAt;

  CustomCategoryModel copyWith({
    String? name,
    String? parentId,
    String? icon,
    bool? isArchived,
    DateTime? updatedAt,
  }) => CustomCategoryModel(
    id: id,
    name: name ?? this.name,
    scopeId: scopeId,
    parentId: parentId ?? this.parentId,
    icon: icon ?? this.icon,
    isArchived: isArchived ?? this.isArchived,
    createdAt: createdAt,
    updatedAt: updatedAt ?? this.updatedAt,
  );

  Map<String, dynamic> toMap() => {
    'id': id,
    'name': name,
    'scopeId': scopeId,
    'parentId': parentId,
    'icon': icon,
    'isArchived': isArchived,
    'createdAt': createdAt.toIso8601String(),
    'updatedAt': updatedAt.toIso8601String(),
  };

  factory CustomCategoryModel.fromMap(Map<String, dynamic> map) =>
      CustomCategoryModel(
        id: map['id']?.toString() ?? '',
        name: map['name']?.toString() ?? '',
        scopeId: map['scopeId']?.toString() ?? '',
        parentId: map['parentId']?.toString(),
        icon: map['icon']?.toString() ?? '📁',
        isArchived: map['isArchived'] == true,
        createdAt:
            DateTime.tryParse(map['createdAt']?.toString() ?? '') ??
            DateTime.fromMillisecondsSinceEpoch(0),
        updatedAt:
            DateTime.tryParse(map['updatedAt']?.toString() ?? '') ??
            DateTime.fromMillisecondsSinceEpoch(0),
      );
}
