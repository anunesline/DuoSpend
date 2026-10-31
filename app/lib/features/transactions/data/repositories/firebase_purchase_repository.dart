import 'dart:convert';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';

import '../../../home/data/models/wallet_model.dart';
import '../../domain/purchase/models/purchase_model.dart';
import '../../domain/purchase/models/purchase_item_model.dart';
import '../../domain/purchase/models/item_consumption.dart';
import '../../domain/purchase/models/purchase_item_metadata_update.dart';
import '../models/transaction_model.dart';
import '../../domain/purchase/repositories/purchase_repository.dart';
import '../../../household_routines/domain/services/household_scope_id.dart';

class FirebasePurchaseRepository implements PurchaseRepository {
  final FirebaseFirestore _firestore;
  final FirebaseAuth _auth;

  FirebasePurchaseRepository({FirebaseFirestore? firestore, FirebaseAuth? auth})
    : _firestore = firestore ?? FirebaseFirestore.instance,
      _auth = auth ?? FirebaseAuth.instance;

  CollectionReference<Map<String, dynamic>> _purchasesCollection(
    String userId,
  ) {
    return _firestore.collection('users').doc(userId).collection('purchases');
  }

  CollectionReference<Map<String, dynamic>> _walletPurchasesCollection(
    String walletId,
  ) => _firestore.collection('wallets').doc(walletId).collection('purchases');

  String _getCurrentUserIdOrThrow() {
    final user = _auth.currentUser;

    if (user == null) {
      throw Exception('Usuário não autenticado.');
    }

    return user.uid;
  }

  @override
  Future<void> savePurchase(PurchaseModel purchase) async {
    final userId = _getCurrentUserIdOrThrow();
    final scopeId = purchase.scopeId?.trim();
    final isShared = scopeId?.startsWith('household:') == true;
    if (!isShared) {
      if (scopeId != null &&
          scopeId.isNotEmpty &&
          scopeId != HouseholdScopeId.personal(userId)) {
        throw StateError(
          'O escopo pessoal da compra não corresponde ao usuário.',
        );
      }
      await _purchasesCollection(userId).doc(purchase.id).set(purchase.toMap());
      return;
    }
    final wallet = await _readAuthorizedSharedWallet(purchase.walletId, userId);
    _validateSharedPurchaseOwnership(
      purchase: purchase,
      userId: userId,
      wallet: wallet,
    );
    await _walletPurchasesCollection(
      purchase.walletId,
    ).doc(purchase.id).set(purchase.toMap());
  }

  @override
  Future<PurchaseModel?> getPurchaseById(String purchaseId) async {
    final userId = _getCurrentUserIdOrThrow();

    final document = await _purchasesCollection(userId).doc(purchaseId).get();

    if (document.exists && document.data() != null) {
      return PurchaseModel.fromMap(document.data()!);
    }
    // Compatibility lookup for shared purchases now owned by wallet scope.
    final wallets = await _firestore
        .collection('wallets')
        .where('memberIds', arrayContains: userId)
        .get();
    PurchaseModel? found;
    for (final walletDoc in wallets.docs) {
      final wallet = await _readAuthorizedSharedWallet(walletDoc.id, userId);
      if (wallet == null) continue;
      final purchaseDoc = await _walletPurchasesCollection(
        wallet.id,
      ).doc(purchaseId).get();
      if (!purchaseDoc.exists || purchaseDoc.data() == null) continue;
      final purchase = PurchaseModel.fromMap(purchaseDoc.data()!);
      if (!_matchesContext(
        purchase,
        purchaseId,
        wallet.id,
        HouseholdScopeId.forContext(
          currentUserId: userId,
          isShared: true,
          memberIds: wallet.memberIds,
        ),
      )) {
        continue;
      }
      if (found != null &&
          jsonEncode(found.toMap()) != jsonEncode(purchase.toMap())) {
        throw StateError('A mesma Purchase possui owners conflitantes.');
      }
      found = purchase;
    }
    return found;
  }

  @override
  Future<PurchaseModel?> getPurchaseByContext({
    required String purchaseId,
    required String walletId,
    required String scopeId,
    bool allowLegacy = true,
  }) async {
    final userId = _getCurrentUserIdOrThrow();
    final wallet = await _readAuthorizedSharedWallet(walletId, userId);
    final expectedScope = HouseholdScopeId.forContext(
      currentUserId: userId,
      isShared: wallet?.isShared == true,
      memberIds: wallet?.memberIds ?? [userId],
    );
    if (scopeId != expectedScope) return null;
    final shared = wallet?.isShared == true
        ? await _walletPurchasesCollection(walletId).doc(purchaseId).get()
        : null;
    if (shared?.exists == true && shared?.data() != null) {
      final purchase = PurchaseModel.fromMap(shared!.data()!);
      return _matchesContext(purchase, purchaseId, walletId, scopeId)
          ? purchase
          : null;
    }
    if (!allowLegacy) return null;
    final legacy = await _purchasesCollection(userId).doc(purchaseId).get();
    if (!legacy.exists || legacy.data() == null) return null;
    final purchase = PurchaseModel.fromMap(legacy.data()!);
    if (!_matchesContext(purchase, purchaseId, walletId, scopeId)) return null;
    return purchase;
  }

  @override
  Future<List<PurchaseModel>> getPurchasesByScope({
    required String scopeId,
    DateTime? startDate,
    DateTime? endDate,
  }) async {
    final userId = _getCurrentUserIdOrThrow();
    final normalizedScope = scopeId.trim();
    if (normalizedScope == HouseholdScopeId.personal(userId)) {
      final snapshot = await _purchasesCollection(userId).get();
      final result =
          snapshot.docs
              .map((document) => PurchaseModel.fromMap(document.data()))
              .where(
                (purchase) =>
                    purchase.scopeId == normalizedScope &&
                    (startDate == null ||
                        !purchase.purchaseDate.isBefore(startDate)) &&
                    (endDate == null ||
                        !purchase.purchaseDate.isAfter(endDate)),
              )
              .toList()
            ..sort((a, b) {
              final date = b.purchaseDate.compareTo(a.purchaseDate);
              return date == 0 ? a.id.compareTo(b.id) : date;
            });
      return List.unmodifiable(result);
    }
    if (!normalizedScope.startsWith('household:') ||
        !HouseholdScopeId.members(normalizedScope).contains(userId)) {
      return const [];
    }
    final wallets = await _firestore
        .collection('wallets')
        .where('memberIds', arrayContains: userId)
        .get();
    final purchases = <String, PurchaseModel>{};
    for (final document in wallets.docs) {
      final data = document.data();
      final walletId = document.id;
      final members = (data['memberIds'] as List<dynamic>? ?? const [])
          .map((value) => value.toString())
          .toList();
      if (data['type']?.toString() != 'shared' ||
          HouseholdScopeId.forContext(
                currentUserId: userId,
                isShared: true,
                memberIds: members,
              ) !=
              normalizedScope) {
        continue;
      }
      final snapshot = await _walletPurchasesCollection(walletId).get();
      for (final purchaseDocument in snapshot.docs) {
        final purchase = PurchaseModel.fromMap(purchaseDocument.data());
        if (!_matchesContext(
          purchase,
          purchase.id,
          walletId,
          normalizedScope,
        )) {
          continue;
        }
        if (startDate != null && purchase.purchaseDate.isBefore(startDate)) {
          continue;
        }
        if (endDate != null && purchase.purchaseDate.isAfter(endDate)) {
          continue;
        }
        final existing = purchases[purchase.id];
        if (existing != null &&
            existing.toMap().toString() != purchase.toMap().toString()) {
          throw StateError('A mesma Purchase possui owners conflitantes.');
        }
        purchases[purchase.id] = purchase;
      }
    }
    final result = purchases.values.toList()
      ..sort((a, b) {
        final date = b.purchaseDate.compareTo(a.purchaseDate);
        return date == 0 ? a.id.compareTo(b.id) : date;
      });
    return List.unmodifiable(result);
  }

  Future<WalletModel?> _readAuthorizedSharedWallet(
    String walletId,
    String userId,
  ) async {
    final snapshot = await _firestore.collection('wallets').doc(walletId).get();
    if (!snapshot.exists || snapshot.data() == null) return null;
    final data = snapshot.data()!;
    final members = (data['memberIds'] as List<dynamic>? ?? const [])
        .map((value) => value.toString())
        .toList();
    if (data['type']?.toString() != 'shared' || !members.contains(userId)) {
      return null;
    }
    return WalletModel.fromMap({...data, 'id': walletId});
  }

  void _validateSharedPurchaseOwnership({
    required PurchaseModel purchase,
    required String userId,
    required WalletModel? wallet,
  }) {
    final members = HouseholdScopeId.members(purchase.scopeId!);
    if (purchase.walletId.trim().isEmpty ||
        wallet == null ||
        !wallet.isShared ||
        wallet.memberIds.toSet().difference(members.toSet()).isNotEmpty ||
        members.toSet().difference(wallet.memberIds.toSet()).isNotEmpty ||
        !members.contains(userId) ||
        members.length < 2) {
      throw StateError('A Purchase Nós não pertence a um contexto autorizado.');
    }
  }

  bool _matchesContext(
    PurchaseModel purchase,
    String purchaseId,
    String walletId,
    String scopeId,
  ) =>
      purchase.id == purchaseId &&
      purchase.walletId == walletId &&
      purchase.scopeId == scopeId;

  @override
  Future<PurchaseModel> updateItemConsumptions({
    required PurchaseModel original,
    required String scopeId,
    required Map<String, List<ItemConsumption>> assignments,
  }) async {
    final userId = _getCurrentUserIdOrThrow();
    final members = HouseholdScopeId.members(scopeId).toSet();
    if (!members.contains(userId) ||
        original.scopeId != null && original.scopeId != scopeId) {
      throw StateError('Esta compra não está disponível para este usuário.');
    }
    for (final consumptions in assignments.values) {
      final ids = consumptions.map((entry) => entry.consumerId).toSet();
      final total = consumptions.fold<double>(
        0,
        (value, entry) => value + (entry.percentage ?? 0),
      );
      if (consumptions.isEmpty ||
          ids.length != consumptions.length ||
          !members.containsAll(ids) ||
          !total.isFinite ||
          (total - 1).abs() > 0.000001 ||
          consumptions.any(
            (entry) =>
                entry.percentage == null ||
                !entry.percentage!.isFinite ||
                entry.percentage! < 0 ||
                entry.percentage! > 1,
          )) {
        throw ArgumentError('Confira os membros e percentuais de consumo.');
      }
    }
    final wallet = original.scopeId?.startsWith('household:') == true
        ? await _readAuthorizedSharedWallet(original.walletId, userId)
        : null;
    if (original.scopeId?.startsWith('household:') == true && wallet == null) {
      throw StateError('Esta carteira compartilhada não está disponível.');
    }
    final reference = wallet != null
        ? _walletPurchasesCollection(original.walletId).doc(original.id)
        : _purchasesCollection(userId).doc(original.id);
    return _firestore.runTransaction((transaction) async {
      final snapshot = await transaction.get(reference);
      final data = snapshot.data();
      if (!snapshot.exists || data == null) {
        throw StateError('A compra não está mais disponível.');
      }
      final current = PurchaseModel.fromMap(data);
      if (current.walletId != original.walletId ||
          (current.scopeId != null && current.scopeId != scopeId)) {
        throw StateError(
          'O contexto da compra mudou. Abra a compra novamente.',
        );
      }
      final rawItems = (data['items'] as List<dynamic>? ?? const [])
          .map((item) => Map<String, dynamic>.from(item as Map))
          .toList();
      for (final change in assignments.entries) {
        final previous = original.items.where((item) => item.id == change.key);
        final indexes = <int>[
          for (var i = 0; i < rawItems.length; i++)
            if (rawItems[i]['id'] == change.key) i,
        ];
        if (change.key.trim().isEmpty ||
            previous.length != 1 ||
            indexes.length != 1) {
          throw StateError(
            'Os itens da compra mudaram. Abra a compra novamente.',
          );
        }
        final index = indexes.single;
        final latest = PurchaseItemModel.fromMap(rawItems[index]);
        if (jsonEncode(latest.toMap()) != jsonEncode(previous.single.toMap())) {
          throw StateError(
            'Este item foi atualizado. Abra a compra novamente.',
          );
        }
        // Preserve even unknown/legacy item fields, changing this field only.
        rawItems[index]['consumptions'] = change.value
            .map((entry) => entry.toMap())
            .toList();
      }
      if (assignments.isNotEmpty) {
        transaction.update(reference, {'items': rawItems});
      }
      return PurchaseModel.fromMap({...data, 'items': rawItems});
    });
  }

  @override
  Future<PurchaseModel> updateItemMetadata({
    required PurchaseModel original,
    required TransactionModel transaction,
    required String scopeId,
    required List<PurchaseItemMetadataUpdate> updates,
  }) async {
    final userId = _getCurrentUserIdOrThrow();
    final members = HouseholdScopeId.members(scopeId).toSet();
    if (!members.contains(userId) ||
        (original.scopeId != null && original.scopeId != scopeId)) {
      throw StateError('Esta compra não está disponível para este usuário.');
    }
    if (transaction.id.trim().isEmpty ||
        transaction.walletId != original.walletId) {
      throw StateError('A transação não corresponde à compra aberta.');
    }
    final normalized = <String, PurchaseItemMetadataUpdate>{};
    for (final update in updates) {
      final id = update.itemId.trim();
      final name = update.name.trim();
      if (id.isEmpty || name.isEmpty || normalized.containsKey(id)) {
        throw ArgumentError('Confira os itens que serão atualizados.');
      }
      normalized[id] = PurchaseItemMetadataUpdate(
        itemId: id,
        name: name,
        brand: update.brand.trim(),
        barcode: _optionalText(update.barcode),
        financialCategory: _optionalText(update.financialCategory),
        financialSubcategory: _optionalText(update.financialSubcategory),
        productCategoryId: _optionalText(update.productCategoryId),
        productCategoryName: _optionalText(update.productCategoryName),
        taxonomyId: _optionalText(update.taxonomyId),
        consumptions: update.consumptions == null
            ? null
            : List.unmodifiable(update.consumptions!),
      );
    }
    if (normalized.isEmpty) return original;

    final wallet = original.scopeId?.startsWith('household:') == true
        ? await _readAuthorizedSharedWallet(original.walletId, userId)
        : null;
    if (original.scopeId?.startsWith('household:') == true && wallet == null) {
      throw StateError('Esta carteira compartilhada não está disponível.');
    }
    final purchaseReference = wallet != null
        ? _walletPurchasesCollection(original.walletId).doc(original.id)
        : _purchasesCollection(userId).doc(original.id);
    final transactionReference = wallet != null
        ? _firestore
              .collection('wallets')
              .doc(wallet.id)
              .collection('transactions')
              .doc(transaction.id)
        : _firestore
              .collection('users')
              .doc(userId)
              .collection('transactions')
              .doc(transaction.id);

    return _firestore.runTransaction((firestoreTransaction) async {
      final purchaseSnapshot = await firestoreTransaction.get(
        purchaseReference,
      );
      final transactionSnapshot = await firestoreTransaction.get(
        transactionReference,
      );
      final purchaseData = purchaseSnapshot.data();
      final transactionData = transactionSnapshot.data();
      if (!purchaseSnapshot.exists || purchaseData == null) {
        throw StateError('A compra detalhada não está mais disponível.');
      }
      if (!transactionSnapshot.exists || transactionData == null) {
        throw StateError('A transação não está mais disponível.');
      }
      final currentPurchase = PurchaseModel.fromMap(purchaseData);
      final currentTransaction = TransactionModel.fromMap(transactionData);
      if (currentPurchase.walletId != original.walletId ||
          (currentPurchase.scopeId != null &&
              currentPurchase.scopeId != scopeId) ||
          currentTransaction.id != transaction.id ||
          currentTransaction.walletId != original.walletId) {
        throw StateError(
          'O contexto da compra mudou. Abra a compra novamente.',
        );
      }

      final rawPurchaseItems = _rawItems(purchaseData['items']);
      final rawTransactionItems = _rawItems(transactionData['items']);
      for (final entry in normalized.entries) {
        final itemId = entry.key;
        final update = entry.value;
        if (update.consumptions != null) {
          _validateItemConsumptions(update.consumptions!, members);
        }
        final originalItems = original.items.where((item) => item.id == itemId);
        final persistedPurchaseIndexes = _itemIndexes(rawPurchaseItems, itemId);
        final persistedTransactionIndexes = _itemIndexes(
          rawTransactionItems,
          itemId,
        );
        if (originalItems.length != 1 ||
            persistedPurchaseIndexes.length != 1 ||
            persistedTransactionIndexes.length != 1) {
          throw StateError(
            'Os itens da compra mudaram. Abra a compra novamente.',
          );
        }
        final previous = originalItems.single;
        final purchaseIndex = persistedPurchaseIndexes.single;
        final transactionIndex = persistedTransactionIndexes.single;
        final latestPurchase = PurchaseItemModel.fromMap(
          rawPurchaseItems[purchaseIndex],
        );
        if (jsonEncode(latestPurchase.toMap()) !=
            jsonEncode(previous.toMap())) {
          throw StateError(
            'Este item foi atualizado. Abra a compra novamente.',
          );
        }
        final latestTransaction = rawTransactionItems[transactionIndex];
        if (latestTransaction['name']?.toString() != previous.name ||
            latestTransaction['brand']?.toString() != previous.brand ||
            _optionalText(latestTransaction['barcode']?.toString()) !=
                previous.barcode) {
          throw StateError(
            'Os dados do item não estão sincronizados. Abra a compra novamente.',
          );
        }
        _writeCatalogMetadata(rawPurchaseItems[purchaseIndex], update);
        _writeTransactionItemMetadata(
          rawTransactionItems[transactionIndex],
          update,
        );
      }
      final now = DateTime.now().toIso8601String();
      firestoreTransaction.update(purchaseReference, {
        'items': rawPurchaseItems,
        'updatedAt': now,
      });
      firestoreTransaction.update(transactionReference, {
        'items': rawTransactionItems,
      });
      return PurchaseModel.fromMap({
        ...purchaseData,
        'items': rawPurchaseItems,
        'updatedAt': now,
      });
    });
  }

  List<Map<String, dynamic>> _rawItems(dynamic rawItems) =>
      (rawItems as List<dynamic>? ?? const [])
          .map((item) => Map<String, dynamic>.from(item as Map))
          .toList();

  List<int> _itemIndexes(List<Map<String, dynamic>> items, String itemId) => [
    for (var index = 0; index < items.length; index++)
      if (items[index]['id']?.toString() == itemId) index,
  ];

  void _writeCatalogMetadata(
    Map<String, dynamic> item,
    PurchaseItemMetadataUpdate update,
  ) {
    item['name'] = update.name;
    item['brand'] = update.brand;
    item['barcode'] = update.barcode;
    if (update.financialCategory != null) {
      item['financialCategory'] = update.financialCategory;
    }
    if (update.financialSubcategory != null) {
      item['financialSubcategory'] = update.financialSubcategory;
    }
    if (update.productCategoryId != null) {
      item['productCategoryId'] = update.productCategoryId;
    }
    if (update.productCategoryName != null) {
      item['productCategoryName'] = update.productCategoryName;
    }
    if (update.taxonomyId != null) item['taxonomyId'] = update.taxonomyId;
    if (update.consumptions != null) {
      item['consumptions'] = update.consumptions!
          .map((consumption) => consumption.toMap())
          .toList();
    }
  }

  void _writeTransactionItemMetadata(
    Map<String, dynamic> item,
    PurchaseItemMetadataUpdate update,
  ) {
    item['name'] = update.name;
    item['brand'] = update.brand;
    item['barcode'] = update.barcode;
    if (update.financialCategory != null)
      item['category'] = update.financialCategory;
    if (update.financialSubcategory != null) {
      item['subcategory'] = update.financialSubcategory;
    }
    if (update.productCategoryId != null) {
      item['productCategoryId'] = update.productCategoryId;
    }
    if (update.productCategoryName != null) {
      item['productCategoryName'] = update.productCategoryName;
    }
    if (update.taxonomyId != null) item['taxonomyId'] = update.taxonomyId;
    if (update.consumptions != null) {
      item['consumptions'] = update.consumptions!
          .map((consumption) => consumption.toMap())
          .toList();
    }
  }

  void _validateItemConsumptions(
    List<ItemConsumption> consumptions,
    Set<String> members,
  ) {
    final ids = consumptions.map((entry) => entry.consumerId).toSet();
    final total = consumptions.fold<double>(
      0,
      (value, entry) => value + (entry.percentage ?? 0),
    );
    if (consumptions.isEmpty ||
        ids.length != consumptions.length ||
        !members.containsAll(ids) ||
        !total.isFinite ||
        (total - 1).abs() > 0.000001 ||
        consumptions.any(
          (entry) =>
              entry.percentage == null ||
              !entry.percentage!.isFinite ||
              entry.percentage! < 0 ||
              entry.percentage! > 1,
        )) {
      throw ArgumentError('Confira os membros e percentuais de consumo.');
    }
  }

  String? _optionalText(String? value) {
    final normalized = value?.trim();
    return normalized == null || normalized.isEmpty ? null : normalized;
  }

  @override
  Future<List<PurchaseModel>> getPurchasesByWallet(String walletId) async {
    final userId = _getCurrentUserIdOrThrow();

    final wallet = await _readAuthorizedSharedWallet(walletId, userId);
    if (wallet != null) {
      final snapshot = await _walletPurchasesCollection(
        walletId,
      ).orderBy('purchaseDate', descending: true).get();
      return snapshot.docs
          .map((document) => PurchaseModel.fromMap(document.data()))
          .where((purchase) => purchase.walletId == walletId)
          .toList();
    }

    final snapshot = await _purchasesCollection(userId)
        .where('walletId', isEqualTo: walletId)
        .orderBy('purchaseDate', descending: true)
        .get();

    return snapshot.docs
        .map((document) => PurchaseModel.fromMap(document.data()))
        .toList();
  }

  @override
  Future<List<PurchaseModel>> getPurchasesByMerchant(String merchantId) async {
    final userId = _getCurrentUserIdOrThrow();

    final snapshot = await _purchasesCollection(userId)
        .where('merchantId', isEqualTo: merchantId)
        .orderBy('purchaseDate', descending: true)
        .get();

    return snapshot.docs
        .map((document) => PurchaseModel.fromMap(document.data()))
        .toList();
  }

  @override
  Future<List<PurchaseModel>> getPurchasesByDateRange({
    required String walletId,
    required DateTime startDate,
    required DateTime endDate,
  }) async {
    final userId = _getCurrentUserIdOrThrow();

    final wallet = await _readAuthorizedSharedWallet(walletId, userId);
    if (wallet != null) {
      final snapshot = await _walletPurchasesCollection(walletId)
          .where(
            'purchaseDate',
            isGreaterThanOrEqualTo: startDate.toIso8601String(),
          )
          .where('purchaseDate', isLessThanOrEqualTo: endDate.toIso8601String())
          .orderBy('purchaseDate', descending: true)
          .get();
      return snapshot.docs
          .map((document) => PurchaseModel.fromMap(document.data()))
          .where((purchase) => purchase.walletId == walletId)
          .toList();
    }

    final snapshot = await _purchasesCollection(userId)
        .where('walletId', isEqualTo: walletId)
        .where(
          'purchaseDate',
          isGreaterThanOrEqualTo: startDate.toIso8601String(),
        )
        .where('purchaseDate', isLessThanOrEqualTo: endDate.toIso8601String())
        .orderBy('purchaseDate', descending: true)
        .get();

    return snapshot.docs
        .map((document) => PurchaseModel.fromMap(document.data()))
        .toList();
  }

  @override
  Future<void> deletePurchase(String purchaseId) async {
    final userId = _getCurrentUserIdOrThrow();

    await _purchasesCollection(userId).doc(purchaseId).delete();
  }
}
