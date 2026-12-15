import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
// This is FlutterFire's test fixture, not a runtime dependency.
// ignore: depend_on_referenced_packages
import 'package:firebase_core_platform_interface/test.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

// Transport only. No Firebase client in these tests can contact a backend.
// The real authorization and projection are covered by the Emulator suite.
Future<void> mockWalletReadTransport(FirebaseFirestore db, FirebaseAuth auth) async {
  setupFirebaseCoreMocks();
  await Firebase.initializeApp();
  const channel = BasicMessageChannel<Object?>(
    'dev.flutter.pigeon.cloud_functions_platform_interface.CloudFunctionsHostApi.call',
    StandardMessageCodec(),
  );
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  messenger.setMockDecodedMessageHandler(channel, (message) async {
    final request = (message as List).single as Map;
    final data = request['parameters'] as Map;
    final uid = auth.currentUser!.uid;
    Future<List<Map<String, dynamic>>> rows(Query<Map<String, dynamic>> query) async =>
        (await query.get()).docs.map((doc) => {...doc.data(), 'id': doc.id}).toList();
    switch (request['functionName']) {
      case 'listV1Cards':
        return [{'cards': await rows(db.collection('creditCards').where('ownerMemberId', isEqualTo: uid))}];
      case 'listV1CardInvoices':
        return [{'invoices': await rows(db.collection('creditCards').doc(data['cardId'] as String).collection('invoices'))}];
      case 'listV1SavingsGoals':
        return [{'goals': await rows(db.collection('savingsGoals').where('walletId', isEqualTo: data['walletId'])
            .where('memberIds', arrayContains: uid)), 'nextCursor': null}];
      default:
        return ['unimplemented', 'Callable inesperada no teste: ${request['functionName']}', null];
    }
  });
}
