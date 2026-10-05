import 'package:app/features/home/data/models/wallet_model.dart';
import 'package:app/features/home/data/repositories/credit_card_repository.dart';
import 'package:app/features/home/data/repositories/wallet_repository.dart';
import 'package:app/features/transactions/data/models/transaction_model.dart';
import 'package:app/features/transactions/data/repositories/transaction_repository.dart';
import 'package:app/features/transactions/presentation/controllers/financial_calendar_controller.dart';
import 'package:app/features/transactions/presentation/pages/financial_calendar_page.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:firebase_auth_mocks/firebase_auth_mocks.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';

void main() {
  const userId = 'user-1';

  setUpAll(() => initializeDateFormatting('pt_BR'));

  WalletModel wallet({bool shared = false}) => WalletModel(
    id: shared ? 'shared' : 'solo',
    name: shared ? 'Nossa carteira' : 'Minha conta',
    balance: 1000,
    type: shared ? WalletType.shared : WalletType.individual,
    ownerId: userId,
    memberIds: shared ? const [userId, 'user-2'] : const [userId],
  );

  TransactionModel movement({
    required String id,
    required String type,
    required String status,
    required String walletId,
  }) {
    final now = DateTime.now();
    return TransactionModel(
      id: id,
      description: id,
      value: 100,
      type: type,
      date: DateTime(now.year, now.month, now.day),
      walletId: walletId,
      category: 'Casa',
      subcategory: 'Outros',
      financialStatus: status,
    );
  }

  FinancialCalendarController controller() {
    final firestore = FakeFirebaseFirestore();
    final auth = MockFirebaseAuth(
      mockUser: MockUser(uid: userId),
      signedIn: true,
    );
    return FinancialCalendarController(
      creditCardRepository: CreditCardRepository(
        firestore: firestore,
        auth: auth,
      ),
      transactionRepository: TransactionRepository(
        firestore: firestore,
        auth: auth,
      ),
      walletRepository: WalletRepository(firestore: firestore, auth: auth),
    );
  }

  Future<void> pumpPage(
    WidgetTester tester, {
    required WalletModel selectedWallet,
    required FinancialCalendarEntryContext entryContext,
    required List<TransactionModel> transactions,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: FilledButton(
                onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => FinancialCalendarPage(
                      wallet: selectedWallet,
                      transactions: transactions,
                      entryContext: entryContext,
                      calendarController: controller(),
                    ),
                  ),
                ),
                child: const Text('Abrir'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Abrir'));
    await tester.pumpAndSettle();
  }

  testWidgets('entrada geral preserva calendário completo e saldo previsto', (
    tester,
  ) async {
    final selectedWallet = wallet();
    final transactions = [
      movement(
        id: 'Despesa pendente',
        type: 'expense',
        status: 'pending',
        walletId: selectedWallet.id,
      ),
      movement(
        id: 'Receita pendente',
        type: 'income',
        status: 'pending',
        walletId: selectedWallet.id,
      ),
      movement(
        id: 'Despesa efetivada',
        type: 'expense',
        status: 'settled',
        walletId: selectedWallet.id,
      ),
    ];

    await pumpPage(
      tester,
      selectedWallet: selectedWallet,
      entryContext: FinancialCalendarEntryContext.general,
      transactions: transactions,
    );

    expect(
      find.descendant(
        of: find.byType(AppBar),
        matching: find.text('Calendário'),
      ),
      findsOneWidget,
    );
    expect(
      find.text('Planeje e organize suas finanças · Solo · Minha conta'),
      findsOneWidget,
    );
    expect(find.text('Saldo previsto'), findsOneWidget);
    expect(find.text('Despesa pendente'), findsOneWidget);
    expect(find.text('Receita pendente'), findsOneWidget);
    expect(find.text('Despesa efetivada'), findsOneWidget);
    expect(find.byTooltip('Filtros'), findsNothing);
  });

  testWidgets(
    'Contas a pagar mostra apenas obrigações no contexto Solo e permite voltar',
    (tester) async {
      final selectedWallet = wallet();
      final transactions = [
        movement(
          id: 'Despesa pendente',
          type: 'expense',
          status: 'pending',
          walletId: selectedWallet.id,
        ),
        movement(
          id: 'Receita pendente',
          type: 'income',
          status: 'pending',
          walletId: selectedWallet.id,
        ),
        movement(
          id: 'Despesa efetivada',
          type: 'expense',
          status: 'settled',
          walletId: selectedWallet.id,
        ),
      ];

      await pumpPage(
        tester,
        selectedWallet: selectedWallet,
        entryContext: FinancialCalendarEntryContext.bills,
        transactions: transactions,
      );

      expect(find.text('Contas a pagar'), findsOneWidget);
      expect(
        find.text('Obrigações e vencimentos · Solo · Minha conta'),
        findsOneWidget,
      );
      expect(find.text('Despesa pendente'), findsOneWidget);
      expect(find.text('Receita pendente'), findsNothing);
      expect(find.text('Despesa efetivada'), findsNothing);
      expect(find.text('Saldo previsto'), findsOneWidget);
      expect(find.byTooltip('Filtros'), findsNothing);

      await tester.tap(find.byTooltip('Voltar'));
      await tester.pumpAndSettle();
      expect(find.text('Abrir'), findsOneWidget);
    },
  );

  testWidgets('Contas a pagar identifica explicitamente o contexto Nós', (
    tester,
  ) async {
    final selectedWallet = wallet(shared: true);
    await pumpPage(
      tester,
      selectedWallet: selectedWallet,
      entryContext: FinancialCalendarEntryContext.commitments,
      transactions: [
        movement(
          id: 'Compromisso do casal',
          type: 'expense',
          status: 'pending',
          walletId: selectedWallet.id,
        ),
      ],
    );

    expect(
      find.descendant(
        of: find.byType(AppBar),
        matching: find.text('Contas a pagar'),
      ),
      findsOneWidget,
    );
    expect(
      find.text('Obrigações e vencimentos · Nós · Nossa carteira'),
      findsOneWidget,
    );
    expect(find.text('Compromisso do casal'), findsOneWidget);
  });
}
