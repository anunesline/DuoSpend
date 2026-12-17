import 'package:flutter_test/flutter_test.dart';

import 'package:app/features/transactions/data/models/transaction_model.dart';
import 'package:app/features/transactions/data/models/balance_settlement_model.dart';

void main() {
  test(
    'preserva a revisão financeira no round-trip e projeta legado como zero',
    () {
      final transaction = TransactionModel(
        id: 'transaction-1',
        description: 'Compra',
        value: 12.34,
        type: 'expense',
        date: DateTime.utc(2026, 11, 18),
        walletId: 'principal',
        financialStatus: 'settled',
        financialRevision: 3,
        financialLedgerVersion: 1,
        financialAmendedAt: DateTime.utc(2026, 11, 18, 12),
        financialAmendedByUserId: 'member-1',
        cardUsedByMemberId: 'member-2',
        responsibilityStatus: 'defined',
        responsibilityDefinedByMemberId: 'member-1',
        responsibilityDefinedAt: DateTime.utc(2026, 11, 18, 13),
        category: 'Mercado',
        subcategory: 'Geral',
      );

      final restored = TransactionModel.fromMap(transaction.toMap());
      expect(restored.financialRevision, 3);
      expect(restored.financialLedgerVersion, 1);
      expect(restored.financialAmendedAt, DateTime.utc(2026, 11, 18, 12));
      expect(restored.financialAmendedByUserId, 'member-1');
      expect(restored.cardUsedByMemberId, 'member-2');
      expect(restored.responsibilityStatus, 'defined');
      expect(restored.responsibilityDefinedByMemberId, 'member-1');
      expect(restored.responsibilityDefinedAt, DateTime.utc(2026, 11, 18, 13));

      final legacy = TransactionModel.fromMap({
        'id': 'legacy',
        'description': 'Legada',
        'value': 10,
        'type': 'expense',
        'date': '2026-11-18T00:00:00.000Z',
        'walletId': 'principal',
        'category': 'Outros',
        'subcategory': 'Geral',
      });
      expect(legacy.financialRevision, 0);
      expect(legacy.financialLedgerVersion, 0);
      expect(legacy.financialAmendedAt, isNull);
      expect(legacy.financialAmendedByUserId, isNull);
    },
  );

  test('lê um acerto superseded como histórico não liquidável', () {
    final settlement = BalanceSettlementModel.fromMap({
      'id': 'settlement-old',
      'walletId': 'shared',
      'fromMemberId': 'debtor',
      'toMemberId': 'creditor',
      'amount': 12.34,
      'createdAt': '2026-11-19T00:00:00.000Z',
      'status': 'superseded',
      'supersededByReconciliationId': 'shared:transaction:2',
    });

    expect(settlement.isSuperseded, isTrue);
    expect(settlement.isPending, isFalse);
    expect(settlement.isAwaitingConfirmation, isFalse);
    expect(settlement.isSettled, isFalse);
  });
}
