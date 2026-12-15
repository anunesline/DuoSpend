import 'package:app/features/home/data/models/wallet_model.dart';
import 'package:app/features/auth/data/repositories/user_repository.dart';
import 'package:app/features/home/data/repositories/credit_card_repository.dart';
import 'package:app/features/home/data/repositories/wallet_repository.dart';
import 'package:app/features/transactions/data/models/transaction_model.dart';
import 'package:app/features/transactions/data/repositories/transaction_repository.dart';
import 'package:app/features/transactions/presentation/controllers/financial_calendar_controller.dart';
import 'package:app/features/transactions/presentation/pages/financial_calendar_page.dart';
import 'package:app/features/transactions/presentation/pages/transaction_detail_actions.dart';
import 'package:app/features/transactions/presentation/widgets/transaction_payment_sheet.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:firebase_auth_mocks/firebase_auth_mocks.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:intl/intl.dart';

import 'support/fake_credit_card_callable.dart';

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
        callable: fakeCreditCardCallable(firestore, ownerId: userId),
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
    TransactionPaymentResourcesLoader? paymentResourcesLoader,
    TransactionPaymentSubmit? paymentSubmit,
    Future<TransactionDetailResult?> Function(BuildContext, TransactionModel)?
    openTransaction,
  }) async {
    tester.view.physicalSize = const Size(390, 1800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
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
                      paymentResourcesLoader: paymentResourcesLoader,
                      paymentSubmit: paymentSubmit,
                      currentUserId: userId,
                      openTransaction: openTransaction,
                      memberNamesLoader: (_) async => const {
                        userId: UserProfileSummary(
                          userId: userId,
                          displayName: 'Aline',
                        ),
                        'user-2': UserProfileSummary(
                          userId: 'user-2',
                          displayName: 'Matheus',
                        ),
                      },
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

  testWidgets('Contas a pagar mostra pendentes e efetivadas no contexto Solo', (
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
      entryContext: FinancialCalendarEntryContext.bills,
      transactions: transactions,
    );

    expect(find.text('Calendário'), findsWidgets);
    expect(
      find.text('Obrigações e vencimentos · Solo · Minha conta'),
      findsOneWidget,
    );
    expect(find.text('Despesa pendente'), findsOneWidget);
    expect(find.text('Receita pendente'), findsNothing);
    expect(find.text('Despesa efetivada'), findsOneWidget);
    expect(find.text('Saldo previsto'), findsOneWidget);
    expect(find.byTooltip('Filtros'), findsNothing);

    await tester.tap(find.byTooltip('Voltar'));
    await tester.pumpAndSettle();
    expect(find.text('Abrir'), findsOneWidget);
  });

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
        matching: find.text('Calendário'),
      ),
      findsOneWidget,
    );
    expect(
      find.text('Obrigações e vencimentos · Nós · Nossa carteira'),
      findsOneWidget,
    );
    expect(find.text('Compromisso do casal'), findsOneWidget);
  });

  testWidgets(
    'Calendário filtra pendentes e efetivadas sem misturar contexto',
    (tester) async {
      final selectedWallet = wallet();
      await pumpPage(
        tester,
        selectedWallet: selectedWallet,
        entryContext: FinancialCalendarEntryContext.general,
        transactions: [
          movement(
            id: 'Pendente Solo',
            type: 'expense',
            status: 'pending',
            walletId: selectedWallet.id,
          ),
          movement(
            id: 'Efetivada Solo',
            type: 'expense',
            status: 'settled',
            walletId: selectedWallet.id,
          ),
          movement(
            id: 'Efetivada Nós',
            type: 'expense',
            status: 'settled',
            walletId: 'shared',
          ),
        ],
      );

      expect(find.byKey(const ValueKey('calendar-filter-all')), findsOneWidget);
      expect(find.text('Pendente Solo'), findsOneWidget);
      expect(find.text('Efetivada Solo'), findsOneWidget);
      expect(find.text('Efetivada Nós'), findsNothing);

      await tester.ensureVisible(
        find.byKey(const ValueKey('calendar-filter-settled')),
      );
      await tester.tap(find.byKey(const ValueKey('calendar-filter-settled')));
      await tester.pump();
      expect(find.text('Pendente Solo'), findsNothing);
      expect(find.text('Efetivada Solo'), findsOneWidget);
    },
  );

  testWidgets('toque expande, recolhe e mantém somente um card aberto', (
    tester,
  ) async {
    final selectedWallet = wallet();
    await pumpPage(
      tester,
      selectedWallet: selectedWallet,
      entryContext: FinancialCalendarEntryContext.general,
      transactions: [
        movement(
          id: 'Primeira transação',
          type: 'expense',
          status: 'pending',
          walletId: selectedWallet.id,
        ).copyWith(createdByUserId: userId, plannedPayerMemberId: userId),
        movement(
          id: 'Segunda transação',
          type: 'expense',
          status: 'pending',
          walletId: selectedWallet.id,
        ),
      ],
    );

    await tester.tap(find.text('Primeira transação').first);
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('calendar-compact-detail')),
      findsOneWidget,
    );
    expect(find.text('Cadastrada por'), findsOneWidget);
    expect(find.text('Aline'), findsWidgets);

    await tester.tap(find.text('Primeira transação').first);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('calendar-compact-detail')), findsNothing);

    await tester.tap(find.text('Primeira transação').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Segunda transação').first);
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('calendar-compact-detail')),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('calendar-compact-detail')),
        matching: find.text('Segunda transação'),
      ),
      findsOneWidget,
    );
  });

  testWidgets('Pagar abre bottom sheet existente e atualiza o card', (
    tester,
  ) async {
    final selectedWallet = wallet();
    final bank = WalletModel(
      id: 'bank',
      name: 'Conta bancária',
      balance: 500,
      ownerId: userId,
      memberIds: const [userId],
    );
    await pumpPage(
      tester,
      selectedWallet: selectedWallet,
      entryContext: FinancialCalendarEntryContext.general,
      transactions: [
        movement(
          id: 'Pagamento inline',
          type: 'expense',
          status: 'pending',
          walletId: selectedWallet.id,
        ),
      ],
      paymentResourcesLoader: (_) async => TransactionPaymentResources(
        currentUserId: userId,
        transactionWallet: selectedWallet,
        personalWallets: [bank],
        cards: const [],
        memberNames: const {
          userId: UserProfileSummary(userId: userId, displayName: 'Aline'),
        },
      ),
      paymentSubmit: (transaction, _, selection) async => transaction.copyWith(
        paidByMemberId: selection.payerMemberId,
        paymentSourceId: selection.sourceId,
        financialStatus: 'settled',
        financialSettledAt: selection.settledAt,
      ),
    );
    await tester.tap(find.text('Pagamento inline').first);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('calendar-pay-transaction')));
    await tester.pumpAndSettle();
    expect(
      find.text('Quem será responsável pelo pagamento?'),
      findsOneWidget,
    );
  });

  testWidgets('Editar abre a compra e atualiza o card ao retornar', (
    tester,
  ) async {
    final selectedWallet = wallet();
    await pumpPage(
      tester,
      selectedWallet: selectedWallet,
      entryContext: FinancialCalendarEntryContext.general,
      transactions: [
        movement(
          id: 'Editar inline',
          type: 'expense',
          status: 'pending',
          walletId: selectedWallet.id,
        ),
      ],
      openTransaction: (_, original) async => TransactionDetailResult.updated(
        original.copyWith(description: 'Editada na compra'),
      ),
    );
    await tester.tap(find.text('Editar inline').first);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('calendar-edit-transaction')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('calendar-inline-editor')), findsNothing);
    expect(find.text('Editada na compra'), findsWidgets);
  });

  testWidgets('card expandido mostra vencimento real e autoria autorizada', (
    tester,
  ) async {
    final selectedWallet = wallet();
    final dueDate = DateTime.now();
    final transaction = movement(
      id: 'Vencimento e autoria',
      type: 'expense',
      status: 'pending',
      walletId: selectedWallet.id,
    ).copyWith(dueDate: dueDate, createdByUserId: userId);
    await pumpPage(
      tester,
      selectedWallet: selectedWallet,
      entryContext: FinancialCalendarEntryContext.general,
      transactions: [transaction],
    );

    await tester.tap(find.text('Vencimento e autoria').first);
    await tester.pumpAndSettle();

    expect(find.text(DateFormat('dd/MM/yyyy').format(dueDate)), findsOneWidget);
    expect(find.text('Aline'), findsOneWidget);
    expect(find.text('Autoria não informada'), findsNothing);
  });
}
