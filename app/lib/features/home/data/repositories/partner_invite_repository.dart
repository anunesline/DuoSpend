import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:firebase_auth/firebase_auth.dart';

import '../../../auth/data/repositories/user_repository.dart';
import '../models/partner_invite_model.dart';

class PartnerInviteRepository {
  static const String _collection = 'partnerInvites';

  final FirebaseFirestore _firestore;
  final FirebaseAuth _auth;
  final UserRepository _userRepository;

  PartnerInviteRepository({
    FirebaseFirestore? firestore,
    FirebaseAuth? auth,
    UserRepository? userRepository,
  }) : _firestore = firestore ?? FirebaseFirestore.instance,
       _auth = auth ?? FirebaseAuth.instance,
       _userRepository = userRepository ?? UserRepository();

  String? get currentUserId => _auth.currentUser?.uid;

  String? get currentUserEmail => _auth.currentUser?.email;

  Future<PartnerInviteModel> createInvite({
    required String walletId,
    required String invitedEmail,
    DateTime? expiresAt,
  }) async {
    final userId = _requireAuthenticatedUserId();
    final normalizedWalletId = walletId.trim();
    final normalizedEmail = invitedEmail.trim().toLowerCase();

    if (normalizedWalletId.isEmpty) {
      throw ArgumentError.value(
        walletId,
        'walletId',
        'A carteira do convite não pode ficar vazia.',
      );
    }

    if (normalizedEmail.isEmpty) {
      throw ArgumentError.value(
        invitedEmail,
        'invitedEmail',
        'Informe um e-mail válido.',
      );
    }

    final document = _firestore.collection(_collection).doc();
    final now = DateTime.now();

    final invite = PartnerInviteModel(
      id: document.id,
      walletId: normalizedWalletId,
      inviterUserId: userId,
      invitedEmail: normalizedEmail,
      expiresAt: expiresAt,
      createdAt: now,
      updatedAt: now,
    );

    await document.set(invite.toMap());

    return invite;
  }

  Future<List<PartnerInviteModel>> getSentInvites() async {
    final userId = _requireAuthenticatedUserId();

    final snapshot = await _firestore
        .collection(_collection)
        .where('inviterUserId', isEqualTo: userId)
        .orderBy('createdAt', descending: true)
        .get();

    return snapshot.docs
        .map(_inviteFromDocument)
        .toList(growable: false);
  }

  Future<List<PartnerInviteModel>> getReceivedInvites() async {
    if (_auth.currentUser?.emailVerified != true) return [];
    final email = currentUserEmail?.trim().toLowerCase();

    if (email == null || email.isEmpty) {
      return [];
    }

    final snapshot = await _firestore
        .collection(_collection)
        .where('invitedEmail', isEqualTo: email)
        .where(
          'status',
          isEqualTo: PartnerInviteStatus.pending.value,
        )
        .get();

    return snapshot.docs
        .map(_inviteFromDocument)
        .toList(growable: false);
  }

  Future<String> getInviterDisplayName(
    PartnerInviteModel invite,
  ) async {
    final inviterUserId = invite.inviterUserId.trim();

    if (inviterUserId.isEmpty) {
      return 'Usuário do DuoSpend';
    }

    final displayName = await _userRepository.getUserDisplayName(
      inviterUserId,
    );

    if (displayName == null || displayName.trim().isEmpty) {
      return 'Usuário do DuoSpend';
    }

    return displayName.trim();
  }

  Future<void> acceptInvite(
    PartnerInviteModel invite,
  ) async {
    final normalizedInviteId = invite.id.trim();

    if (normalizedInviteId.isEmpty) {
      throw ArgumentError.value(
        invite.id,
        'invite.id',
        'O convite precisa possuir um ID.',
      );
    }

    await FirebaseFunctions.instance.httpsCallable('acceptPartnerInvite').call({
      'inviteId': normalizedInviteId,
    });
  }

  Future<void> declineInvite(
    PartnerInviteModel invite,
  ) async {
    final declinedInvite = invite.decline();

    await _firestore
        .collection(_collection)
        .doc(invite.id)
        .update({
          'status': declinedInvite.status.value,
          'updatedAt': declinedInvite.updatedAt.toIso8601String(),
        });
  }

  Future<void> cancelInvite(
    PartnerInviteModel invite,
  ) async {
    final cancelledInvite = invite.cancel();

    await _firestore
        .collection(_collection)
        .doc(invite.id)
        .update({
          'status': cancelledInvite.status.value,
          'updatedAt': cancelledInvite.updatedAt.toIso8601String(),
        });
  }

  Future<PartnerInviteModel?> getInviteById(
    String inviteId,
  ) async {
    final normalizedInviteId = inviteId.trim();

    if (normalizedInviteId.isEmpty) {
      return null;
    }

    final snapshot = await _firestore
        .collection(_collection)
        .doc(normalizedInviteId)
        .get();

    if (!snapshot.exists || snapshot.data() == null) {
      return null;
    }

    return _inviteFromDocument(snapshot);
  }

  PartnerInviteModel _inviteFromDocument(
    DocumentSnapshot<Map<String, dynamic>> document,
  ) {
    final data = Map<String, dynamic>.from(
      document.data() ?? {},
    );

    data['id'] ??= document.id;

    return PartnerInviteModel.fromMap(data);
  }

  User _requireAuthenticatedUser() {
    final user = _auth.currentUser;

    if (user == null) {
      throw StateError('Usuário não autenticado.');
    }

    return user;
  }

  String _requireAuthenticatedUserId() {
    return _requireAuthenticatedUser().uid;
  }
}
