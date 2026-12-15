import 'package:app/features/auth/data/repositories/user_repository.dart';
import 'package:app/features/home/data/models/wallet_model.dart';
import 'package:app/features/home/data/models/credit_card_model.dart';
import 'package:app/features/transactions/data/models/transaction_model.dart';
import 'package:app/features/transactions/presentation/pages/transaction_detail_page.dart';
import 'package:app/features/transactions/presentation/widgets/transaction_payment_sheet.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const aline = 'aline';
  const matheus = 'matheus';
  final sharedWallet = WalletModel(
    id: 'wallet-nos',
    name: 'Carteira Nós',
    balance: 900,
    type: WalletType.shared,
    ownerId: aline,
    memberIds: const [aline, matheus],
  );
  final soloWallet = WalletModel(
    id: 'wallet-inter',
    name: 'Inter',
    balance: 500,
    type: WalletType.individual,
    ownerId: aline,
    memberIds: const [aline],
  );

  TransactionModel transaction({bool settled = false}) => TransactionModel(
    id: settled ? 'settled' : 'pending',
    description: settled ? 'Despesa paga' : 'Despesa pendente',
    value: 253.26,
    type: 'expense',
    date: DateTime(2026, 10, 8),
    dueDate: DateTime(2026, 10, 20),
    createdAt: DateTime(2026, 10, 1),
    walletId: sharedWallet.id,
    createdByUserId: aline,
    plannedPayerMemberId: matheus,
    paidByMemberId: settled ? matheus : null,
    paymentMethod: settled ? 'pix' : null,
    paymentSourceId: settled ? 'conta-matheus' : null,
    financialStatus: settled ? 'settled' : 'pending',
    financialSettledAt: settled ? DateTime(2026, 10, 9) : null,
    category: 'Casa',
    subcategory: 'Mercado',
    notes: 'Compra semanal',
    purchaseFor: 'both',
  );

  final context = TransactionDetailContext(
    wallet: sharedWallet,
    wallets: [sharedWallet],
    memberNames: const {
      aline: UserProfileSummary(userId: aline, displayName: 'Aline'),
      matheus: UserProfileSummary(userId: matheus, displayName: 'Matheus'),
    },
  );

  Future<void> pumpDetail(
    WidgetTester tester, {
    required TransactionModel item,
    TransactionDetailSave? save,
    TransactionPaymentResourcesLoader? paymentLoader,
    TransactionPaymentSubmit? paymentSubmit,
    TransactionDetailContextLoader? contextLoader,
    bool showEditActions = true,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        initialRoute: '/detail',
        routes: {
          '/': (_) => const Scaffold(body: Text('Origem')),
          '/detail': (_) => TransactionDetailPage(
            transaction: item,
            currentUserId: aline,
            contextLoader: contextLoader ?? (_) async => context,
            saveEdits: save,
            paymentResourcesLoader: paymentLoader,
            paymentSubmit: paymentSubmit,
            showEditActions: showEditActions,
          ),
        },
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> enterEdit(WidgetTester tester) async {
    final button = find.byKey(const ValueKey('enter-inline-edit'));
    await tester.scrollUntilVisible(
      button,
      350,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.ensureVisible(button);
    await tester.pumpAndSettle();
    await tester.tap(button);
    await tester.pumpAndSettle();
  }

  testWidgets('detalhes pendentes distinguem responsável e origem', (
    tester,
  ) async {
    await pumpDetail(tester, item: transaction());
    expect(find.text('Responsável previsto'), findsOneWidget);
    expect(find.text('Matheus'), findsOneWidget);
    expect(find.text('Conta de organização'), findsOneWidget);
    expect(find.text('Definida ao registrar o pagamento'), findsOneWidget);
    expect(find.text('Quem pagou'), findsNothing);
  });

  testWidgets('detalhes efetivados mostram pagador real e data', (
    tester,
  ) async {
    await pumpDetail(tester, item: transaction(settled: true));
    expect(find.text('Quem pagou'), findsOneWidget);
    expect(find.text('Matheus'), findsOneWidget);
    expect(find.text('Efetivada em'), findsOneWidget);
    expect(find.text('Responsável previsto'), findsNothing);
  });

  testWidgets('correção compartilhada exige divisão explícita antes de salvar', (tester) async {
    TransactionDetailEditDraft? persisted;
    final cardPurchase = transaction(settled: true).copyWith(
      paymentMethod: 'creditCard', paymentSourceId: 'card-owner',
      category: 'Alimentação',
      responsibilityStatus: 'defined', splitType: 'custom',
      memberShares: const {aline: 100, matheus: 153.26},
    );
    await pumpDetail(tester, item: cardPurchase, save: (original, draft) async {
      persisted = draft;
      return original.copyWith(value: draft.value);
    });
    await enterEdit(tester);
    await tester.enterText(find.byKey(const ValueKey('edit-value')), '300,00');
    final save = find.byKey(const ValueKey('save-inline-edit'));
    await tester.scrollUntilVisible(save, 300, scrollable: find.byType(Scrollable).first);
    await tester.tap(save);
    await tester.pumpAndSettle();
    expect(find.text('Motivo da correção financeira'), findsOneWidget);
    await tester.enterText(find.descendant(of: find.byType(AlertDialog), matching: find.byType(TextField)), 'Correção validada');
    await tester.tap(find.text('Confirmar').last);
    await tester.pumpAndSettle();
    expect(find.text('Nova divisão da compra'), findsOneWidget);
    expect(persisted, isNull);
    final inputs = find.descendant(of: find.byType(AlertDialog), matching: find.byType(TextField));
    await tester.enterText(inputs.at(0), '-1');
    await tester.tap(find.text('Revisar divisão'));
    await tester.pumpAndSettle();
    expect(find.text('Nova divisão da compra'), findsOneWidget);
    await tester.enterText(inputs.at(0), '');
    await tester.tap(find.text('Revisar divisão'));
    await tester.pumpAndSettle();
    expect(find.text('Nova divisão da compra'), findsOneWidget);
    await tester.enterText(inputs.at(0), '200,00');
    await tester.enterText(inputs.at(1), '180,00');
    await tester.tap(find.text('Revisar divisão'));
    await tester.pumpAndSettle();
    expect(find.text('Nova divisão da compra'), findsOneWidget);
    await tester.enterText(inputs.at(0), '120,00');
    await tester.enterText(inputs.at(1), '170,00');
    await tester.tap(find.text('Revisar divisão'));
    await tester.pumpAndSettle();
    expect(find.text('Nova divisão da compra'), findsOneWidget);
    expect(persisted, isNull);
    await tester.enterText(inputs.at(1), '180,00');
    await tester.tap(find.text('Revisar divisão'));
    await tester.pumpAndSettle();
    expect(find.text('Confirmar correção financeira?'), findsOneWidget);
    expect(persisted, isNull);
    await tester.tap(find.text('Confirmar').last);
    await tester.pumpAndSettle();
    expect(persisted?.invoiceMemberSharesCents, {aline: 12000, matheus: 18000});
  });

  testWidgets('editar abre inline e cancelar descarta alterações', (
    tester,
  ) async {
    await pumpDetail(tester, item: transaction());
    await enterEdit(tester);
    expect(
      find.byKey(const ValueKey('transaction-inline-editor')),
      findsOneWidget,
    );
    expect(find.byType(AlertDialog), findsNothing);
    await tester.enterText(
      find.byKey(const ValueKey('edit-description')),
      'Texto descartado',
    );
    final cancel = find.byKey(const ValueKey('cancel-inline-edit'));
    await tester.scrollUntilVisible(
      cancel,
      300,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(cancel);
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.text('Despesa pendente'),
      -300,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.text('Despesa pendente'), findsOneWidget);
    expect(find.text('Texto descartado'), findsNothing);
  });

  testWidgets('salvar persiste e atualiza a tela rica', (tester) async {
    TransactionDetailEditDraft? persisted;
    await pumpDetail(
      tester,
      item: transaction(),
      save: (original, draft) async {
        persisted = draft;
        return original.copyWith(
          description: draft.description,
          category: draft.category,
          subcategory: draft.subcategory,
          plannedPayerMemberId: draft.payerMemberId,
        );
      },
    );
    await enterEdit(tester);
    await tester.enterText(
      find.byKey(const ValueKey('edit-description')),
      'Descrição atualizada',
    );
    final save = find.byKey(const ValueKey('save-inline-edit'));
    await tester.scrollUntilVisible(
      save,
      300,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(save);
    await tester.pumpAndSettle();
    expect(persisted?.description, 'Descrição atualizada');
    await tester.scrollUntilVisible(
      find.text('Descrição atualizada'),
      -300,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.text('Descrição atualizada'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('transaction-inline-editor')),
      findsNothing,
    );
  });

  testWidgets('troca de carteira atualiza a projeção e não repete migração', (
    tester,
  ) async {
    var saves = 0;
    TransactionModel? persisted;
    final original = transaction();
    Future<TransactionDetailContext> contextByWallet(
      TransactionModel value,
    ) async => TransactionDetailContext(
      wallet: value.walletId == soloWallet.id ? soloWallet : sharedWallet,
      wallets: [sharedWallet, soloWallet],
      memberNames: context.memberNames,
    );
    await pumpDetail(
      tester,
      item: original,
      contextLoader: contextByWallet,
      showEditActions: false,
      save: (_, draft) async {
        saves++;
        persisted = original.copyWith(walletId: draft.walletId);
        return persisted!;
      },
    );

    await tester.tap(find.text('Conta de organização'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Inter').last);
    await tester.pumpAndSettle();
    expect(persisted?.walletId, soloWallet.id);
    expect(saves, 1);
    expect(find.text('Inter'), findsWidgets);

    await tester.tap(find.text('Conta de organização'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Inter').last);
    await tester.pumpAndSettle();
    expect(saves, 1);
  });

  testWidgets(
    'subcategoria é filtrada pela categoria e persiste isoladamente',
    (tester) async {
      TransactionDetailEditDraft? persisted;
      await pumpDetail(
        tester,
        item: transaction().copyWith(
          category: 'Alimentação',
          subcategory: 'Mercado',
        ),
        showEditActions: false,
        save: (original, draft) async {
          persisted = draft;
          return original.copyWith(
            category: draft.category,
            subcategory: draft.subcategory,
          );
        },
      );

      final subcategory = find.text('Subcategoria');
      await tester.ensureVisible(subcategory);
      await tester.pumpAndSettle();
      await tester.tap(subcategory);
      await tester.pumpAndSettle();

      expect(find.text('Mercado'), findsWidgets);
      expect(find.text('Combustível'), findsNothing);
      await tester.tap(find.text('Fast food').last);
      await tester.pumpAndSettle();

      expect(persisted?.subcategory, 'Fast food');
      expect(persisted?.category, 'Alimentação');
    },
  );

  testWidgets('falha de persistência mantém edição e informa erro', (
    tester,
  ) async {
    await pumpDetail(
      tester,
      item: transaction(),
      save: (_, _) async => throw StateError('Falha controlada.'),
    );
    await enterEdit(tester);
    final save = find.byKey(const ValueKey('save-inline-edit'));
    await tester.scrollUntilVisible(
      save,
      300,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(save);
    await tester.pumpAndSettle();
    expect(find.text('Falha controlada.'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('transaction-inline-editor')),
      findsOneWidget,
    );
  });

  testWidgets('voltar com alterações solicita confirmação', (tester) async {
    await pumpDetail(tester, item: transaction());
    await enterEdit(tester);
    await tester.enterText(
      find.byKey(const ValueKey('edit-description')),
      'Alteração não salva',
    );
    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    expect(find.text('Descartar alterações?'), findsOneWidget);
    expect(find.text('Continuar editando'), findsOneWidget);
  });

  testWidgets('pagador efetivo fica bloqueado na edição cadastral', (
    tester,
  ) async {
    await pumpDetail(tester, item: transaction(settled: true));
    await enterEdit(tester);
    final dropdown = tester.widget<DropdownButtonFormField<String>>(
      find.byKey(const ValueKey('edit-payer')),
    );
    expect(dropdown.onChanged, isNull);
    expect(
      find.textContaining('operação financeira rastreável'),
      findsOneWidget,
    );
  });

  testWidgets('responsável previsto Nós é salvo sem virar pagador efetivo', (
    tester,
  ) async {
    TransactionDetailEditDraft? persisted;
    await pumpDetail(
      tester,
      item: transaction(),
      save: (original, draft) async {
        persisted = draft;
        return TransactionModel.fromMap({
          ...original.toMap(),
          'plannedPayerMemberId': draft.payerMemberId,
          'paidByMemberId': null,
        });
      },
    );
    await enterEdit(tester);
    final payer = find.byKey(const ValueKey('edit-payer'));
    await tester.scrollUntilVisible(
      payer,
      250,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(payer);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Aline').last);
    await tester.pumpAndSettle();
    final save = find.byKey(const ValueKey('save-inline-edit'));
    await tester.scrollUntilVisible(
      save,
      250,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(save);
    await tester.pumpAndSettle();
    expect(persisted?.payerMemberId, aline);
    expect(find.text('Responsável previsto'), findsOneWidget);
    expect(find.text('Quem pagou'), findsNothing);
  });

  testWidgets('Pagar usa o componente único e atualiza os detalhes', (
    tester,
  ) async {
    final bank = WalletModel(
      id: 'bank-aline',
      name: 'Conta Aline',
      balance: 1000,
      ownerId: aline,
      memberIds: const [aline],
    );
    await pumpDetail(
      tester,
      item: transaction(),
      paymentLoader: (_) async => TransactionPaymentResources(
        currentUserId: aline,
        transactionWallet: sharedWallet,
        personalWallets: [bank],
        cards: const <CreditCardModel>[],
        memberNames: context.memberNames,
      ),
      paymentSubmit: (original, _, selection) async => original.copyWith(
        paidByMemberId: selection.payerMemberId,
        paymentSourceId: selection.sourceId,
        paymentMethod: 'pix',
        financialStatus: 'settled',
        financialSettledAt: selection.settledAt,
      ),
    );
    final pay = find.text('Pagar');
    await tester.scrollUntilVisible(
      pay,
      300,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(pay);
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('transaction-payment-sheet')),
      findsOneWidget,
    );
    final review = find.byKey(const ValueKey('review-payment'));
    await tester.ensureVisible(review);
    await tester.tap(review);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Confirmar pagamento'));
    await tester.pumpAndSettle();
    expect(find.text('Quem pagou'), findsOneWidget);
    final paidButton = tester.widget<FilledButton>(
      find.widgetWithText(FilledButton, 'Pagar'),
    );
    expect(paidButton.onPressed, isNull);
  });
}
