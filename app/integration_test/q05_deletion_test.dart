import 'dart:convert';

import 'package:app/features/transactions/data/models/transaction_model.dart';
import 'package:app/features/transactions/domain/services/transaction_maintenance_service.dart';
import 'package:app/features/home/data/repositories/wallet_repository.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:http/http.dart' as http;

import 'firebase_emulator_bootstrap.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('Q-05 deletes pending Solo and Nos and preserves card purchase', (
    tester,
  ) async {
    const uid = String.fromEnvironment('Q05_DELETION_UID');
    if (uid.isEmpty) throw StateError('Q05_DELETION_UID sintético obrigatório');
    final app = await initializeOrbitEmulators(name: 'q05-deletion-demo', configureFunctions: false);
    final auth = FirebaseAuth.instanceFor(app: app);
    final firestore = FirebaseFirestore.instanceFor(app: app);
    await auth.signInWithEmailAndPassword(
      email: '$uid@example.test',
      password: 'OrbitLocalDeletion123!',
    );
    expect(auth.currentUser?.uid, uid);
    // Use the real callable protocol on the fixed emulator endpoint, without
    // Firebase Installations (which has no local emulator).
    Future<Map<String, dynamic>> call(String name, Map<String, dynamic> data) async {
      if (name != 'deletePendingTransactions') throw StateError('Callable fora do escopo');
      final token = await auth.currentUser!.getIdToken();
      final response = await http.post(Uri.http('$emulatorHost:$emulatorFunctionsPort',
          '/$emulatorProjectId/us-central1/$name'),
        headers: {'Content-Type': 'application/json', 'Authorization': 'Bearer $token'},
        body: jsonEncode({'data': data}),
      ).timeout(const Duration(seconds: 30));
      final body = jsonDecode(response.body) as Map<String, dynamic>;
      if (response.statusCode != 200) throw StateError('${(body['error'] as Map?)?['message']}');
      return Map<String, dynamic>.from(body['result'] as Map);
    }
    final service = TransactionMaintenanceService(
      auth: auth,
      firestore: firestore,
      walletRepository: WalletRepository(auth: auth, firestore: firestore),
      financialCallable: call,
    );
    final now = DateTime(2026, 12, 6);
    final solo = '$uid-solo';
    final shared = '$uid-shared';
    TransactionModel row(String id, String walletId, String paymentMethod) =>
        TransactionModel(id: id, walletId: walletId, description: 'Fixture',
          type: 'expense', value: 10, date: now, createdAt: now,
          financialStatus: 'pending', paymentMethod: paymentMethod, category: '', subcategory: '');

    await service.deleteTransaction(row('solo', solo, 'pix'));
    await service.deleteTransaction(row('shared', shared, 'pix'));
    await expectLater(
      service.deleteTransaction(row('card', shared, 'creditCard')),
      throwsStateError,
    );
    for (final (id, wallet, isShared) in [('solo', solo, false), ('shared', shared, true)]) {
      final replay = await call('deletePendingTransactions', {
        'transactionId': id, 'walletId': wallet, 'shared': isShared,
      });
      expect(replay['deleted'], 0);
    }
    await expectLater(call('deletePendingTransactions', {
      'transactionId': 'card', 'walletId': shared, 'shared': true,
    }), throwsA(isA<StateError>().having(
      (error) => error.message, 'reason', 'transaction_maintenance_protected_history',
    )));
  });
}
