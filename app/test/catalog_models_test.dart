import 'package:flutter_test/flutter_test.dart';

import 'package:app/shared/knowledge/products/catalog_models.dart';

void main() {
  final now = DateTime(2026, 10, 10);

  test('serializa produto canônico e variante sem preço ou dados privados', () {
    const alias = CatalogAlias(value: 'leite condensado', normalizedValue: 'leite condensado');
    final product = CatalogProduct(
      id: 'canonical-leite-condensado',
      name: 'Leite condensado',
      normalizedName: 'leite condensado',
      categoryId: 'food',
      categoryName: 'Alimentação',
      aliases: const [alias],
      reviewStatus: CatalogReviewStatus.published,
      createdAt: now,
      updatedAt: now,
    );
    final variant = CatalogVariant(
      id: 'variant-moca-395g',
      canonicalProductId: product.id,
      brand: 'Moça',
      presentation: '395 g',
      nominalQuantity: 395,
      unit: 'g',
      barcode: '7890000000000',
      reviewStatus: CatalogReviewStatus.published,
      createdAt: now,
      updatedAt: now,
    );

    expect(product.toMap()['reviewStatus'], 'published');
    expect(variant.toMap()['barcode'], '7890000000000');
    expect(product.toMap().containsKey('price'), isFalse);
    expect(product.toMap().containsKey('purchaseId'), isFalse);
    expect(variant.toMap().containsKey('walletId'), isFalse);
    expect(variant.canonicalProductId, product.id);
  });

  test('candidato contém apenas identidade global e remetente técnico', () {
    final product = CatalogProduct(
      id: 'candidate-product',
      name: 'Leite condensado',
      normalizedName: 'leite condensado',
      categoryId: '',
      categoryName: '',
      createdAt: now,
      updatedAt: now,
    );
    final variant = CatalogVariant(
      id: 'candidate-variant',
      canonicalProductId: product.id,
      brand: 'Italac',
      presentation: '395 g',
      nominalQuantity: 395,
      unit: 'g',
      createdAt: now,
      updatedAt: now,
    );
    final candidate = CatalogCandidate(
      id: 'candidate-1',
      product: product,
      variant: variant,
      submittedBy: 'user-1',
      submittedAt: now,
    );

    final map = candidate.toMap();
    expect(map.containsKey('price'), isFalse);
    expect(map.containsKey('purchase'), isFalse);
    expect(map.containsKey('walletId'), isFalse);
    expect(map.containsKey('merchantId'), isFalse);
    expect(map['submittedBy'], 'user-1');
  });
}
