import 'package:app/features/transactions/data/models/transaction_model.dart';
import 'package:app/features/transactions/presentation/widgets/card_purchase_financial_summary.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

TransactionModel _transaction() => TransactionModel(
  id: 'purchase-1',
  walletId: 'shared-1',
  description: 'Compra compartilhada',
  value: 100,
  type: 'expense',
  category: 'Compras',
  subcategory: 'Geral',
  date: DateTime(2026, 11, 19),
  createdAt: DateTime(2026, 11, 19),
  paidByMemberId: 'owner',
  cardUsedByMemberId: 'member',
  responsibilityStatus: 'pendingOwnerDefinition',
);

void main() {
  testWidgets('separa usuário do cartão do responsável pela fatura', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: CardPurchaseFinancialSummary(
            transaction: _transaction(),
            memberNames: const {'owner': 'Aline', 'member': 'Matheus'},
          ),
        ),
      ),
    );
    expect(find.text('Usou o cartão: Matheus'), findsOneWidget);
    expect(find.text('Responsável pela fatura: Aline'), findsOneWidget);
  });

  testWidgets('pendência explica que não existe divisão automática', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: CardPurchaseFinancialSummary(
            transaction: _transaction(),
            memberNames: const {},
          ),
        ),
      ),
    );
    expect(find.textContaining('Aguardando o titular definir'), findsOneWidget);
    expect(find.textContaining('sem divisão automática'), findsOneWidget);
  });
}
