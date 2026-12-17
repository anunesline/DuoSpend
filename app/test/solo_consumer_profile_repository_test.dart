import 'package:app/features/consumers/data/repositories/firestore_consumer_profile_repository.dart';
import 'package:app/features/consumers/domain/consumer_type.dart';
import 'package:app/features/consumers/domain/services/consumer_bootstrap.dart';
import 'package:app/features/consumers/domain/services/consumer_lifecycle_service.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:firebase_auth_mocks/firebase_auth_mocks.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('principal usa IDs e documentos privados sem migrar perfis ambíguos', () async {
    final db = FakeFirebaseFirestore();
    final old = db.doc('consumers/principal_owner');
    await old.set({'id': 'principal_owner', 'walletId': 'principal', 'name': 'Legado'});
    FirestoreConsumerProfileRepository repository(String uid) =>
        FirestoreConsumerProfileRepository(
          firestore: db,
          auth: MockFirebaseAuth(mockUser: MockUser(uid: uid), signedIn: true),
        );
    final alice = repository('alice');
    final bob = repository('bob');
    await ConsumerBootstrap(alice).initialize(walletId: 'principal');
    await ConsumerBootstrap(alice).initialize(walletId: 'principal');
    await ConsumerBootstrap(bob).initialize(walletId: 'principal');
    final a = ConsumerLifecycleService(alice);
    final b = ConsumerLifecycleService(bob);
    final primary = (await a.getDefaultConsumer('principal'))!;
    final second = (await b.getDefaultConsumer('principal'))!;
    expect(primary.id, isNot(second.id));
    expect(primary.id, isNot('principal_owner'));
    expect((await alice.getByWalletId('principal')).length, 1);
    expect(await alice.getById('principal_owner'), isNull);
    await expectLater(bob.getById(primary.id), throwsStateError);
    final pet = await a.create(walletId: 'principal', name: 'Pet', type: ConsumerType.pet);
    await a.archive(pet.id);
    expect((await alice.getById(pet.id))?.isActive, false);
    expect((await b.getDefaultConsumer('principal'))?.id, second.id);
    expect((await old.get()).data()?['name'], 'Legado');
    expect((await db.collection('consumers').get()).docs.length, 1);
    expect((await db.collection('users/alice/consumers').get()).docs.length, 2);
  });
}
