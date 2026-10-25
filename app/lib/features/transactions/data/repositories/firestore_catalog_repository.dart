import 'package:cloud_firestore/cloud_firestore.dart';

import '../../../../shared/knowledge/products/catalog_models.dart';
import '../../../../shared/knowledge/products/catalog_repository.dart';
import '../../../../shared/knowledge/products/product_repository.dart';

class FirestoreCatalogRepository implements CatalogRepository {
  FirestoreCatalogRepository({FirebaseFirestore? firestore})
    : _firestore = firestore ?? FirebaseFirestore.instance;

  final FirebaseFirestore _firestore;

  CollectionReference<Map<String, dynamic>> get _products =>
      _firestore.collection('catalogProducts');

  @override
  Future<CatalogProduct?> getPublishedProduct(String productId) async {
    final snapshot = await _products.doc(productId.trim()).get();
    final data = snapshot.data();
    if (!snapshot.exists || data == null || data['reviewStatus'] != 'published') {
      return null;
    }
    return CatalogProduct.fromMap({...data, 'id': snapshot.id});
  }

  @override
  Future<List<CatalogVariant>> getPublishedVariants(String productId) async {
    final snapshot = await _products
        .doc(productId.trim())
        .collection('variants')
        .where('reviewStatus', isEqualTo: 'published')
        .get();
    return snapshot.docs
        .map((doc) => CatalogVariant.fromMap({...doc.data(), 'id': doc.id}))
        .toList(growable: false);
  }

  @override
  Future<CatalogVariant?> findPublishedVariantByBarcode(String barcode) async {
    final normalized = barcode.trim();
    if (normalized.isEmpty) return null;
    final products = await _products.where('reviewStatus', isEqualTo: 'published').get();
    for (final product in products.docs) {
      final variants = await product.reference
          .collection('variants')
          .where('reviewStatus', isEqualTo: 'published')
          .where('barcode', isEqualTo: normalized)
          .limit(2)
          .get();
      if (variants.docs.length == 1) {
        return CatalogVariant.fromMap({...variants.docs.single.data(), 'id': variants.docs.single.id});
      }
      if (variants.docs.length > 1) return null;
    }
    return null;
  }

  @override
  Future<List<CatalogProduct>> searchPublishedProducts(String query) async {
    final normalized = ProductRepository().normalize(query);
    if (normalized.isEmpty) return const [];
    // Firestore cannot perform accent-insensitive contains queries. This
    // bounded read is intentionally limited to published identification data;
    // a production index/search function can replace it later.
    final snapshot = await _products.where('reviewStatus', isEqualTo: 'published').limit(100).get();
    return snapshot.docs
        .map((doc) => CatalogProduct.fromMap({...doc.data(), 'id': doc.id}))
        .where((product) => ProductRepository().normalize(product.name).contains(normalized) ||
            product.aliases.any((alias) => alias.normalizedValue.contains(normalized)))
        .toList(growable: false);
  }
}

class FirestoreCatalogCandidateRepository
    implements CatalogCandidateRepository {
  FirestoreCatalogCandidateRepository({FirebaseFirestore? firestore})
    : _firestore = firestore ?? FirebaseFirestore.instance;

  final FirebaseFirestore _firestore;

  @override
  Future<void> submit(CatalogCandidate candidate) async {
    final userId = candidate.submittedBy.trim();
    if (userId.isEmpty || candidate.id.trim().isEmpty) {
      throw ArgumentError('Candidato de catálogo inválido.');
    }
    await _firestore
        .collection('users')
        .doc(userId)
        .collection('catalogCandidates')
        .doc(candidate.id)
        .set(candidate.toMap());
  }

  @override
  Future<List<CatalogCandidate>> getMine({required String userId}) async {
    final snapshot = await _firestore
        .collection('users')
        .doc(userId.trim())
        .collection('catalogCandidates')
        .get();
    return snapshot.docs
        .map((doc) => CatalogCandidate.fromMap({...doc.data(), 'id': doc.id}))
        .toList(growable: false);
  }

  @override
  Future<CatalogCandidate?> findDuplicate({
    required String userId,
    required CatalogCandidate candidate,
  }) async {
    final candidates = await getMine(userId: userId);
    final barcode = candidate.variant.barcode?.trim();
    for (final existing in candidates) {
      final sameCanonical = existing.product.id == candidate.product.id;
      final sameBarcode = barcode != null &&
          barcode.isNotEmpty &&
          existing.variant.barcode?.trim() == barcode;
      final sameVariant = existing.variant.brand.trim().toLowerCase() ==
              candidate.variant.brand.trim().toLowerCase() &&
          existing.variant.presentation.trim().toLowerCase() ==
              candidate.variant.presentation.trim().toLowerCase() &&
          existing.variant.nominalQuantity == candidate.variant.nominalQuantity &&
          existing.variant.unit.trim().toLowerCase() ==
              candidate.variant.unit.trim().toLowerCase();
      if ((sameCanonical && sameVariant) || sameBarcode) return existing;
    }
    return null;
  }
}
