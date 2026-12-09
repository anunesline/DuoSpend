import 'package:app/features/finances/data/financial_accounts_repository.dart';
import 'package:app/features/finances/presentation/account_form_page.dart';
import 'package:app/features/home/data/models/credit_card_invoice_model.dart';
import 'package:app/features/home/data/models/credit_card_model.dart';
import 'package:app/features/home/data/models/wallet_model.dart';
import 'package:app/features/transactions/data/models/transaction_model.dart';
import 'package:app/features/wallet/presentation/controllers/wallet_details_controller.dart';
import 'package:app/features/wallet/presentation/pages/wallet_details_page.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:firebase_auth_mocks/firebase_auth_mocks.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';

final _today = DateTime(2026, 5, 10);
final _wallet = WalletModel(
  id: 'wallet',
  name: 'Minha carteira',
  balance: 1000,
);
TransactionModel _transaction(
  String id,
  DateTime date,
  double value, {
  String type = 'expense',
  String status = 'pending',
  String? method,
  DateTime? settledAt,
  DateTime? dueDate,
}) => TransactionModel(
  id: id,
  description: id,
  value: value,
  type: type,
  date: date,
  dueDate: dueDate,
  walletId: _wallet.id,
  category: 'Casa',
  subcategory: 'Outros',
  financialStatus: status,
  financialSettledAt: settledAt,
  paymentMethod: method,
);
CreditCardInvoiceModel _invoice(
  String id,
  DateTime date,
  double value, {
  bool paid = false,
}) => CreditCardInvoiceModel(
  id: id,
  cardId: 'card',
  ownerMemberId: 'user',
  referenceYear: date.year,
  referenceMonth: date.month,
  closingDate: date.subtract(const Duration(days: 10)),
  dueDate: date,
  total: value,
  status: paid ? 'paid' : 'open',
  createdAt: _today,
  updatedAt: _today,
);
WalletDetailsController _controller(WalletDetailsData data) =>
    WalletDetailsController(
      wallet: data.wallet,
      loader: (_) async => data,
      clock: () => _today,
    );

class _FailingPrimaryRepository extends FinancialAccountsRepository {
  _FailingPrimaryRepository({
    required super.firestore,
    required super.auth,
  });

  @override
  Future<String?> loadPrimaryId() async {
    throw StateError('offline');
  }
}

void main() {
  setUpAll(() => initializeDateFormatting('pt_BR'));

  test(
    'projection excludes settled entries, paid invoices, credit purchases and next month',
    () async {
      final controller = _controller(
        WalletDetailsData(
          wallet: _wallet,
          transactions: [
            _transaction('Receita', DateTime(2026, 5, 12), 500, type: 'income'),
            _transaction('Boleto', DateTime(2026, 5, 15), 200),
            _transaction(
              'Já pago',
              DateTime(2026, 5, 15),
              300,
              status: 'settled',
            ),
            _transaction(
              'Crédito',
              DateTime(2026, 5, 15),
              100,
              status: 'invoice',
              method: 'creditCard',
            ),
            _transaction('Junho', DateTime(2026, 6, 1), 900),
          ],
          invoices: [
            _invoice('aberta', DateTime(2026, 5, 20), 100),
            _invoice('paga', DateTime(2026, 5, 20), 250, paid: true),
          ],
        ),
      );
      addTearDown(controller.dispose);
      await controller.load();
      expect(controller.forecast.projectedBalance, 1200);
      expect(controller.upcoming.map((e) => e.value), [500, 200, 100]);
      expect(controller.currentInvoice('card')!.id, 'aberta');
    },
  );

  test(
    'period includes the last day and zero activity does not invent percentages',
    () async {
      final controller = _controller(
        WalletDetailsData(
          wallet: _wallet,
          transactions: [
            _transaction(
              'Abril',
              DateTime(2026, 4, 30, 23, 59),
              125,
              type: 'income',
              status: 'settled',
            ),
            _transaction('Maio', DateTime(2026, 5, 1), 40, status: 'settled'),
            _transaction('Pendente', DateTime(2026, 4, 20), 70),
          ],
        ),
      );
      addTearDown(controller.dispose);
      await controller.load();
      controller.selectPeriod(DateTime(2026, 4, 1), DateTime(2026, 4, 30));
      expect(controller.income, 125);
      expect(controller.expense, 0);
      expect(controller.periodTransactions.map((t) => t.id), [
        'Abril',
        'Pendente',
      ]);
      controller.selectPeriod(DateTime(2026, 3, 1), DateTime(2026, 3, 31));
      expect(controller.incomeRatio, 0);
      expect(controller.expenseRatio, 0);
    },
  );

  test(
    'cash-flow period uses effective payment month, not competence',
    () async {
      final controller = _controller(
        WalletDetailsData(
          wallet: _wallet,
          transactions: [
            _transaction(
              'Novarejão',
              DateTime(2026, 9, 30),
              203.35,
              status: 'settled',
              settledAt: DateTime(2026, 10, 6),
              dueDate: DateTime(2026, 9, 30),
            ),
          ],
        ),
      );
      addTearDown(controller.dispose);
      await controller.load();
      controller.selectPeriod(DateTime(2026, 10, 1), DateTime(2026, 10, 31));

      expect(controller.periodTransactions.map((t) => t.id), ['Novarejão']);
      expect(controller.periodTransactions.single.date, DateTime(2026, 9, 30));
      expect(
        controller.periodTransactions.single.financialSettledAt,
        DateTime(2026, 10, 6),
      );
      expect(
        controller.periodTransactions.single.dueDate,
        DateTime(2026, 9, 30),
      );
    },
  );

  test(
    'refresh reports failure and can recover with a fresh balance',
    () async {
      var attempts = 0;
      final controller = WalletDetailsController(
        wallet: _wallet,
        loader: (_) async {
          if (attempts++ == 0) throw StateError('offline');
          return WalletDetailsData(wallet: _wallet.copyWith(balance: 2000));
        },
      );
      addTearDown(controller.dispose);
      await controller.load();
      expect(controller.error, isNotNull);
      expect(controller.loading, isFalse);
      await controller.load();
      expect(controller.error, isNull);
      expect(controller.data.wallet.balance, 2000);
    },
  );

  testWidgets(
    'botão elevado de nova transação responde em toda a área visual',
    (tester) async {
      var addCalls = 0;
      var financeCalls = 0;
      final controller = _controller(WalletDetailsData(wallet: _wallet));
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: WalletDetailsPage(
            wallet: _wallet,
            controller: controller,
            onAdd: () async => addCalls++,
            onFinance: () => financeCalls++,
          ),
        ),
      );
      await tester.pumpAndSettle();

      final addButton = find
          .ancestor(
            of: find.byTooltip('Nova transação'),
            matching: find.byType(InkWell),
          )
          .first;
      final center = tester.getCenter(addButton);

      await tester.tapAt(center + const Offset(0, -20));
      await tester.tapAt(center);
      await tester.tapAt(center + const Offset(20, 0));
      await tester.pump();
      expect(addCalls, 3);

      await tester.tap(find.text('Finanças'));
      await tester.pump();
      expect(financeCalls, 1);
      expect(addCalls, 3);
    },
  );

  testWidgets(
    'lápis edita a conta Solo selecionada sem criar outra e cancelar a preserva',
    (tester) async {
      final repository = FinancialAccountsRepository(
        firestore: FakeFirebaseFirestore(),
        auth: MockFirebaseAuth(
          mockUser: MockUser(uid: 'user', displayName: 'Aline'),
          signedIn: true,
        ),
      );
      final account = await repository.save(
        name: 'Carteira original',
        kind: AccountKind.digital,
        bank: '',
        holder: 'Aline',
        pix: 'chave-original',
        initialBalance: 45,
        primary: true,
      );
      final controller = WalletDetailsController(
        wallet: account,
        loader: (_) async => WalletDetailsData(
          wallet: (await repository.wallets.getWalletById(account.id))!,
        ),
      );
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: WalletDetailsPage(
            wallet: account,
            controller: controller,
            accountsRepository: repository,
            currentUserId: 'user',
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byTooltip('Editar conta'), findsOneWidget);
      expect(find.byTooltip('Informações da carteira'), findsNothing);
      await tester.tap(find.byTooltip('Editar conta'));
      await tester.pumpAndSettle();
      expect(find.byType(AccountFormPage), findsOneWidget);
      expect(find.text('Editar conta'), findsOneWidget);
      expect(find.text('Carteira original'), findsOneWidget);

      await tester.pageBack();
      await tester.pumpAndSettle();
      var stored = await repository.wallets.getWalletById(account.id);
      expect(stored!.name, 'Carteira original');
      expect(stored.id, account.id);
      expect(stored.balance, 45);

      await tester.tap(find.byTooltip('Editar conta'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byType(TextFormField).first,
        'Carteira editada',
      );
      await tester.tap(find.text('Salvar conta'));
      await tester.pumpAndSettle();

      stored = await repository.wallets.getWalletById(account.id);
      expect(stored!.id, account.id);
      expect(stored.name, 'Carteira editada');
      expect(stored.balance, 45);
      expect(stored.pix, 'chave-original');
      expect((await repository.loadAccounts()).map((item) => item.id), [
        account.id,
      ]);
      expect(find.text('Carteira editada'), findsOneWidget);
    },
  );

  testWidgets(
    'não abre edição quando não consegue verificar a conta principal',
    (tester) async {
      final firestore = FakeFirebaseFirestore();
      final auth = MockFirebaseAuth(
        mockUser: MockUser(uid: 'user', displayName: 'Aline'),
        signedIn: true,
      );
      final repository = FinancialAccountsRepository(
        firestore: firestore,
        auth: auth,
      );
      final account = await repository.save(
        name: 'Conta teste',
        kind: AccountKind.digital,
        bank: '',
        holder: 'Aline',
        pix: '',
        initialBalance: 45,
        primary: true,
      );
      final failingRepository = _FailingPrimaryRepository(
        firestore: firestore,
        auth: auth,
      );
      final controller = _controller(WalletDetailsData(wallet: account));
      addTearDown(controller.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: WalletDetailsPage(
            wallet: account,
            controller: controller,
            accountsRepository: failingRepository,
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byTooltip('Editar conta'));
      await tester.pumpAndSettle();

      expect(find.byType(AccountFormPage), findsNothing);
      expect(
        find.textContaining('Não foi possível verificar a conta principal'),
        findsOneWidget,
      );
    },
  );

  testWidgets('Adicionar conta mantém os quatro tipos disponíveis', (
    tester,
  ) async {
    await tester.pumpWidget(const MaterialApp(home: AccountKindPage()));
    for (final kind in AccountKind.values) {
      expect(find.text(kind.label), findsOneWidget);
    }
  });

  for (final (width, scale) in [(360.0, 1.0), (426.5, 1.0), (360.0, 1.5)]) {
    testWidgets(
      'wallet fits $width at $scale, hides amounts and opens statement',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = Size(width, 1000);
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final controller = _controller(
          WalletDetailsData(
            wallet: _wallet,
            transactions: [
              _transaction('Aluguel', DateTime(2026, 5, 15), 200),
              _transaction(
                'Salário',
                DateTime(2026, 5, 17),
                500,
                type: 'income',
              ),
              _transaction(
                'Pagamento',
                DateTime(2026, 5, 2),
                123.45,
                status: 'settled',
              ),
            ],
            cards: const [
              CreditCardModel(
                id: 'card',
                ownerMemberId: 'user',
                walletId: 'wallet',
                name: 'Meu cartão',
                creditLimit: 5000,
                closingDay: 10,
                dueDay: 20,
                lastFourDigits: '4321',
              ),
            ],
            invoices: [_invoice('atual', DateTime(2026, 5, 20), 100)],
          ),
        );
        addTearDown(controller.dispose);
        await tester.pumpWidget(
          MaterialApp(
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(
                context,
              ).copyWith(textScaler: TextScaler.linear(scale)),
              child: child!,
            ),
            home: WalletDetailsPage(wallet: _wallet, controller: controller),
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        await tester.tap(find.byTooltip('Ocultar valores'));
        await tester.pumpAndSettle();
        expect(find.textContaining('1.000,00'), findsNothing);
        expect(find.textContaining('123,45'), findsNothing);
        expect(find.textContaining('200,00'), findsNothing);
        expect(find.textContaining('100,00'), findsNothing);
        await tester.tap(find.text('Extrato'));
        await tester.pumpAndSettle();
        expect(find.text('Pagamento'), findsOneWidget);
        expect(tester.takeException(), isNull);
        await tester.tap(find.text('Este mês'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Mês passado'));
        await tester.pumpAndSettle();
        expect(find.text('Nenhuma transação neste período.'), findsOneWidget);
      },
    );
  }
}
