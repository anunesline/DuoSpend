import 'dart:io';
import 'dart:ui' as ui;
import 'package:app/features/auth/data/repositories/user_repository.dart';
import 'package:app/features/consumption/application/purchase_consumption_loader.dart';
import 'package:app/features/home/data/repositories/wallet_repository.dart';
import 'package:app/features/transactions/data/models/transaction_model.dart';
import 'package:app/features/transactions/data/repositories/firebase_purchase_repository.dart';
import 'fixtures/fake_purchase_repository.dart';
import 'package:app/features/transactions/domain/purchase/models/purchase_model.dart';
import 'package:app/features/transactions/presentation/pages/history_page.dart';
import 'package:app/features/transactions/presentation/pages/purchase_detail_page.dart';
import 'package:app/features/transactions/presentation/pages/transaction_detail_page.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:firebase_auth_mocks/firebase_auth_mocks.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'fixtures/purchase_consumption_fixture.dart';

void main() {
  setUpAll(() async {
    final font = Platform.environment['PURCHASE_QA_FONT'];
    if (font != null) {
      final bytes = ByteData.sublistView(await File(font).readAsBytes());
      for (final family in ['Roboto', 'Ahem']) {
        await (FontLoader(family)..addFont(Future.value(bytes))).load();
      }
      await (FontLoader(
        'MaterialIcons',
      )..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'))).load();
    }
  });
  late FakeFirebaseFirestore db;
  late FirebasePurchaseRepository repository;
  late PurchaseConsumptionLoader loader;
  final captureKey = GlobalKey();

  setUp(() async {
    db = FakeFirebaseFirestore();
    final auth = MockFirebaseAuth(
      mockUser: MockUser(uid: 'member-a'),
      signedIn: true,
    );
    repository = fakePurchaseRepository(firestore: db, auth: auth);
    loader = PurchaseConsumptionLoader(
      purchases: repository,
      wallets: WalletRepository(firestore: db, auth: auth),
      users: UserRepository(firestore: db),
    );
    await db.doc('wallets/shared-wallet').set(consumptionWallet().toMap());
    await db.doc('users/member-a').set({'displayName': 'Aline'});
    await db.doc('users/member-b').set({'displayName': 'Matheus'});
  });

  Future<void> history(
    WidgetTester tester, {
    TransactionModel? transaction,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark(),
        home: HistoryPage(
          wallet: consumptionWallet(),
          transactions: [transaction ?? consumptionTransaction()],
          currentUserId: 'member-a',
          purchaseLoader: loader,
        ),
      ),
    );
    await tester.tap(find.text('Compra da semana'));
    await tester.pumpAndSettle();
  }

  Future<void> detail(
    WidgetTester tester,
    PurchaseModel purchase, {
    double scale = 1,
    bool solo = false,
  }) async {
    await tester.binding.setSurfaceSize(const Size(360, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      RepaintBoundary(
        key: captureKey,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: ThemeData.dark(),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(textScaler: TextScaler.linear(scale)),
            child: child!,
          ),
          home: PurchaseDetailPage(
            transaction: consumptionTransaction(),
            repository: repository,
            data: PurchaseConsumptionData(
              purchase: purchase,
              scopeId: solo ? 'user:member-a' : consumptionScope,
              walletName: 'Conta real',
              members: [
                const UserProfileSummary(
                  userId: 'member-a',
                  displayName: 'Aline',
                ),
                if (!solo)
                  const UserProfileSummary(
                    userId: 'member-b',
                    displayName: 'Matheus',
                  ),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> capture(WidgetTester tester, String name) async {
    final directory = Platform.environment['PURCHASE_QA_CAPTURE'];
    if (directory == null) return;
    final boundary =
        captureKey.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 2);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      await Directory(directory).create(recursive: true);
      await File(
        '$directory/$name.png',
      ).writeAsBytes(bytes!.buffer.asUint8List());
      image.dispose();
    });
  }

  Future<void> selectTab(WidgetTester tester, String label) async {
    final scrollable = find.byType(Scrollable).first;
    tester.state<ScrollableState>(scrollable).position.jumpTo(0);
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text(label));
    await tester.tap(find.text(label));
    await tester.pumpAndSettle();
  }

  testWidgets(
    'Histórico abre Purchase válida diretamente e volta em um único passo',
    (tester) async {
      await repository.savePurchase(consumptionPurchase());
      await history(tester);
      expect(find.byType(PurchaseDetailPage), findsOneWidget);
      expect(
        tester
            .widget<TransactionDetailPage>(find.byType(TransactionDetailPage))
            .embedded,
        isTrue,
      );
      expect(find.text('Detalhes da compra'), findsOneWidget);
      expect(find.text('Conta real'), findsWidgets);
      expect(find.textContaining('shared-wallet'), findsNothing);
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(find.byType(HistoryPage), findsOneWidget);
    },
  );

  testWidgets(
    'Histórico abre Purchase válida mesmo com tipo legado de despesa',
    (tester) async {
      await repository.savePurchase(consumptionPurchase());
      await history(
        tester,
        transaction: consumptionTransaction().copyWith(type: 'despesa'),
      );

      expect(find.byType(PurchaseDetailPage), findsOneWidget);
      expect(
        tester
            .widget<TransactionDetailPage>(find.byType(TransactionDetailPage))
            .embedded,
        isTrue,
      );
    },
  );

  for (final kind in [
    'income',
    'missing',
    'wrong-scope',
    'no-items',
    'ambiguous-installment',
  ]) {
    testWidgets('Histórico mantém detalhe rico unificado: $kind', (
      tester,
    ) async {
      var purchase = consumptionPurchase();
      var transaction = consumptionTransaction();
      if (kind == 'income') transaction = transaction.copyWith(type: 'income');
      if (kind == 'wrong-scope') {
        purchase = consumptionPurchase(scopeId: 'household:member-a|other');
      }
      if (kind == 'no-items') purchase = purchase.copyWith(items: []);
      if (kind == 'ambiguous-installment') {
        transaction = consumptionTransaction(installment: true);
      }
      if (kind != 'missing') {
        await db
            .doc('wallets/shared-wallet/purchases/purchase')
            .set(purchase.toMap());
      }
      await history(tester, transaction: transaction);
      expect(find.byType(PurchaseDetailPage), findsOneWidget);
      expect(
        tester
            .widget<TransactionDetailPage>(find.byType(TransactionDetailPage))
            .embedded,
        isTrue,
      );
      expect(find.text('Detalhes da compra'), findsOneWidget);
    });
  }

  testWidgets('Resumo edita inline e menu preserva exclusão', (tester) async {
    await repository.savePurchase(consumptionPurchase());
    await history(tester);
    final descriptionField = find.text('Compra da semana').first;
    await tester.scrollUntilVisible(
      descriptionField,
      240,
      scrollable: find.descendant(
        of: find.byKey(const ValueKey('purchase-summary-scroll')),
        matching: find.byType(Scrollable),
      ),
    );
    await tester.pump();
    await tester.tap(descriptionField);
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsOneWidget);
    expect(find.text('Salvar'), findsOneWidget);
    await tester.tap(find.text('Cancelar'));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(milliseconds: 350));
    await tester.tap(find.byTooltip('Ações da transação'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Excluir transação'));
    await tester.pumpAndSettle();
    expect(find.text('Excluir transação?'), findsOneWidget);
    expect(
      find.textContaining('será estornado automaticamente'),
      findsOneWidget,
    );
    await tester.tap(find.text('Cancelar'));
    await tester.pumpAndSettle();
    expect(find.byType(PurchaseDetailPage), findsOneWidget);
    expect((await repository.getPurchaseById('purchase'))!.id, 'purchase');
  });

  testWidgets(
    'compra legada atual é revalidada e incluída sem duplicar histórico',
    (tester) async {
      final purchase = consumptionPurchase();
      await db.doc('users/member-a/purchases/purchase').set(purchase.toMap());
      expect(
        await repository.getPurchasesByScope(scopeId: consumptionScope),
        isEmpty,
      );
      await detail(tester, purchase);
      await selectTab(tester, 'Visão total');
      expect(find.text('Histórico comprovado: 1 compras'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('purchase-total-unassigned')),
        findsOneWidget,
      );
      await capture(tester, 'total-unassigned');
    },
  );

  for (final invalid in [
    'removed-member',
    'wrong-scope',
    'missing-scope',
    'outside-period',
    'missing',
  ]) {
    testWidgets('compra atual não é inserida sem elegibilidade: $invalid', (
      tester,
    ) async {
      var purchase = consumptionPurchase();
      if (invalid == 'outside-period') {
        purchase = purchase.copyWith(purchaseDate: DateTime(2001));
      }
      var persisted = purchase;
      if (invalid == 'wrong-scope') {
        persisted = consumptionPurchase(scopeId: 'household:member-a|other');
      }
      if (invalid == 'missing-scope') {
        persisted = consumptionPurchase(scopeId: null);
      }
      if (invalid != 'missing') {
        await db
            .doc('users/member-a/purchases/purchase')
            .set(persisted.toMap());
      }
      if (invalid == 'removed-member') {
        await db.doc('wallets/shared-wallet').update({
          'memberIds': ['member-b', 'other'],
        });
      }
      await detail(tester, purchase);
      await tester.tap(find.text('Visão total'));
      await tester.pumpAndSettle();
      if (invalid == 'outside-period') {
        await tester.tap(find.text('Todo o período'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Mês atual').last);
        await tester.pumpAndSettle();
      }
      expect(find.text('Histórico comprovado: 0 compras'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('purchase-total-empty')),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
      if (invalid == 'missing') await capture(tester, 'total-empty');
    });
  }

  testWidgets('S20 resumo e consumo mantêm 26 itens e rascunho entre abas', (
    tester,
  ) async {
    final purchase = consumptionPurchase().copyWith(
      items: List.generate(
        26,
        (i) => consumptionPurchase().items.first.copyWith(
          id: 'item-$i',
          name: 'Produto $i',
        ),
      ),
    );
    await repository.savePurchase(purchase);
    await detail(tester, purchase, scale: 1.3);
    expect(find.textContaining('shared-wallet'), findsNothing);
    await tester.scrollUntilVisible(
      find.text('Produto 25'),
      200,
      scrollable: find.descendant(
        of: find.byKey(const ValueKey('purchase-summary-scroll')),
        matching: find.byType(Scrollable),
      ),
    );
    expect(find.text('Produto 25'), findsOneWidget);
    await selectTab(tester, 'Consumo por item');
    await tester.scrollUntilVisible(
      find.byKey(const ValueKey('consumption-item-25')),
      200,
      scrollable: find.descendant(
        of: find.byKey(const ValueKey('purchase-consumption-scroll')),
        matching: find.byType(Scrollable),
      ),
    );
    await Scrollable.ensureVisible(
      tester.element(find.byKey(const ValueKey('consumption-item-25'))),
      alignment: .5,
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('consumption-item-25')));
    await tester.pumpAndSettle();
    expect(find.text('Ninguém'), findsNothing);
    await tester.tap(find.byKey(const ValueKey('choose-member-a')));
    await tester.pumpAndSettle();
    await selectTab(tester, 'Visão total');
    await selectTab(tester, 'Consumo por item');
    await tester.scrollUntilVisible(
      find.byKey(const ValueKey('consumption-item-25')),
      200,
      scrollable: find.descendant(
        of: find.byKey(const ValueKey('purchase-consumption-scroll')),
        matching: find.byType(Scrollable),
      ),
    );
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('consumption-item-25')),
        matching: find.text('Aline'),
      ),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
    await tester.tap(find.byKey(const ValueKey('save-purchase-consumption')));
    await tester.pumpAndSettle();
    expect(
      (await repository.getPurchaseById(
        'purchase',
      ))!.items.last.consumptions.single.consumerId,
      'member-a',
    );
    await selectTab(tester, 'Visão total');
    expect(find.text('Consumo ainda não definido'), findsNothing);
  });

  testWidgets(
    'S20 dashboard usa dados reais, Sem categoria e totais sem somar Ambos',
    (tester) async {
      final purchase = consumptionPurchase().copyWith(
        items: [
          for (final item in consumptionPurchase().items)
            item.copyWith(
              consumptions: consumptionSeventyThirty,
              financialCategory: '',
            ),
        ],
      );
      await repository.savePurchase(purchase);
      await repository.savePurchase(
        purchase.copyWith(id: 'previous', purchaseDate: DateTime(2026, 9, 4)),
      );
      await detail(tester, purchase);
      await capture(tester, 'summary');
      await selectTab(tester, 'Consumo por item');
      await capture(tester, 'consumption');
      await Scrollable.ensureVisible(
        tester.element(find.byKey(const ValueKey('consumption-item-0'))),
        alignment: .5,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('consumption-item-0')));
      await tester.pumpAndSettle();
      await capture(tester, 'selector');
      await tester.tap(find.byKey(const ValueKey('choose-both')));
      await tester.pumpAndSettle();
      await selectTab(tester, 'Visão total');
      await capture(tester, 'total');
      expect(find.text('Histórico comprovado: 2 compras'), findsOneWidget);
      expect(find.text('R\$ 80,00'), findsWidgets);
      expect(find.text('R\$ 56,00'), findsOneWidget);
      expect(find.text('R\$ 24,00'), findsOneWidget);
      await tester.scrollUntilVisible(
        find.text('Sem categoria'),
        150,
        scrollable: find.descendant(
          of: find.byKey(const ValueKey('purchase-total-scroll')),
          matching: find.byType(Scrollable),
        ),
      );
      expect(find.text('Sem categoria'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('Solo não cria card de segunda pessoa', (tester) async {
    final purchase = consumptionPurchase(scopeId: 'user:member-a');
    await repository.savePurchase(purchase);
    await detail(tester, purchase, solo: true);
    await selectTab(tester, 'Visão total');
    expect(find.text('Matheus'), findsNothing);
    expect(find.text('Aline'), findsOneWidget);
    expect(find.text('Total atribuído'), findsOneWidget);
  });
}
