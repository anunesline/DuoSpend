import 'catalog_models.dart';

/// Read-only access to the published global catalog.
abstract interface class CatalogRepository {
  Future<CatalogProduct?> getPublishedProduct(String productId);

  Future<List<CatalogVariant>> getPublishedVariants(String productId);

  Future<CatalogVariant?> findPublishedVariantByBarcode(String barcode);

  Future<List<CatalogProduct>> searchPublishedProducts(String query);
}

/// Private proposal storage. Candidates are not global catalog records and do
/// not contain purchase, price, wallet, merchant, consumption or habit data.
abstract interface class CatalogCandidateRepository {
  Future<void> submit(CatalogCandidate candidate);

  Future<List<CatalogCandidate>> getMine({required String userId});

  Future<CatalogCandidate?> findDuplicate({
    required String userId,
    required CatalogCandidate candidate,
  });
}
