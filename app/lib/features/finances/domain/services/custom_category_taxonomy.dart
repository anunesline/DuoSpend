import '../../../../shared/knowledge/taxonomy/duo_taxonomy.dart';
import '../../../../shared/knowledge/taxonomy/taxonomy_item.dart';
import '../../data/repositories/custom_category_repository.dart';
import '../models/custom_category_model.dart';

class CustomCategoryTaxonomy {
  const CustomCategoryTaxonomy._();

  static Future<List<TaxonomyItem>> load({required String scopeId}) async {
    final custom = await CustomCategoryRepository().list(scopeId: scopeId);
    return merge(custom);
  }

  static List<TaxonomyItem> merge(List<CustomCategoryModel> custom) {
    final roots = <TaxonomyItem>[...DuoTaxonomy.items];
    final childrenByParent = <String, List<CustomCategoryModel>>{};
    for (final item in custom.where((item) => !item.isArchived)) {
      final parentId = item.parentId;
      if (parentId != null) {
        childrenByParent.putIfAbsent(parentId, () => []).add(item);
      }
    }

    for (final item in custom.where((item) => !item.isArchived && item.parentId == null)) {
      roots.add(_toTaxonomyItem(item, childrenByParent));
    }
    return roots;
  }

  static TaxonomyItem _toTaxonomyItem(
    CustomCategoryModel item,
    Map<String, List<CustomCategoryModel>> childrenByParent,
  ) {
    return TaxonomyItem(
      id: item.id,
      name: item.name,
      icon: item.icon,
      children: [
        for (final child in childrenByParent[item.id] ?? const <CustomCategoryModel>[])
          _toTaxonomyItem(child, childrenByParent),
      ],
    );
  }
}
