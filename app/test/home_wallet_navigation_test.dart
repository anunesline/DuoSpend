import 'package:app/core/context/wallet_context.dart';
import 'package:app/features/auth/data/repositories/user_repository.dart';
import 'package:app/features/home/data/models/wallet_model.dart';
import 'package:app/features/home/data/repositories/partner_invite_repository.dart';
import 'package:app/features/home/data/repositories/wallet_repository.dart';
import 'package:app/features/home/domain/services/orbit_home_overview_builder.dart';
import 'package:app/features/home/presentation/controllers/home_controller.dart';
import 'package:app/features/home/presentation/widgets/orbit_home_content.dart';
import 'package:app/features/transactions/data/models/transaction_model.dart';
import 'package:app/features/transactions/data/repositories/transaction_repository.dart';
import 'package:app/features/wallet/presentation/controllers/wallet_details_controller.dart';
import 'package:app/features/wallet/presentation/pages/wallet_details_page.dart';
import 'package:app/features/wallet/presentation/wallet_details_navigation.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:firebase_auth_mocks/firebase_auth_mocks.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';

import 'support/mock_wallet_read_transport.dart';

void main() {
  setUpAll(() => initializeDateFormatting('pt_BR'));

  for (final primaryId in ['inter', 'principal']) {
    testWidgets(
      'Home available balance opens rich details for persisted primary $primaryId',
      (tester) async {
        final db = FakeFirebaseFirestore();
        final auth = MockFirebaseAuth(
          mockUser: MockUser(uid: 'user', displayName: 'Aline'),
          signedIn: true,
        );
        final reference = DateTime.now();
        await mockWalletReadTransport(db, auth);
        final accounts = [
          WalletModel(
            id: 'principal',
            name: 'Carteira original',
            balance: 1234,
            ownerId: 'user',
            memberIds: const ['user'],
          ),
          WalletModel(
            id: 'inter',
            name: 'Inter',
            balance: 5678,
            ownerId: 'user',
            memberIds: const ['user'],
          ),
        ];
        final profile = db.collection('users').doc('user');
        await profile.set({'primaryWalletId': primaryId});
        await profile
            .collection('wallets')
            .doc('principal')
            .set(accounts.first.toMap());
        await db.collection('wallets').doc('inter').set(accounts.last.toMap());
        for (final account in accounts) {
          final transaction = TransactionModel(
            id: 'expense-${account.id}',
            walletId: account.id,
            description: 'Compra ${account.name}',
            value: account.id == 'principal' ? 11 : 22,
            type: 'expense',
            date: reference,
            category: 'Casa',
            subcategory: 'Outros',
            financialStatus: 'settled',
            paymentMethod: 'cash',
          );
          await profile
              .collection('transactions')
              .doc(transaction.id)
              .set(transaction.toMap());
        }

        final primary = accounts.singleWhere((w) => w.id == primaryId);
        final other = accounts.singleWhere((w) => w.id != primaryId);
        final walletContext = WalletContext()
          ..initialize(wallets: accounts, selectedWallet: other);
        final home = HomeController(
          auth: auth,
          walletContext: walletContext,
          walletRepository: WalletRepository(firestore: db, auth: auth),
          transactionRepository: TransactionRepository(
            firestore: db,
            auth: auth,
          ),
          partnerInviteRepository: PartnerInviteRepository(
            firestore: db,
            auth: auth,
            userRepository: UserRepository(firestore: db, auth: auth),
          ),
        );
        addTearDown(walletContext.dispose);
        addTearDown(home.dispose);
        await home.loadHome();
        expect(home.errorMessage, isNull);
        expect(home.wallet?.id, primaryId);
        expect(home.transactions.single.walletId, primaryId);

        final overview = const OrbitHomeOverviewBuilder().build(
          wallet: home.wallet!,
          currentUserId: home.user!.uid,
          reference: reference,
          transactions: home.transactions,
        );

        // Compose the real Home content, selection controller and shared route.
        // Other HomePage features are outside this focused navigation test.
        await tester.pumpWidget(
          MaterialApp(
            home: Builder(
              builder: (context) => Scaffold(
                body: SingleChildScrollView(
                  child: OrbitHomeContent(
                    data: overview,
                    valuesVisible: true,
                    onWallet: () => openWalletDetails(
                      context,
                      wallet: home.wallet!,
                      individualWallets: home.individualWallets,
                      currentUserId: home.user!.uid,
                      dataLoader: (wallet) => WalletDetailsData.load(
                        wallet,
                        firestore: db,
                        auth: auth,
                      ),
                    ),
                    onBudget: () {},
                    onCalendar: () {},
                    onGoals: () {},
                    onInsights: () {},
                    onRoutines: () {},
                    onSettlements: () {},
                    onContribution: () {},
                    onHistory: () {},
                    onRetry: () {},
                    onCompleteTask: (_) {},
                  ),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.text('Saldo disponível'));
        await tester.pumpAndSettle();

        final details = tester.widget<WalletDetailsPage>(
          find.byType(WalletDetailsPage),
        );
        expect(details.wallet.id, primaryId);
        expect(details.currentUserId, 'user');
        expect(find.text(primary.name), findsWidgets);
        expect(find.text('Visão geral'), findsOneWidget);
        expect(find.text('Transações'), findsOneWidget);
        expect(find.text('Estatísticas'), findsOneWidget);
        expect(find.text('Detalhe da conta'), findsNothing);
        expect(
          find.textContaining(
            primary.id == 'principal' ? '1.234,00' : '5.678,00',
          ),
          findsWidgets,
        );
        expect(
          find.textContaining(
            other.id == 'principal' ? '1.234,00' : '5.678,00',
          ),
          findsNothing,
        );

        await tester.tap(find.text('Transações'));
        await tester.pumpAndSettle();
        expect(find.text('Compra ${primary.name}'), findsOneWidget);
        expect(find.text('Compra ${other.name}'), findsNothing);
        expect(tester.takeException(), isNull);

        await tester.tap(find.byTooltip('Voltar'));
        await tester.pumpAndSettle();
        expect(find.byType(OrbitHomeContent), findsOneWidget);
        expect(walletContext.walletId, primaryId);
      },
    );
  }
}
