import 'package:cloud_firestore/cloud_firestore.dart';

import 'package:cloud_functions/cloud_functions.dart';
import 'package:firebase_auth/firebase_auth.dart';

import '../../../home/data/models/wallet_model.dart';

class UserProfileSummary {
  final String userId;
  final String displayName;
  final String? photoUrl;

  const UserProfileSummary({
    required this.userId,
    required this.displayName,
    this.photoUrl,
  });
}

class UserRepository {
  final FirebaseFirestore _firestore;
  final FirebaseAuth? _auth;
  final Future<Map<String, dynamic>> Function(Map<String, dynamic>)? _sharedProfilesCallable;

  UserRepository({
    FirebaseFirestore? firestore,
    FirebaseAuth? auth,
    Future<Map<String, dynamic>> Function(Map<String, dynamic>)? sharedProfilesCallable,
  }) : _firestore = firestore ?? FirebaseFirestore.instance,
       _auth = auth,
       _sharedProfilesCallable = sharedProfilesCallable;

  Future<void> bootstrapAccount() async {
    await FirebaseFunctions.instance.httpsCallable('bootstrapUserAccount').call();
  }

  Future<String?> getUserDisplayName(String userId) async =>
      (await getUserProfileSummaries([userId]))[userId]?.displayName;

  Future<Map<String, UserProfileSummary>> getUserProfileSummaries(
    Iterable<String> userIds,
  ) async {
    final uid = (_auth ?? FirebaseAuth.instance).currentUser?.uid;
    if (uid == null || !userIds.contains(uid)) return const {};
    final doc = await _firestore.collection('users').doc(uid).get();
    final data = doc.data();
    final name = _readNonEmptyString(data?['displayName']) ??
        _readNonEmptyString(data?['name']);
    if (name == null) return const {};
    return {uid: UserProfileSummary(userId: uid, displayName: name,
      photoUrl: _readNonEmptyString(data?['photoUrl']))};
  }

  Future<Map<String, UserProfileSummary>> getWalletProfileSummaries(
    WalletModel wallet, Iterable<String> memberIds,
  ) {
    if (!wallet.isShared) return getUserProfileSummaries(memberIds);
    return getSharedProfileSummaries(
      walletId: wallet.id, memberIds: memberIds.where(wallet.memberIds.contains),
    );
  }

  Future<Map<String, UserProfileSummary>> getSharedProfileSummaries({
    String? walletId, String? householdId, required Iterable<String> memberIds,
  }) async {
    final ids = memberIds.toSet().toList();
    if (ids.isEmpty) return const {};
    final payload = <String, dynamic>{
      if (walletId != null) 'walletId': walletId,
      if (householdId != null) 'householdId': householdId,
      'memberIds': ids,
    };
    final transport = _sharedProfilesCallable;
    final result = transport == null
        ? (await FirebaseFunctions.instance.httpsCallable('getV1SharedProfiles').call(payload)).data as Map
        : await transport(payload);
    final profiles = result['profiles'] as List;
    return Map.unmodifiable({
      for (final row in profiles.cast<Map>())
        row['userId'] as String: UserProfileSummary(
          userId: row['userId'] as String,
          displayName: _readNonEmptyString(row['displayName']) ?? 'Membro de Nós',
          photoUrl: _readNonEmptyString(row['photoUrl']),
        ),
    });
  }

  String? _readNonEmptyString(
    Object? value,
  ) {
    final normalizedValue = value?.toString().trim();

    if (normalizedValue == null || normalizedValue.isEmpty) {
      return null;
    }

    return normalizedValue;
  }
}
