import 'package:app/features/finances/data/financial_accounts_repository.dart';
import 'package:app/features/finances/presentation/account_form_page.dart';
import 'package:app/features/finances/presentation/finance_widgets.dart';
import 'package:app/features/finances/presentation/finances_page.dart';
import 'package:app/features/home/data/models/wallet_model.dart';
import 'package:app/features/transactions/data/models/transaction_model.dart';
import 'package:app/features/wallet/presentation/pages/wallet_details_page.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:firebase_auth_mocks/firebase_auth_mocks.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';

import '../../support/mock_wallet_read_transport.dart';

void main() {
  setUpAll(() => initializeDateFormatting('pt_BR'));
  for (final width in [320.0, 360.0, 412.0]) {
    for (final scale in [1.0, 1.6]) {
      testWidgets('hub, accounts, detail and form at $width / $scale', (
        tester,
      ) async {
        tester.view.physicalSize = Size(width, 850);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final repo = FinancialAccountsRepository(
          firestore: FakeFirebaseFirestore(),
          auth: MockFirebaseAuth(
            mockUser: MockUser(uid: 'user', displayName: 'Aline'),
            signedIn: true,
          ),
        );
        await mockWalletReadTransport(repo.firestore, repo.auth);
        final accountA = await repo.save(
          name: 'Minha conta de nome longo',
          kind: AccountKind.bank,
          bank: 'Banco',
          holder: 'Aline',
          pix: '',
          initialBalance: 100,
          primary: true,
        );
        final accountB = await repo.save(
          name: 'Outra conta',
          kind: AccountKind.digital,
          bank: '',
          holder: 'Aline',
          pix: '',
          initialBalance: 900,
        );
        final now = DateTime.now();
        for (final (account, label, amount) in [
          (accountA, 'Compra A', 11.0),
          (accountB, 'Compra B', 29.0),
        ]) {
          await repo.firestore
              .collection('users')
              .doc('user')
              .collection('transactions')
              .doc(account.id)
              .set(
                TransactionModel(
                  id: account.id,
                  walletId: account.id,
                  description: label,
                  value: amount,
                  type: 'expense',
                  category: label,
                  subcategory: 'Outros',
                  date: now,
                  financialStatus: 'settled',
                ).toMap(),
              );
        }
        final createdFor = <String>[];
        var homeRequests = 0;
        Future<void> noop() async {}
        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData.dark(),
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(
                context,
              ).copyWith(textScaler: TextScaler.linear(scale)),
              child: child!,
            ),
            home: FinancesPage(
              repository: repo,
              userName: 'Aline',
              valuesVisible: true,
              hasWallet: true,
              onHome: () => homeRequests++,
              onCreate: noop,
              onCreateForWallet: (wallet) async => createdFor.add(wallet.id),
              onRoutines: noop,
              onAi: noop,
              onCards: noop,
              onBills: noop,
              onBudgets: noop,
              onTransactions: noop,
              onReports: noop,
              onGoals: noop,
              onAccountsChanged: noop,
              onProfile: () {},
              onNotifications: () {},
              hasPendingItems: false,
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        await tester.tap(
          find.widgetWithText(FinanceEntry, 'Contas e carteiras'),
        );
        await tester.pumpAndSettle();
        expect(find.text('Patrimônio total'), findsOneWidget);
        expect(tester.takeException(), isNull);
        for (final (account, own, other, balance) in [
          (accountA, 'Compra A', 'Compra B', '100,00'),
          (accountB, 'Compra B', 'Compra A', '900,00'),
        ]) {
          final entry = find.widgetWithText(FinanceEntry, account.name);
          await tester.ensureVisible(entry);
          await tester.pumpAndSettle();
          await tester.tap(entry);
          await tester.pumpAndSettle();
          final detail = tester.widget<WalletDetailsPage>(
            find.byType(WalletDetailsPage),
          );
          expect(detail.wallet.id, account.id);
          expect(find.text('Detalhe da conta'), findsNothing);
          expect(find.text('Visão geral'), findsOneWidget);
          expect(find.textContaining(balance), findsWidgets);
          expect(tester.takeException(), isNull);
          await tester.tap(find.byTooltip('Nova transação'));
          await tester.pumpAndSettle();
          expect(createdFor.last, account.id);
          await tester.tap(find.text('Transações'));
          await tester.pumpAndSettle();
          expect(find.text(own), findsOneWidget);
          expect(find.text(other), findsNothing);
          await tester.tap(find.text('Estatísticas'));
          await tester.pumpAndSettle();
          expect(find.text(own), findsOneWidget);
          expect(find.text(other), findsNothing);
          expect(tester.takeException(), isNull);
          if (account.id == accountA.id) {
            await tester.tap(find.byTooltip('Voltar'));
            await tester.pumpAndSettle();
          } else {
            await tester.tap(find.text('Início'));
            expect(homeRequests, 1);
            await tester.tap(find.text('Finanças'));
            await tester.pumpAndSettle();
            expect(find.byType(WalletDetailsPage), findsNothing);
            await tester.tap(
              find.widgetWithText(FinanceEntry, 'Contas e carteiras'),
            );
            await tester.pumpAndSettle();
          }
        }
        expect(await repo.loadPrimaryId(), accountA.id);
        // The creation form remains reachable from the accounts list.
        await tester.scrollUntilVisible(
          find.text('+  Adicionar conta ou carteira'),
          200,
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('+  Adicionar conta ou carteira'));
        await tester.pumpAndSettle();
        expect(find.byType(AccountKindPage), findsOneWidget);
        await tester.tap(find.widgetWithText(FinanceEntry, 'Conta bancária'));
        await tester.pumpAndSettle();
        expect(find.byType(AccountFormPage), findsOneWidget);
        expect(tester.takeException(), isNull);
        await tester.pageBack();
        await tester.pumpAndSettle();
        // Finance in the persistent navigation returns straight to the existing hub.
        await tester.tap(find.text('Finanças').last);
        await tester.pumpAndSettle();
        expect(
          find.widgetWithText(FinanceEntry, 'Contas e carteiras'),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);
      });
    }
  }
}
