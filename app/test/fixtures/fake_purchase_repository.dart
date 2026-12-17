import 'dart:convert';

import 'package:app/features/household_routines/domain/services/household_scope_id.dart';
import 'package:app/features/transactions/data/repositories/firebase_purchase_repository.dart';
import 'package:app/features/transactions/domain/purchase/models/purchase_item_model.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';

// Adapter for local consumer tests. Callable authorization and write
// atomicity are covered separately against the real Functions Emulator.
FirebasePurchaseRepository fakePurchaseRepository({
  required FakeFirebaseFirestore firestore,
  required FirebaseAuth auth,
}) => FirebasePurchaseRepository(
  firestore: firestore,
  auth: auth,
  purchaseCallable: (name, payload) async {
    final userId = auth.currentUser!.uid;
    if (name == 'mutatePurchaseItems') {
      final walletId = payload['sharedWalletId'] as String?;
      final parent = walletId == null
          ? firestore.doc('users/$userId')
          : firestore.doc('wallets/$walletId');
      final receipt = parent.collection('purchases').doc(payload['purchaseId'] as String);
      return firestore.runTransaction((tx) async {
        final wallet = walletId == null ? null : (await tx.get(parent)).data();
        final members = walletId == null
            ? HouseholdScopeId.members(payload['scopeId'] as String)
            : List<String>.from(wallet?['memberIds'] as List? ?? []);
        if (!members.contains(userId)) throw StateError('Escopo não autorizado');
        final current = (await tx.get(receipt)).data();
        if (current == null) throw StateError('Compra ausente');
        final transactionId = payload['expectedTransactionId'] as String?;
        final transaction = transactionId == null ? null : parent.collection('transactions').doc(transactionId);
        final linked = transaction == null ? null : (await tx.get(transaction)).data();
        if (transaction != null && (linked == null || linked['walletId'] != current['walletId'])) {
          throw StateError('Transação ausente ou incompatível');
        }
        List<Map<String, dynamic>> items(Object? raw) =>
            (raw as List? ?? []).map((row) => Map<String, dynamic>.from(row as Map)).toList();
        final receiptItems = items(current['items']);
        final linkedItems = items(linked?['items']);
        for (final edit in payload['edits'] as List) {
          final expected = edit['expected'];
          final changes = Map<String, dynamic>.from(edit['changes'] as Map);
          final matches = receiptItems.where((item) => item['id'] == edit['itemId']).toList();
          if (matches.length != 1 || jsonEncode(PurchaseItemModel.fromMap(matches.single).toMap()) != jsonEncode(expected)) {
            throw StateError('Este item foi atualizado. Abra a compra novamente.');
          }
          if (changes['consumptions'] case final List entries) {
            final ids = entries.map((entry) => entry['consumerId']).toSet();
            final total = entries.fold<double>(0, (sum, entry) => sum + (entry['percentage'] as num));
            if (ids.length != entries.length || !members.toSet().containsAll(ids) || (total - 1).abs() > 0.000001) {
              throw ArgumentError('Consumo inválido');
            }
          }
          if (transaction != null) {
            final projected = linkedItems.where((item) => item['id'] == edit['itemId']).toList();
            if (projected.length != 1 || ['name', 'brand', 'barcode'].any((key) => projected.single[key] != matches.single[key])) {
              throw StateError('Item da transação mudou');
            }
            projected.single.addAll({
              for (final entry in changes.entries)
                (entry.key == 'financialCategory' ? 'category' : entry.key == 'financialSubcategory' ? 'subcategory' : entry.key): entry.value,
            });
          }
          matches.single.addAll(changes);
        }
        final patch = {'items': receiptItems};
        tx.update(receipt, patch);
        if (transaction != null) tx.update(transaction, {'items': linkedItems});
        return {'purchase': {...current, ...patch}};
      });
    }
    if (name != 'savePurchaseReceipt') throw StateError('Unexpected $name');
    final data = Map<String, dynamic>.from(payload['purchase'] as Map);
    final scopeId = data['scopeId'] as String?;
    final shared = scopeId?.startsWith('household:') == true;
    final parent = shared
        ? firestore.doc('wallets/${data['walletId']}')
        : firestore.doc('users/$userId');
    if (shared) {
      final wallet = (await parent.get()).data();
      final members = List<String>.from(wallet?['memberIds'] as List? ?? []);
      if (wallet?['type'] != 'shared' || members.toSet().length < 2 || !members.contains(userId) ||
          HouseholdScopeId.shared(members) != scopeId) {
        throw StateError('A Purchase Nós não pertence a um contexto autorizado.');
      }
    } else if (scopeId != null && scopeId.isNotEmpty && scopeId != 'user:$userId') {
      throw StateError('O escopo pessoal da compra não corresponde ao usuário.');
    }
    await parent.collection('purchases').doc(data['id'] as String).set(data);
  },
);
