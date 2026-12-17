import 'dart:convert';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';

import '../../domain/consumer_profile_entity.dart';
import '../../domain/repositories/consumer_profile_repository.dart';
import '../mappers/consumer_profile_mapper.dart';
import '../models/consumer_profile_model.dart';

class FirestoreConsumerProfileRepository
    implements ConsumerProfileRepository, ScopedConsumerIds {
  final FirebaseFirestore _firestore;
  final FirebaseAuth? auth;
  final ConsumerProfileMapper _mapper;
  static const _soloAlias = 'principal';
  static const _soloIdMarker = 'orbit-solo-v1:';

  FirestoreConsumerProfileRepository({
    FirebaseFirestore? firestore,
    this.auth,
    ConsumerProfileMapper? mapper,
  })  : _firestore = firestore ?? FirebaseFirestore.instance,
        _mapper = mapper ?? const ConsumerProfileMapper();

  CollectionReference<Map<String, dynamic>> get _collection {
    return _firestore.collection('consumers');
  }

  String _requireUid() {
    final uid = (auth ?? FirebaseAuth.instance).currentUser?.uid;
    if (uid == null || uid.isEmpty) throw StateError('Usuário não autenticado.');
    return uid;
  }

  String _soloIdPrefix(String uid) =>
      '$_soloIdMarker${base64Url.encode(utf8.encode(uid)).replaceAll('=', '')}:';

  CollectionReference<Map<String, dynamic>> _soloProfiles(String uid) =>
      _firestore.collection('users').doc(uid).collection('consumers');

  @override
  String consumerIdFor(String walletId, String key) => walletId == _soloAlias
      ? '${_soloIdPrefix(_requireUid())}$key'
      : '${walletId}_$key';

  DocumentReference<Map<String, dynamic>> _profileReference(String id) {
    if (!id.startsWith(_soloIdMarker)) return _collection.doc(id);
    final uid = _requireUid();
    if (!id.startsWith(_soloIdPrefix(uid))) {
      throw StateError('Perfil de consumo fora da conta atual.');
    }
    return _soloProfiles(uid).doc(id);
  }

  @override
  Future<List<ConsumerProfileEntity>> getAll() async {
    throw UnsupportedError('Consulte os perfis pela carteira autorizada.');
  }

  @override
  Future<List<ConsumerProfileEntity>> getByWalletId(
    String walletId,
  ) async {
    final uid = walletId == _soloAlias ? _requireUid() : null;
    final snapshot = uid != null
        ? await _soloProfiles(uid).get()
        : await _collection
        .where(
          'walletId',
          isEqualTo: walletId,
        )
        .get();
    if (uid != null && _requireUid() != uid) {
      throw StateError('Sessão alterada durante a consulta.');
    }

    return snapshot.docs
        .map((doc) => ConsumerProfileModel.fromMap(doc.data()))
        .where((profile) => profile.walletId == walletId &&
            (uid == null || profile.id.startsWith(_soloIdPrefix(uid))))
        .map(_mapper.toEntity)
        .toList();
  }

  @override
  Future<ConsumerProfileEntity?> getById(
    String id,
  ) async {
    final doc = await _profileReference(id).get();

    if (!doc.exists || doc.data() == null) {
      return null;
    }

    final model = ConsumerProfileModel.fromMap(doc.data()!);
    if (model.walletId == _soloAlias && !id.startsWith(_soloIdMarker)) {
      return null;
    }

    return _mapper.toEntity(model);
  }

  @override
  Future<void> save(
    ConsumerProfileEntity consumer,
  ) async {
    final model = _mapper.toModel(consumer);
    if ((consumer.walletId == _soloAlias) !=
        consumer.id.startsWith(_soloIdMarker)) {
      throw StateError('Perfil Solo sem vínculo comprovado com a conta.');
    }

    await _profileReference(consumer.id).set(
          model.toMap(),
          SetOptions(merge: true),
        );
  }

  @override
  Future<void> delete(
    String id,
  ) async {
    await _profileReference(id).delete();
  }
}
