import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:firebase_auth_mocks/firebase_auth_mocks.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:app/features/budgets/data/repositories/budget_repository.dart';
import 'package:app/features/budgets/domain/models/budget.dart';
import 'package:app/features/budgets/data/models/budget_model.dart';
import 'package:app/features/home/data/models/wallet_model.dart';

void main() {
  const owner = 'owner';
  MockFirebaseAuth auth(String uid) => MockFirebaseAuth(mockUser: MockUser(uid: uid), signedIn: true);
  WalletModel wallet({bool shared = false}) => WalletModel(id: 'wallet', name: 'Carteira', balance: 0, type: shared ? WalletType.shared : WalletType.individual, ownerId: owner, memberIds: shared ? const [owner, 'member'] : const [owner], createdAt: DateTime(2026, 8, 1), updatedAt: DateTime(2026, 8, 1));
  Budget budget({String userId = owner}) => Budget(id: 'budget', walletId: 'wallet', category: 'Mercado', month: DateTime(2026, 8), limitAmount: 400, createdByUserId: userId, createdAt: DateTime(2026, 8, 1), updatedAt: DateTime(2026, 8, 1));


  test('documentos antigos continuam sendo orçamentos de um único mês', () {
    final legacy = BudgetModel.fromMap({
      'id': 'legacy',
      'walletId': 'wallet',
      'category': 'Mercado',
      'month': '2026-08-01T00:00:00.000',
      'limitAmount': 400,
      'createdByUserId': owner,
      'status': 'active',
      'createdAt': '2026-08-01T00:00:00.000',
      'updatedAt': '2026-08-01T00:00:00.000',
    });
    expect(legacy.isRecurring, isFalse);
    expect(legacy.recurrenceEndMonth, isNull);
  });

  test('persiste orçamento individual no usuário autenticado', () async {
    final firestore = FakeFirebaseFirestore();
    final repository = BudgetRepository(firestore: firestore, auth: auth(owner));
    await repository.create(budget: budget(), wallet: wallet());
    expect((await repository.getByWallet(wallet: wallet())).single.category, 'Mercado');
    expect((await firestore.collection('users').doc(owner).collection('budgets').doc('budget').get()).exists, isTrue);
  });

  test('autor administra orçamento Nós; titular não autor só consulta', () async {
    final firestore = FakeFirebaseFirestore();
    final ownerRepository = BudgetRepository(firestore: firestore, auth: auth(owner));
    final sharedWallet = wallet(shared: true);
    final memberRepository = BudgetRepository(firestore: firestore, auth: auth('member'));
    final created = budget(userId: 'member');
    await memberRepository.create(budget: created, wallet: sharedWallet);
    expect((await ownerRepository.getByWallet(wallet: sharedWallet)).single.id, 'budget');
    await expectLater(ownerRepository.update(
      budget: created.copyWith(limitAmount: 999), wallet: sharedWallet,
    ), throwsStateError);
    await expectLater(ownerRepository.changeStatus(
      budget: created, status: BudgetStatus.archived, wallet: sharedWallet,
    ), throwsStateError);
    await expectLater(ownerRepository.deleteFromMonth(
      budget: created, month: created.month, wallet: sharedWallet,
    ), throwsStateError);
    final edited = await memberRepository.update(
      budget: created.copyWith(category: 'Lazer', limitAmount: 500),
      wallet: sharedWallet,
    );
    final paused = await memberRepository.changeStatus(
      budget: edited,
      status: BudgetStatus.paused,
      wallet: sharedWallet,
    );
    final resumed = await memberRepository.changeStatus(
      budget: paused,
      status: BudgetStatus.active,
      wallet: sharedWallet,
    );
    final archived = await memberRepository.changeStatus(
      budget: resumed,
      status: BudgetStatus.archived,
      wallet: sharedWallet,
    );
    final restored = await memberRepository.changeStatus(
      budget: archived,
      status: BudgetStatus.active,
      wallet: sharedWallet,
    );

    expect(restored.id, created.id);
    expect(restored.category, 'Lazer');
    expect(restored.limitAmount, 500);
    expect(restored.status, BudgetStatus.active);
  });


  test('não membro não consegue consultar orçamento compartilhado', () async {
    final firestore = FakeFirebaseFirestore();
    final sharedWallet = wallet(shared: true);
    final ownerRepository = BudgetRepository(
      firestore: firestore,
      auth: auth(owner),
    );
    await ownerRepository.create(budget: budget(), wallet: sharedWallet);
    final outsiderRepository = BudgetRepository(
      firestore: firestore,
      auth: auth('outsider'),
    );

    await expectLater(
      outsiderRepository.getByWallet(wallet: sharedWallet),
      throwsStateError,
    );
  });

  test('outro usuário não pode administrar orçamento individual', () async {
    final firestore = FakeFirebaseFirestore();
    final ownerRepository = BudgetRepository(firestore: firestore, auth: auth(owner));
    final soloWallet = wallet();
    final created = budget();
    await ownerRepository.create(budget: created, wallet: soloWallet);
    final otherRepository = BudgetRepository(
      firestore: firestore,
      auth: auth('other'),
    );

    await expectLater(
      otherRepository.changeStatus(
        budget: created,
        status: BudgetStatus.paused,
        wallet: soloWallet,
      ),
      throwsStateError,
    );
  });

  test('atualização mantém um único documento de orçamento', () async {
    final firestore = FakeFirebaseFirestore();
    final repository = BudgetRepository(firestore: firestore, auth: auth(owner));
    final item = budget();
    await repository.create(budget: item, wallet: wallet());
    await repository.update(budget: item.copyWith(limitAmount: 500), wallet: wallet());
    final budgets = await repository.getByWallet(wallet: wallet());
    expect(budgets, hasLength(1));
    expect(budgets.single.limitAmount, 500);
  });

  test('criador administra orçamento compartilhado', () async {
    final firestore = FakeFirebaseFirestore();
    final repository = BudgetRepository(firestore: firestore, auth: auth(owner));
    final sharedWallet = wallet(shared: true);
    final created = budget();
    await repository.create(budget: created, wallet: sharedWallet);

    final edited = await repository.update(
      budget: created.copyWith(category: 'Lazer', limitAmount: 500),
      wallet: sharedWallet,
    );
    final paused = await repository.changeStatus(
      budget: edited,
      status: BudgetStatus.paused,
      wallet: sharedWallet,
    );
    final resumed = await repository.changeStatus(
      budget: paused,
      status: BudgetStatus.active,
      wallet: sharedWallet,
    );
    final archived = await repository.changeStatus(
      budget: resumed,
      status: BudgetStatus.archived,
      wallet: sharedWallet,
    );
    final restored = await repository.changeStatus(
      budget: archived,
      status: BudgetStatus.active,
      wallet: sharedWallet,
    );

    expect(restored.id, created.id);
    expect(restored.category, 'Lazer');
    expect(restored.limitAmount, 500);
    expect(restored.status, BudgetStatus.active);
  });

  test('atualização preserva campos imutáveis persistidos', () async {
    final firestore = FakeFirebaseFirestore();
    final repository = BudgetRepository(
      firestore: firestore,
      auth: auth(owner),
    );
    final original = budget();
    await repository.create(budget: original, wallet: wallet());

    final tamperedUpdate = Budget(
      id: original.id,
      walletId: 'wallet-alterada',
      category: 'Lazer',
      month: DateTime(2026, 9),
      limitAmount: 500,
      createdByUserId: 'outro-usuario',
      status: BudgetStatus.paused,
      createdAt: DateTime(2020, 1, 1),
      updatedAt: DateTime(2026, 8, 25),
    );

    final updated = await repository.update(
      budget: tamperedUpdate,
      wallet: wallet(),
    );
    final persisted = (await repository.getByWallet(wallet: wallet())).single;

    expect(updated.id, original.id);
    expect(persisted.id, original.id);
    expect(persisted.walletId, original.walletId);
    expect(persisted.createdByUserId, original.createdByUserId);
    expect(persisted.createdAt, original.createdAt);
    expect(persisted.category, 'Lazer');
    expect(persisted.month, DateTime(2026, 9));
    expect(persisted.limitAmount, 500);
    expect(persisted.status, BudgetStatus.paused);
  });
}
