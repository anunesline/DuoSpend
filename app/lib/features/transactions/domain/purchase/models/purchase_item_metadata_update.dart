import 'item_consumption.dart';

/// The non-financial, user-correctable fields of an existing purchase item.
///
/// Amount and unit are deliberately absent because changing either can alter
/// the financial transaction. Classification and consumption are kept here as
/// non-financial item data, written atomically with catalog metadata.
class PurchaseItemMetadataUpdate {
  const PurchaseItemMetadataUpdate({
    required this.itemId,
    required this.name,
    required this.brand,
    this.barcode,
    this.financialCategory,
    this.financialSubcategory,
    this.productCategoryId,
    this.productCategoryName,
    this.taxonomyId,
    this.consumptions,
  });

  final String itemId;
  final String name;
  final String brand;
  final String? barcode;
  final String? financialCategory;
  final String? financialSubcategory;
  final String? productCategoryId;
  final String? productCategoryName;
  final String? taxonomyId;
  final List<ItemConsumption>? consumptions;
}
