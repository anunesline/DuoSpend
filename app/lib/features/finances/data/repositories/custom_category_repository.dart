import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';

import '../../domain/models/custom_category_model.dart';

class CustomCategoryRepository {
  CustomCategoryRepository({
    FirebaseFirestore? firestore,
    FirebaseAuth? auth,
  }) : _firestore = firestore ?? FirebaseFirestore.instance,
       _auth = auth ?? FirebaseAuth.instance;

  final FirebaseFirestore _firestore;
  final FirebaseAuth _auth;

  String _userId() {
    final id = _auth.currentUser?.uid.trim();
    if (id == null || id.isEmpty) throw StateError('Usuário não autenticado.');
    return id;
  }

  CollectionReference<Map<String, dynamic>> _collection(String scopeId) {
    final userId = _userId();
    if (scopeId.startsWith('user:')) {
      if (scopeId != 'user:$userId') throw StateError('Escopo Solo inválido.');
      return _firestore.collection('users').doc(userId).collection('customCategories');
    }
    if (!scopeId.startsWith('wallet:')) throw ArgumentError.value(scopeId);
    final walletId = scopeId.substring('wallet:'.length).trim();
    if (walletId.isEmpty) throw ArgumentError.value(scopeId);
    return _firestore.collection('wallets').doc(walletId).collection('customCategories');
  }

  Future<void> _assertScopeAccess(String scopeId) async {
    final userId = _userId();
    if (scopeId == 'user:$userId') return;
    if (!scopeId.startsWith('wallet:')) {
      throw ArgumentError.value(scopeId);
    }
    final walletId = scopeId.substring('wallet:'.length).trim();
    final snapshot = await _firestore.collection('wallets').doc(walletId).get();
    final data = snapshot.data();
    final memberIds = (data?['memberIds'] as List<dynamic>? ?? const [])
        .map((member) => member.toString())
        .toSet();
    final ownerId = data?['ownerId']?.toString() ?? '';
    if (!snapshot.exists || (ownerId != userId && !memberIds.contains(userId))) {
      throw StateError('Usuário sem acesso ao escopo compartilhado.');
    }
  }

  Future<List<CustomCategoryModel>> list({required String scopeId}) async {
    await _assertScopeAccess(scopeId);
    final snapshot = await _collection(scopeId).get();
    return snapshot.docs
        .map((doc) => CustomCategoryModel.fromMap(doc.data()))
        .where((item) => item.scopeId == scopeId)
        .toList()
      ..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
  }

  Future<CustomCategoryModel> save({
    required String scopeId,
    required String name,
    String? parentId,
    String icon = '📁',
    String? id,
  }) async {
    final normalizedName = name.trim();
    if (normalizedName.isEmpty) throw ArgumentError.value(name, 'name');
    final collection = _collection(scopeId);
    final existing = await list(scopeId: scopeId);
    if (parentId != null &&
        !existing.any((item) => item.id == parentId && !item.isArchived)) {
      throw StateError('Categoria pai inválida para este escopo.');
    }
    final duplicate = existing.any(
      (item) =>
          item.id != id &&
          item.parentId == parentId &&
          item.name.toLowerCase() == normalizedName.toLowerCase(),
    );
    if (duplicate) throw StateError('Já existe um cadastro com este nome.');
    final now = DateTime.now();
    final ref = id == null ? collection.doc() : collection.doc(id);
    final current = id == null ? null : await ref.get();
    final item = CustomCategoryModel(
      id: ref.id,
      name: normalizedName,
      scopeId: scopeId,
      parentId: parentId,
      icon: icon,
      isArchived: current?.data()?['isArchived'] == true,
      createdAt: current?.data() == null
          ? now
          : CustomCategoryModel.fromMap(current!.data()!).createdAt,
      updatedAt: now,
    );
    await ref.set(item.toMap());
    return item;
  }

  Future<void> archive({required String scopeId, required String id}) async {
    final items = await list(scopeId: scopeId);
    final item = items.where((candidate) => candidate.id == id).firstOrNull;
    if (item == null) return;
    await _collection(scopeId).doc(id).set(
      item.copyWith(isArchived: true, updatedAt: DateTime.now()).toMap(),
    );
  }
}
