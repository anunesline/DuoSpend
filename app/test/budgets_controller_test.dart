import 'package:app/features/budgets/data/repositories/budget_repository.dart';
import 'package:app/features/budgets/domain/models/budget.dart';
import 'package:app/features/budgets/presentation/controllers/budgets_controller.dart';
import 'package:app/features/home/data/models/wallet_model.dart';
import 'package:app/features/transactions/data/repositories/transaction_repository.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:firebase_auth_mocks/firebase_auth_mocks.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const owner = 'owner';

  MockFirebaseAuth auth() => MockFirebaseAuth(
    mockUser: MockUser(uid: owner),
    signedIn: true,
  );

  WalletModel wallet(String id, {bool shared = false}) => WalletModel(
    id: id,
    name: id,
    balance: 0,
    type: shared ? WalletType.shared : WalletType.individual,
    ownerId: owner,
    memberIds: const [owner],
    createdAt: DateTime(2026, 9, 1),
    updatedAt: DateTime(2026, 9, 1),
  );

  Budget budget({
    required String id,
    required String walletId,
    required DateTime month,
  }) => Budget(
    id: id,
    walletId: walletId,
    category: 'Mercado',
    month: month,
    limitAmount: 400,
    createdByUserId: owner,
    createdAt: DateTime(2026, 9, 1),
    updatedAt: DateTime(2026, 9, 1),
  );

  BudgetsController controller({
    required FakeFirebaseFirestore firestore,
    required WalletModel primary,
    required List<WalletModel> scopes,
  }) => BudgetsController(
    wallet: primary,
    currentUserId: owner,
    transactions: const [],
    availableWallets: scopes,
    repository: BudgetRepository(firestore: firestore, auth: auth()),
    transactionRepository: TransactionRepository(
      firestore: firestore,
      auth: auth(),
    ),
  );

  test('mantém orçamento de outubro somente na competência selecionada',
      () async {
    final firestore = FakeFirebaseFirestore();
    final solo = wallet('solo');
    final repository = BudgetRepository(firestore: firestore, auth: auth());
    final october = budget(
      id: 'october-budget',
      walletId: solo.id,
      month: DateTime(2026, 10),
    );
    await repository.create(budget: october, wallet: solo);

    final subject = controller(
      firestore: firestore,
      primary: solo,
      scopes: [solo],
    );
    await subject.load();

    expect(subject.forMonth(DateTime(2026, 9)), isEmpty);
    expect(subject.forMonth(DateTime(2026, 10)).single.budget.id, october.id);
    expect(subject.forMonth(DateTime(2026, 11)), isEmpty);

    final reloaded = controller(
      firestore: firestore,
      primary: solo,
      scopes: [solo],
    );
    await reloaded.load();
    expect(reloaded.forMonth(DateTime(2026, 10)).single.budget.month,
        DateTime(2026, 10));
  });


  test('recorrência projeta meses, preserva versões anteriores e encerra meses futuros', () async {
    final firestore = FakeFirebaseFirestore();
    final solo = wallet('solo');
    final repository = BudgetRepository(firestore: firestore, auth: auth());
    final subject = controller(firestore: firestore, primary: solo, scopes: [solo]);

    final created = await subject.create(
      category: 'Mercado',
      month: DateTime(2026, 10),
      limitAmount: 400,
      isRecurring: true,
    );
    expect(created, isNotNull);
    await subject.load();
    expect(subject.forMonth(DateTime(2026, 11)).single.budget.limitAmount, 400);

    final december = subject.forMonth(DateTime(2026, 12)).single.budget;
    final revised = await subject.update(
      december,
      category: 'Mercado',
      month: DateTime(2026, 12),
      limitAmount: 600,
      isRecurring: true,
    );
    expect(revised, isNotNull);
    expect(subject.forMonth(DateTime(2026, 11)).single.budget.limitAmount, 400);
    expect(subject.forMonth(DateTime(2026, 12)).single.budget.limitAmount, 600);
    expect(subject.forMonth(DateTime(2027, 1)).single.budget.limitAmount, 600);

    final january = subject.forMonth(DateTime(2027, 1)).single.budget;
    expect(await subject.removeFromMonth(january, DateTime(2027, 1)), isTrue);
    expect(subject.forMonth(DateTime(2026, 12)), hasLength(1));
    expect(subject.forMonth(DateTime(2027, 1)), isEmpty);

    final stored = await repository.getByWallet(wallet: solo);
    expect(stored, hasLength(2));
    expect(stored.every((item) => item.recurrenceEndMonth != null), isTrue);
  });

  test('edita e altera status no escopo persistido do orçamento', () async {
    final firestore = FakeFirebaseFirestore();
    final solo = wallet('solo');
    final shared = wallet('shared', shared: true);
    final repository = BudgetRepository(firestore: firestore, auth: auth());
    final october = budget(
      id: 'shared-october-budget',
      walletId: shared.id,
      month: DateTime(2026, 10),
    );
    await repository.create(budget: october, wallet: shared);

    final subject = controller(
      firestore: firestore,
      primary: solo,
      scopes: [solo, shared],
    );
    await subject.load();
    final loaded = subject.forMonth(DateTime(2026, 10)).single.budget;

    final edited = await subject.update(
      loaded,
      category: 'Lazer',
      month: DateTime(2026, 10),
      limitAmount: 500,
    );
    final paused = await subject.changeStatus(edited!, BudgetStatus.paused);
    final archived = await subject.changeStatus(paused!, BudgetStatus.archived);
    final restored = await subject.changeStatus(archived!, BudgetStatus.active);
    final persisted =
        (await repository.getByWallet(wallet: shared)).single;

    expect(restored!.id, october.id);
    expect(persisted.id, october.id);
    expect(persisted.walletId, shared.id);
    expect(persisted.month, DateTime(2026, 10));
    expect(persisted.category, 'Lazer');
    expect(persisted.limitAmount, 500);
    expect(persisted.status, BudgetStatus.active);
    expect(subject.errorMessage, isNull);
  });
}
