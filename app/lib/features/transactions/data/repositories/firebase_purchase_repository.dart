import 'dart:convert';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:firebase_auth/firebase_auth.dart';

import '../../../home/data/models/wallet_model.dart';
import '../../domain/purchase/models/purchase_model.dart';
import '../../domain/purchase/models/item_consumption.dart';
import '../../domain/purchase/models/purchase_item_metadata_update.dart';
import '../models/transaction_model.dart';
import '../../domain/purchase/repositories/purchase_repository.dart';
import '../../../household_routines/domain/services/household_scope_id.dart';

class FirebasePurchaseRepository implements PurchaseRepository {
  final FirebaseFirestore _firestore;
  final FirebaseAuth _auth;
  final Future<dynamic> Function(String, Map<String, dynamic>)? _purchaseCallable;

  FirebasePurchaseRepository({
    FirebaseFirestore? firestore,
    FirebaseAuth? auth,
    this._purchaseCallable,
  }) : _firestore = firestore ?? FirebaseFirestore.instance,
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
    await _callMutation('savePurchaseReceipt', {'purchase': purchase.toMap()});
  }

  Future<dynamic> _callMutation(String name, Map<String, dynamic> payload) async {
    _getCurrentUserIdOrThrow();
    final callable = _purchaseCallable;
    if (callable != null) return callable(name, payload);
    final result = await FirebaseFunctions.instance.httpsCallable(name).call(payload);
    return result.data;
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
        .where('type', isEqualTo: 'shared')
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
        .where('type', isEqualTo: 'shared')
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
    // principal is the authenticated user's legacy Solo alias, not a shared
    // wallet document. Do not make a forbidden global wallet lookup for it.
    if (walletId == 'principal') return null;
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
  }) => _editItems(original, scopeId, 'consumption', {
    for (final entry in assignments.entries)
      entry.key: {
        'consumptions': entry.value.map((value) => value.toMap()).toList(),
      },
  });

  @override
  Future<PurchaseModel> updateItemMetadata({
    required PurchaseModel original,
    required TransactionModel transaction,
    required String scopeId,
    required List<PurchaseItemMetadataUpdate> updates,
  }) {
    if (updates.map((update) => update.itemId.trim()).toSet().length != updates.length) {
      throw ArgumentError('Confira os itens que serão atualizados.');
    }
    return _editItems(original, scopeId, 'metadata', {
      for (final update in updates)
        update.itemId.trim(): {
          'name': update.name.trim(),
          'brand': update.brand.trim(),
          'barcode': _optionalText(update.barcode),
          if (_optionalText(update.financialCategory) case final String value)
            'financialCategory': value,
          if (_optionalText(update.financialSubcategory) case final String value)
            'financialSubcategory': value,
          if (_optionalText(update.productCategoryId) case final String value)
            'productCategoryId': value,
          if (_optionalText(update.productCategoryName) case final String value)
            'productCategoryName': value,
          if (_optionalText(update.taxonomyId) case final String value)
            'taxonomyId': value,
          if (update.consumptions case final consumptions?)
            'consumptions': consumptions.map((value) => value.toMap()).toList(),
        },
    }, expectedTransactionId: transaction.id);
  }

  Future<PurchaseModel> _editItems(
    PurchaseModel original,
    String scopeId,
    String mode,
    Map<String, Map<String, dynamic>> changes, {
    String? expectedTransactionId,
  }) async {
    if (!HouseholdScopeId.members(scopeId).contains(_getCurrentUserIdOrThrow()) ||
        (original.scopeId != null && original.scopeId != scopeId)) {
      throw StateError('Esta compra não está disponível para este usuário.');
    }
    if (changes.isEmpty) return original;
    final edits = changes.entries.map((entry) {
      final matching = original.items.where((item) => item.id == entry.key);
      if (matching.length != 1) {
        throw StateError('Os itens da compra mudaram. Abra a compra novamente.');
      }
      return {
        'itemId': entry.key,
        'expected': matching.single.toMap(),
        'changes': entry.value,
      };
    }).toList();
    try {
      final data = await _callMutation('mutatePurchaseItems', {
        'purchaseId': original.id,
        'sharedWalletId': original.scopeId?.startsWith('household:') == true
            ? original.walletId
            : null,
        'scopeId': scopeId,
        'mode': mode,
        'expectedTransactionId': expectedTransactionId,
        'edits': edits,
      });
      return PurchaseModel.fromMap(
        Map<String, dynamic>.from((data as Map)['purchase'] as Map),
      );
    } on FirebaseFunctionsException catch (error) {
      switch (error.message) {
        case 'purchase_item_conflict':
        case 'purchase_item_replay_conflict':
          throw StateError('Este item foi atualizado. Abra a compra novamente.');
        case 'purchase_financial_link_absent':
        case 'purchase_financial_link_ambiguous':
        case 'purchase_financial_link_inconsistent':
        case 'purchase_transaction_missing':
          throw StateError('O vínculo financeiro desta compra não pôde ser confirmado.');
        case 'personal_financial_reset_in_progress':
          throw StateError('A edição está indisponível durante o reset pessoal.');
        default:
          rethrow;
      }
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
    await _callMutation('requestPurchaseDeletion', {'purchaseId': purchaseId});
  }
}
