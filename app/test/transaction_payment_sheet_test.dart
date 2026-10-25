import 'package:app/features/auth/data/repositories/user_repository.dart';
import 'package:app/features/home/data/models/credit_card_model.dart';
import 'package:app/features/home/data/models/wallet_model.dart';
import 'package:app/features/transactions/data/models/transaction_model.dart';
import 'package:app/features/transactions/presentation/widgets/transaction_payment_sheet.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const aline = 'aline';
  const matheus = 'matheus';
  final shared = WalletModel(
    id: 'nos',
    name: 'Carteira Nós',
    balance: 0,
    type: WalletType.shared,
    ownerId: aline,
    memberIds: const [aline, matheus],
  );
  final alineBank = WalletModel(
    id: 'aline-bank',
    name: 'Conta da Aline',
    balance: 1000,
    accountKind: AccountKind.bank,
    ownerId: aline,
    memberIds: const [aline],
  );
  final resources = TransactionPaymentResources(
    currentUserId: aline,
    transactionWallet: shared,
    personalWallets: [alineBank],
    cards: const [
      CreditCardModel(
        id: 'ifood-vr',
        ownerMemberId: aline,
        name: 'iFood VR',
        modality: CardModality.balance,
        balanceAmount: 253.26,
        lastFourDigits: '8941',
      ),
      CreditCardModel(
        id: 'vr-matheus',
        ownerMemberId: matheus,
        name: 'VR Matheus',
        modality: CardModality.balance,
        balanceAmount: 500,
        lastFourDigits: '1234',
        sharedWithHousehold: true,
      ),
      CreditCardModel(
        id: 'credit-aline',
        ownerMemberId: aline,
        name: 'Crédito Aline',
        modality: CardModality.credit,
        creditLimit: 2000,
      ),
      CreditCardModel(
        id: 'private-vr-matheus',
        ownerMemberId: matheus,
        name: 'VR Privado Matheus',
        modality: CardModality.balance,
        balanceAmount: 300,
      ),
      CreditCardModel(
        id: 'inactive-vr',
        ownerMemberId: aline,
        name: 'VR Inativo',
        modality: CardModality.balance,
        balanceAmount: 300,
        isActive: false,
      ),
    ],
    memberNames: const {
      aline: UserProfileSummary(userId: aline, displayName: 'Aline'),
      matheus: UserProfileSummary(userId: matheus, displayName: 'Matheus'),
    },
  );
  final pending = TransactionModel(
    id: 'pending',
    description: 'Mercado',
    value: 253.26,
    type: 'expense',
    date: DateTime(2026, 10, 8),
    dueDate: DateTime(2026, 10, 20),
    walletId: shared.id,
    createdByUserId: aline,
    plannedPayerMemberId: matheus,
    financialStatus: 'pending',
    category: 'Casa',
    subcategory: 'Mercado',
  );

  Future<void> pumpSheet(
    WidgetTester tester, {
    TransactionPaymentSubmit? submit,
  }) async {
    tester.view.physicalSize = const Size(390, 1800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: TransactionPaymentSheet(
            transaction: pending,
            loadResources: (_) async => resources,
            submit:
                submit ??
                (transaction, _, selection) async => transaction.copyWith(
                  paidByMemberId: selection.payerMemberId,
                  paymentSourceId: selection.sourceId,
                  financialStatus: 'settled',
                  financialSettledAt: selection.settledAt,
                ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets(
    'prioriza cartões e débito por conta reais sem duplicar instrumentos',
    (tester) async {
      await pumpSheet(tester);
      expect(find.textContaining('iFood VR'), findsOneWidget);
      expect(find.textContaining('Crédito Aline'), findsOneWidget);
      expect(find.text('Débito · Conta da Aline'), findsOneWidget);
      expect(find.text('VR Inativo'), findsNothing);
      expect(find.text('VR Privado Matheus'), findsNothing);

      await tester.tap(find.textContaining('iFood VR'));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('selected-payment-instrument')),
        findsOneWidget,
      );
      expect(find.text('De onde saiu o dinheiro?'), findsNothing);
      await tester.tap(find.byKey(const ValueKey('review-payment')));
      await tester.pumpAndSettle();
      expect(find.textContaining('Meio: VR/benefício'), findsOneWidget);
      expect(find.textContaining('Origem: iFood VR'), findsOneWidget);
    },
  );

  testWidgets(
    'campos seguem a ordem aprovada e usuário atual é pré-selecionado',
    (tester) async {
      await pumpSheet(tester);
      final labels = [
        'Contexto',
        'Quem será responsável pelo pagamento?',
        'Como pagou?',
        'Quando pagou?',
        'Revisar pagamento',
      ];
      final positions = labels.map(
        (label) => tester.getTopLeft(find.text(label).first).dy,
      );
      expect(positions, orderedEquals(positions.toList()..sort()));
      expect(find.text('Responsável previsto: Matheus'), findsOneWidget);
      final alineChip = tester.widget<ChoiceChip>(
        find.widgetWithText(ChoiceChip, 'Aline'),
      );
      expect(alineChip.selected, isTrue);
      expect(find.text('Conta da Aline'), findsOneWidget);
      expect(find.text('De onde saiu o dinheiro?'), findsNothing);
      expect(
        find.byKey(const ValueKey('automatic-payment-source')),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'contexto é persistido separadamente do responsável e do pagamento',
    (tester) async {
      String? persistedContext;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: TransactionPaymentSheet(
              transaction: pending.copyWith(purchaseFor: 'self'),
              loadResources: (_) async => resources,
              submit: (_, _, _) async => pending,
              updateContext: (transaction, context) async {
                persistedContext = context;
                return transaction.copyWith(purchaseFor: context);
              },
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(ChoiceChip, 'Nós'));
      await tester.pumpAndSettle();
      expect(persistedContext, 'both');
      expect(find.widgetWithText(ChoiceChip, 'Nós'), findsOneWidget);
    },
  );

  testWidgets(
    'parceiro não vê conta privada, pode solicitar pagamento e VR autorizado filtra por titular',
    (tester) async {
      await pumpSheet(tester);
      await tester.tap(find.widgetWithText(ChoiceChip, 'Matheus'));
      await tester.pump();
      expect(find.text('Conta da Aline'), findsNothing);
      expect(
        find.byKey(const ValueKey('request-partner-payment')),
        findsOneWidget,
      );
      await tester.tap(
        find.widgetWithText(ChoiceChip, 'Usar benefício compartilhado agora'),
      );
      await tester.pump();
      expect(find.textContaining('VR Matheus'), findsWidgets);
      expect(find.text('Crédito Aline'), findsNothing);
      expect(find.text('VR Privado Matheus'), findsNothing);
    },
  );

  testWidgets('solicitar ao parceiro não exige origem nem efetiva pagamento', (
    tester,
  ) async {
    var requested = 0;
    TransactionModel? requestedTransaction;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: TransactionPaymentSheet(
            transaction: pending,
            loadResources: (_) async => resources,
            submit: (_, _, _) async => throw StateError('não deveria liquidar'),
            requestPartnerPayment: (transaction, _, payer) async {
              requested++;
              requestedTransaction = transaction.copyWith(
                plannedPayerMemberId: payer,
                paidByMemberId: null,
                financialStatus: 'pending',
                clearFinancialSettledAt: true,
              );
              return requestedTransaction!;
            },
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(ChoiceChip, 'Matheus'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('request-partner-payment')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Enviar solicitação'));
    await tester.pumpAndSettle();
    expect(requested, 1);
    expect(requestedTransaction?.plannedPayerMemberId, matheus);
    expect(requestedTransaction?.paidByMemberId, isNull);
    expect(requestedTransaction?.financialSettledAt, isNull);
  });

  testWidgets('troca de modalidade remove origem incompatível', (tester) async {
    await pumpSheet(tester);
    await tester.tap(find.textContaining('Crédito Aline'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Crédito Aline'), findsWidgets);
    expect(find.text('Conta da Aline'), findsNothing);
    await tester.tap(find.widgetWithText(ChoiceChip, 'Pix'));
    await tester.pumpAndSettle();
    expect(find.text('Crédito Aline'), findsNothing);
    expect(find.text('Conta da Aline'), findsOneWidget);
  });

  testWidgets('débito usa a carteira bancária selecionada como origem', (
    tester,
  ) async {
    TransactionPaymentSelection? selection;
    await pumpSheet(
      tester,
      submit: (transaction, _, value) async {
        selection = value;
        return transaction;
      },
    );
    await tester.tap(find.text('Débito · Conta da Aline'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('review-payment')));
    await tester.pumpAndSettle();
    expect(find.textContaining('Origem: Conta da Aline'), findsOneWidget);
    await tester.tap(find.text('Confirmar pagamento'));
    await tester.pumpAndSettle();
    expect(selection?.method, TransactionPaymentMethod.debit);
    expect(selection?.sourceId, alineBank.id);
  });

  testWidgets('confirma antes de liquidar e retorna transação atualizada', (
    tester,
  ) async {
    var submissions = 0;
    TransactionPaymentSelection? selection;
    await pumpSheet(
      tester,
      submit: (transaction, _, value) async {
        submissions++;
        selection = value;
        return transaction.copyWith(
          paidByMemberId: value.payerMemberId,
          paymentSourceId: value.sourceId,
          financialStatus: 'settled',
          financialSettledAt: value.settledAt,
        );
      },
    );
    await tester.tap(find.byKey(const ValueKey('review-payment')));
    await tester.pumpAndSettle();
    expect(submissions, 0);
    expect(find.text('Revisar e confirmar'), findsWidgets);
    expect(find.textContaining('Origem: Conta da Aline'), findsOneWidget);
    await tester.tap(find.text('Confirmar pagamento'));
    await tester.pumpAndSettle();
    expect(submissions, 1);
    expect(selection?.payerMemberId, aline);
    expect(selection?.sourceId, alineBank.id);
  });

  testWidgets(
    'cancelamento não liquida e erro mantém sheet para nova tentativa',
    (tester) async {
      var submissions = 0;
      await pumpSheet(
        tester,
        submit: (_, _, _) async {
          submissions++;
          throw StateError('Backend indisponível.');
        },
      );
      await tester.tap(find.byKey(const ValueKey('review-payment')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Voltar'));
      await tester.pumpAndSettle();
      expect(submissions, 0);
      await tester.tap(find.byKey(const ValueKey('review-payment')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Confirmar pagamento'));
      await tester.pumpAndSettle();
      expect(submissions, 1);
      expect(find.text('Backend indisponível.'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('transaction-payment-sheet')),
        findsOneWidget,
      );
    },
  );

  testWidgets('carregamento falho oferece tentativa segura', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: TransactionPaymentSheet(
            transaction: pending,
            loadResources: (_) async => throw StateError('falha'),
            submit: (_, _, _) async => pending,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Tentar novamente'), findsOneWidget);
    expect(find.textContaining('origens autorizadas'), findsOneWidget);
  });
}
