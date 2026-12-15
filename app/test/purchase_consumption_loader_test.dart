import 'package:app/features/auth/data/repositories/user_repository.dart';
import 'package:app/features/consumption/application/purchase_consumption_loader.dart';
import 'package:app/features/home/data/repositories/wallet_repository.dart';
import 'package:app/features/transactions/data/repositories/firebase_purchase_repository.dart';
import 'fixtures/fake_purchase_repository.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:firebase_auth_mocks/firebase_auth_mocks.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fixtures/purchase_consumption_fixture.dart';

class _UnavailableProfiles extends UserRepository {
  _UnavailableProfiles(FakeFirebaseFirestore firestore)
    : super(firestore: firestore, sharedProfilesCallable: (_) async {
        throw StateError('Profiles unavailable');
      });

  @override
  Future<Map<String, UserProfileSummary>> getUserProfileSummaries(
    Iterable<String> userIds,
  ) async => throw StateError('Profiles unavailable');
}

void main() {
  late FakeFirebaseFirestore firestore;
  late MockFirebaseAuth auth;
  late FirebasePurchaseRepository purchases;
  late PurchaseConsumptionLoader loader;

  setUp(() async {
    firestore = FakeFirebaseFirestore();
    auth = MockFirebaseAuth(
      mockUser: MockUser(uid: 'member-a'),
      signedIn: true,
    );
    purchases = fakePurchaseRepository(firestore: firestore, auth: auth);
    loader = PurchaseConsumptionLoader(
      purchases: purchases,
      wallets: WalletRepository(firestore: firestore, auth: auth),
      users: UserRepository(firestore: firestore, auth: auth,
        sharedProfilesCallable: (data) async {
          expect(data['walletId'], 'shared-wallet');
          return {'profiles': [
            for (final id in data['memberIds'] as List)
              {
                'userId': id,
                'displayName': id == 'member-a' ? 'Nome real A' : 'Nome real B',
                'photoUrl': 'https://example.test/$id.png',
              },
          ]};
        }),
    );
    await firestore
        .doc('wallets/shared-wallet')
        .set(consumptionWallet().toMap());
    await purchases.savePurchase(consumptionPurchase());
    await firestore.doc('users/member-a').set({
      'displayName': 'Nome real A',
      'photoUrl': 'https://example.test/member-a.png',
    });
    await firestore.doc('users/member-b').set({
      'name': 'Nome real B',
      'photoUrl': 'https://example.test/member-b.png',
    });
  });

  test(
    'carrega compra pelo ID exato da transação e perfis reais do contexto',
    () async {
      await purchases.savePurchase(consumptionPurchase(id: 'unrelated'));
      final purchaseReference = firestore.doc(
        'wallets/shared-wallet/purchases/purchase',
      );
      final unrelatedReference = firestore.doc(
        'wallets/shared-wallet/purchases/unrelated',
      );
      final purchaseBefore = (await purchaseReference.get()).data();
      final unrelatedBefore = (await unrelatedReference.get()).data();
      final data = await loader.load(
        transaction: consumptionTransaction(),
        currentUserId: 'member-a',
      );
      expect(data.purchase.id, 'purchase');
      expect(data.purchase.items.map((item) => item.id), ['item-0', 'item-1']);
      expect(data.scopeId, consumptionScope);
      expect(data.members.map((member) => member.userId), [
        'member-a',
        'member-b',
      ]);
      expect(data.members.map((member) => member.displayName), [
        'Nome real A',
        'Nome real B',
      ]);
      expect(data.members.first.photoUrl, 'https://example.test/member-a.png');
      expect(data.members.last.photoUrl, 'https://example.test/member-b.png');
      expect((await purchaseReference.get()).data(), purchaseBefore);
      expect((await unrelatedReference.get()).data(), unrelatedBefore);
    },
  );

  test('parcela resolve a compra original por installmentGroupId', () async {
    await purchases.savePurchase(
      consumptionPurchase(id: 'installment-2').copyWith(merchantName: 'Decoy'),
    );
    final data = await loader.load(
      transaction: consumptionTransaction(
        id: 'installment-2',
        installment: true,
        groupId: 'purchase',
      ),
      currentUserId: 'member-a',
    );
    expect(data.purchase.id, 'purchase');
    expect(data.purchase.merchantName, 'Mercado informado');
  });

  test('parcela sem grupo não escolhe compra pela data ou descrição', () async {
    await expectLater(
      loader.load(
        transaction: consumptionTransaction(installment: true),
        currentUserId: 'member-a',
      ),
      throwsA(
        isA<StateError>().having(
          (error) => error.message,
          'message',
          contains('identificada'),
        ),
      ),
    );
  });

  test('compra ausente retorna erro legível e não cria registro', () async {
    // The fake creates an internal empty placeholder on first read, although
    // the document's exists flag remains false. Prime it before comparing.
    final missing = firestore.doc('users/member-a/purchases/missing');
    expect((await missing.get()).exists, isFalse);
    final missingShared = firestore.doc(
      'wallets/shared-wallet/purchases/missing',
    );
    expect((await missingShared.get()).exists, isFalse);
    final before = firestore.dump();
    await expectLater(
      loader.load(
        transaction: consumptionTransaction(id: 'missing'),
        currentUserId: 'member-a',
      ),
      throwsA(
        isA<StateError>().having(
          (error) => error.message,
          'message',
          contains('não estão disponíveis'),
        ),
      ),
    );
    expect(firestore.dump(), before);
    expect((await missing.get()).exists, isFalse);
  });

  test('compra de outra carteira não abre mesmo com o mesmo ID', () async {
    await firestore.doc('wallets/shared-wallet/purchases/purchase').delete();
    await firestore
        .doc('wallets/other-wallet')
        .set(consumptionWallet().copyWith(id: 'other-wallet').toMap());
    await purchases.savePurchase(
      consumptionPurchase().copyWith(walletId: 'other-wallet'),
    );
    await expectLater(
      loader.load(
        transaction: consumptionTransaction(),
        currentUserId: 'member-a',
      ),
      throwsStateError,
    );
  });

  test('autoria não restringe leitura de Purchase Nós', () async {
    await purchases.savePurchase(
      consumptionPurchase().copyWith(userId: 'member-b'),
    );
    final data = await loader.load(
      transaction: consumptionTransaction(),
      currentUserId: 'member-a',
    );
    expect(data.purchase.userId, 'member-b');
  });

  test('outro household não é aceito apesar do mesmo usuário atual', () async {
    await expectLater(
      purchases.savePurchase(
        consumptionPurchase(scopeId: 'household:member-a|member-c'),
      ),
      throwsStateError,
    );
  });

  test('carteira removida ou sem o usuário não fornece contexto', () async {
    await firestore.doc('wallets/shared-wallet').delete();
    await expectLater(
      loader.load(
        transaction: consumptionTransaction(),
        currentUserId: 'member-a',
      ),
      throwsStateError,
    );
    await firestore
        .doc('wallets/shared-wallet')
        .set(
          consumptionWallet()
              .copyWith(
                ownerId: 'other-owner',
                memberIds: ['other-owner', 'member-b'],
              )
              .toMap(),
        );
    await expectLater(
      loader.load(
        transaction: consumptionTransaction(),
        currentUserId: 'member-a',
      ),
      throwsStateError,
    );
  });

  test(
    'Solo inclui apenas usuário real mesmo com perfil de parceiro disponível',
    () async {
      await purchases.savePurchase(
        consumptionPurchase(scopeId: 'user:member-a'),
      );
      await firestore
          .doc('wallets/shared-wallet')
          .set(consumptionWallet(shared: false).toMap());
      final data = await loader.load(
        transaction: consumptionTransaction(),
        currentUserId: 'member-a',
      );
      expect(data.scopeId, 'user:member-a');
      expect(data.members.map((member) => member.userId), ['member-a']);
      expect(data.members.single.displayName, 'Nome real A');
    },
  );

  test(
    'compra antiga usa contexto comprovado da carteira sem migrar documento',
    () async {
      final legacy = consumptionPurchase(scopeId: null).toMap()
        ..remove('scopeId')
        ..remove('merchantName')
        ..remove('createdAt')
        ..remove('updatedAt');
      await firestore.doc('users/member-a/purchases/purchase').set(legacy);
      await firestore.doc('wallets/shared-wallet/purchases/purchase').delete();
      final before = firestore.dump();
      await expectLater(
        loader.load(
          transaction: consumptionTransaction(),
          currentUserId: 'member-a',
        ),
        throwsStateError,
      );
      expect(firestore.dump(), before);
    },
  );

  test(
    'perfis indisponíveis mantêm só membros verificados e sem avatar inventado',
    () async {
      final unavailableLoader = PurchaseConsumptionLoader(
        purchases: purchases,
        wallets: WalletRepository(firestore: firestore, auth: auth),
        users: _UnavailableProfiles(firestore),
      );
      final data = await unavailableLoader.load(
        transaction: consumptionTransaction(),
        currentUserId: 'member-a',
      );
      expect(data.members.map((member) => member.userId), [
        'member-a',
        'member-b',
      ]);
      expect(data.members.map((member) => member.displayName), [
        'Você',
        'Parceiro',
      ]);
      expect(data.members.every((member) => member.photoUrl == null), isTrue);
    },
  );
}
