import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:firebase_auth_mocks/firebase_auth_mocks.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:app/features/home/data/models/wallet_model.dart';
import 'package:app/features/home/data/repositories/wallet_repository.dart';
import 'package:app/features/transactions/data/models/transaction_model.dart';
import 'package:app/features/transactions/data/repositories/transaction_repository.dart';
import 'package:app/features/transactions/data/repositories/balance_settlement_repository.dart';
import 'package:app/features/transactions/domain/purchase/services/balance_settlement_synchronizer.dart';
import 'package:app/features/transactions/domain/calendar/financial_calendar_service.dart';
import 'package:app/features/transactions/domain/services/transaction_maintenance_service.dart';

void main() {
  const userId = 'aline';

  MockFirebaseAuth auth() =>
      MockFirebaseAuth(mockUser: MockUser(uid: userId), signedIn: true);

  WalletModel wallet() => WalletModel(
    id: 'solo',
    name: 'Solo',
    balance: 0,
    ownerId: userId,
    memberIds: const [userId],
    createdAt: DateTime(2026, 9, 1),
    updatedAt: DateTime(2026, 9, 1),
  );

  TransactionModel template() => TransactionModel(
    id: 'series-template',
    description: 'Conta',
    value: 30,
    type: 'expense',
    date: DateTime(2026, 9, 10),
    walletId: 'solo',
    paidByMemberId: userId,
    paymentMethod: 'pix',
    financialStatus: 'pending',
    category: 'Casa',
    subcategory: 'Conta',
    isRecurring: true,
    recurringId: 'series-1',
    recurringFrequency: 'monthly',
    recurringStartDate: DateTime(2026, 9, 10),
  );

  Future<(TransactionMaintenanceService, TransactionRepository)> setup(
    FakeFirebaseFirestore firestore,
  ) async {
    final account = wallet();
    await firestore.collection('wallets').doc(account.id).set(account.toMap());
    await firestore
        .collection('users')
        .doc(userId)
        .collection('transactions')
        .doc('series-template')
        .set(template().toMap());
    return (
      TransactionMaintenanceService(
        firestore: firestore,
        auth: auth(),
        walletRepository: WalletRepository(firestore: firestore, auth: auth()),
        financialCallable: (name, data) async {
          expect(name, 'editRecurringOccurrence');
          expect(data['walletId'], account.id);
          expect(data['shared'], false);
          final rows = firestore.collection('users/$userId/transactions');
          final source = rows.doc(data['transactionId'] as String);
          final before = (await source.get()).data()!;
          final date = DateTime.parse(data['occurrenceDay'] as String);
          final editedId = '${source.id}-${date.toIso8601String()}';
          final edited = {...before, ...(data['patch'] as Map<String, dynamic>), 'id': editedId, 'isRecurring': false};
          final following = rows.doc('future-template');
          var next = DateTime(date.year, date.month + 1, date.day);
          while ((await rows.doc('${source.id}-${next.toIso8601String()}').get()).exists) {
            next = DateTime(next.year, next.month + 1, next.day);
          }
          final batch = firestore.batch();
          if (date.month == 9) {
            batch.delete(source);
          } else {
            batch.update(source, {'recurringNeverEnds': false,
              'recurringEndDate': DateTime(date.year, date.month - 1, date.day).toIso8601String()});
          }
          batch.set(rows.doc(editedId), edited);
          if (before['recurringNeverEnds'] == true || !next.isAfter(DateTime.parse(before['recurringEndDate'] as String))) {
            batch.set(following, {...(data['scope'] == 'thisAndFollowing' ? edited : before),
              'id': following.id, 'isRecurring': true, 'date': next.toIso8601String(),
              'recurringStartDate': next.toIso8601String()});
          }
          await batch.commit();
          return {'transaction': edited};
        },
        settlementSynchronizer: BalanceSettlementSynchronizer(
          transactionRepository: TransactionRepository(
            firestore: firestore,
            auth: auth(),
          ),
          settlementRepository: BalanceSettlementRepository(
            firestore: firestore,
            auth: auth(),
          ),
        ),
      ),
      TransactionRepository(firestore: firestore, auth: auth()),
    );
  }

  List<double> projectedValues(List<TransactionModel> transactions) {
    final projection = const FinancialCalendarService().buildProjection(
      currentBalance: 0,
      transactions: transactions,
      invoices: const [],
      rangeStart: DateTime(2026, 9, 1),
      rangeEnd: DateTime(2026, 11, 30),
      now: DateTime(2026, 9, 1),
    );
    return projection.entries.map((entry) => entry.value).toList();
  }

  test('Somente esta preserva as ocorrências anterior e posterior', () async {
    final firestore = FakeFirebaseFirestore();
    final (service, repository) = await setup(firestore);

    await service.updateRecurringOccurrence(
      original: template(),
      occurrenceDate: DateTime(2026, 10, 10),
      scope: RecurringEditScope.onlyThis,
      description: 'Conta',
      value: 35,
      date: DateTime(2026, 10, 10),
      category: 'Casa',
      subcategory: 'Conta',
    );

    final persisted = await repository.getTransactions();
    expect(projectedValues(persisted), [30, 35, 30]);
    expect(
      persisted.where((item) => item.recurringId == 'series-1'),
      hasLength(3),
    );
  });

  test(
    'Esta e as próximas preserva o passado e atualiza o trecho futuro',
    () async {
      final firestore = FakeFirebaseFirestore();
      final (service, repository) = await setup(firestore);

      await service.updateRecurringOccurrence(
        original: template(),
        occurrenceDate: DateTime(2026, 10, 10),
        scope: RecurringEditScope.thisAndFollowing,
        description: 'Conta nova',
        value: 35,
        date: DateTime(2026, 10, 10),
        category: 'Casa',
        subcategory: 'Conta',
        notes: 'alterada',
      );

      final persisted = await repository.getTransactions();
      expect(projectedValues(persisted), [30, 35, 35]);
      expect(
        persisted
            .where((item) => item.date.isBefore(DateTime(2026, 10, 1)))
            .single
            .value,
        30,
      );
    },
  );

  test(
    'Esta e as próximas na primeira ocorrência altera toda a série',
    () async {
      final firestore = FakeFirebaseFirestore();
      final (service, repository) = await setup(firestore);

      await service.updateRecurringOccurrence(
        original: template(),
        occurrenceDate: DateTime(2026, 9, 10),
        scope: RecurringEditScope.thisAndFollowing,
        description: 'Conta',
        value: 35,
        date: DateTime(2026, 9, 10),
        category: 'Casa',
        subcategory: 'Conta',
      );

      expect(projectedValues(await repository.getTransactions()), [35, 35, 35]);
    },
  );

  test('última ocorrência limitada não cria um novo template', () async {
    final firestore = FakeFirebaseFirestore();
    final (service, repository) = await setup(firestore);
    final limited = template().copyWith(
      recurringNeverEnds: false,
      recurringEndDate: DateTime(2026, 11, 10),
    );
    await firestore
        .collection('users')
        .doc(userId)
        .collection('transactions')
        .doc(limited.id)
        .set(limited.toMap());

    await service.updateRecurringOccurrence(
      original: limited,
      occurrenceDate: DateTime(2026, 11, 10),
      scope: RecurringEditScope.onlyThis,
      description: 'Conta',
      value: 35,
      date: DateTime(2026, 11, 10),
      category: 'Casa',
      subcategory: 'Conta',
    );

    expect(projectedValues(await repository.getTransactions()), [30, 30, 35]);
  });

  test(
    'ocorrência posterior já efetivada não é duplicada pela nova série',
    () async {
      final firestore = FakeFirebaseFirestore();
      final (service, repository) = await setup(firestore);
      final settledNovember = template().copyWith(
        id: 'series-template-2026-11-10T00:00:00.000',
        isRecurring: false,
        date: DateTime(2026, 11, 10),
        financialStatus: 'settled',
        financialSettledAt: DateTime(2026, 11, 10, 9),
      );
      await firestore
          .collection('users')
          .doc(userId)
          .collection('transactions')
          .doc(settledNovember.id)
          .set(settledNovember.toMap());

      await service.updateRecurringOccurrence(
        original: template(),
        occurrenceDate: DateTime(2026, 10, 10),
        scope: RecurringEditScope.thisAndFollowing,
        description: 'Conta',
        value: 35,
        date: DateTime(2026, 10, 10),
        category: 'Casa',
        subcategory: 'Conta',
      );

      final persisted = await repository.getTransactions();
      final november = persisted
          .where((item) => item.date.month == 11)
          .toList();
      expect(november, hasLength(1));
      expect(november.single.isFinanciallySettled, isTrue);
      expect(november.single.value, 30);
    },
  );
}
