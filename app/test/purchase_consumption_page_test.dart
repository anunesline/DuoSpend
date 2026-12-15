import 'package:app/features/auth/data/repositories/user_repository.dart';
import 'package:app/features/consumption/application/purchase_consumption_loader.dart';
import 'package:app/features/consumption/presentation/pages/purchase_consumption_page.dart';
import 'package:app/features/transactions/data/repositories/firebase_purchase_repository.dart';
import 'fixtures/fake_purchase_repository.dart';
import 'package:app/features/transactions/domain/purchase/models/item_consumption.dart';
import 'package:app/features/transactions/domain/purchase/models/purchase_item_model.dart';
import 'package:app/features/transactions/domain/purchase/models/purchase_model.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:firebase_auth_mocks/firebase_auth_mocks.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

const _members = [
  UserProfileSummary(userId: 'a', displayName: 'Pessoa A'),
  UserProfileSummary(userId: 'b', displayName: 'Pessoa B'),
];

PurchaseModel _purchase({
  int count = 1,
  bool solo = false,
  bool legacy = false,
  List<ItemConsumption> consumptions = const [],
}) {
  final at = DateTime(2026, 10, 4);
  return PurchaseModel(
    id: 'purchase',
    userId: 'a',
    walletId: 'wallet',
    scopeId: legacy
        ? null
        : solo
        ? 'user:a'
        : 'household:a|b',
    merchantName: legacy ? '' : 'Mercado registrado',
    financialCategory: '',
    financialSubcategory: '',
    items: List.generate(
      count,
      (i) => PurchaseItemModel(
        id: 'item-$i',
        purchaseId: 'purchase',
        name: 'Produto ${i + 1}',
        brand: '',
        quantity: 2,
        unit: 'un',
        unitPrice: 10,
        totalPrice: 20,
        taxonomyId: '',
        financialCategory: '',
        financialSubcategory: '',
        productCategoryId: '',
        productCategoryName: '',
        consumptions: consumptions,
        createdAt: at,
      ),
    ),
    subtotal: count * 20,
    discount: 0,
    total: count * 20,
    purchaseDate: at,
    createdAt: at,
    updatedAt: at,
  );
}

void main() {
  Future<({FakeFirebaseFirestore db, FirebasePurchaseRepository repository})>
  fixture(PurchaseModel purchase) async {
    final db = FakeFirebaseFirestore();
    final repository = fakePurchaseRepository(
      firestore: db,
      auth: MockFirebaseAuth(mockUser: MockUser(uid: 'a'), signedIn: true),
    );
    if (purchase.scopeId?.startsWith('household:') == true) {
      await db.doc('wallets/${purchase.walletId}').set({
        'id': purchase.walletId,
        'type': 'shared',
        'memberIds': ['a', 'b'],
      });
    }
    await repository.savePurchase(purchase);
    return (db: db, repository: repository);
  }

  Future<void> show(
    WidgetTester tester,
    PurchaseModel purchase,
    FirebasePurchaseRepository repository, {
    bool solo = false,
    double scale = 1,
  }) async {
    await tester.binding.setSurfaceSize(const Size(360, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark(),
        home: MediaQuery(
          data: MediaQueryData(textScaler: TextScaler.linear(scale)),
          child: PurchaseConsumptionPage(
            data: PurchaseConsumptionData(
              purchase: purchase,
              scopeId: solo ? 'user:a' : 'household:a|b',
              members: solo ? [_members.first] : _members,
            ),
            repository: repository,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> select(WidgetTester tester, String key, {int index = 0}) async {
    await tester.ensureVisible(find.byKey(ValueKey('consumption-item-$index')));
    await tester.tap(find.byKey(ValueKey('consumption-item-$index')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(ValueKey(key)));
    await tester.pumpAndSettle();
  }

  testWidgets('Nos edits are drafts until Save and saved selection reopens', (
    tester,
  ) async {
    final purchase = _purchase();
    final f = await fixture(purchase);
    await show(tester, purchase, f.repository);
    await select(tester, 'choose-both');
    expect(
      (await f.repository.getPurchaseById(
        purchase.id,
      ))!.items.single.consumptions,
      isEmpty,
    );
    expect(find.text('Ambos'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('save-purchase-consumption')));
    await tester.pumpAndSettle();
    final reopened = (await f.repository.getPurchaseById(purchase.id))!;
    expect(reopened.items.single.consumptions.map((e) => e.percentage), [
      .5,
      .5,
    ]);
    expect(find.text('Consumo salvo.'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await show(tester, reopened, f.repository);
    expect(find.text('Ambos'), findsOneWidget);
    expect(
      tester
          .widget<FilledButton>(
            find.byKey(const ValueKey('save-purchase-consumption')),
          )
          .onPressed,
      isNull,
    );
  });

  testWidgets('Solo offers only verified owner and persists on confirmation', (
    tester,
  ) async {
    final purchase = _purchase(solo: true);
    final f = await fixture(purchase);
    await show(tester, purchase, f.repository, solo: true);
    expect(
      (await f.repository.getPurchaseById(
        purchase.id,
      ))!.items.single.consumptions,
      isEmpty,
    );
    await tester.tap(find.byKey(const ValueKey('consumption-item-0')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('choose-a')), findsOneWidget);
    expect(find.byKey(const ValueKey('choose-b')), findsNothing);
    expect(find.byKey(const ValueKey('choose-both')), findsNothing);
    expect(find.text('Ninguém'), findsNothing);
    await tester.tap(find.byKey(const ValueKey('choose-a')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('save-purchase-consumption')));
    await tester.pumpAndSettle();
    final consumption = (await f.repository.getPurchaseById(
      purchase.id,
    ))!.items.single.consumptions.single;
    expect(consumption.consumerId, 'a');
    expect(consumption.percentage, 1);
  });

  testWidgets(
    'atribuição legada de membro ausente não quebra e é substituída somente ao salvar',
    (tester) async {
      final purchase = _purchase(
        consumptions: const [
          ItemConsumption(consumerId: 'removed-member', percentage: 1),
        ],
      );
      final f = await fixture(purchase);
      await show(tester, purchase, f.repository);

      expect(find.text('Definir consumo'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await select(tester, 'choose-b');
      expect(
        (await f.repository.getPurchaseById(
          purchase.id,
        ))!.items.single.consumptions.single.consumerId,
        'removed-member',
      );

      await tester.tap(find.byKey(const ValueKey('save-purchase-consumption')));
      await tester.pumpAndSettle();
      final saved = (await f.repository.getPurchaseById(purchase.id))!;
      expect(saved.items.single.consumptions.single.consumerId, 'b');
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('troca de contexto recompõe membros sem reiniciar o aplicativo', (
    tester,
  ) async {
    final shared = _purchase(
      consumptions: const [ItemConsumption(consumerId: 'b', percentage: 1)],
    );
    final f = await fixture(shared);
    final data = ValueNotifier(
      PurchaseConsumptionData(
        purchase: shared,
        scopeId: 'household:a|b',
        members: _members,
      ),
    );
    addTearDown(data.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: ValueListenableBuilder<PurchaseConsumptionData>(
          valueListenable: data,
          builder: (_, value, _) => PurchaseConsumptionPage(
            key: const ValueKey('consumption-page'),
            data: value,
            repository: f.repository,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Pessoa B'), findsWidgets);

    data.value = PurchaseConsumptionData(
      purchase: shared.copyWith(walletId: 'wallet-solo', scopeId: 'user:a'),
      scopeId: 'user:a',
      members: [_members.first],
    );
    await tester.pumpAndSettle();

    expect(find.text('Membro indisponível'), findsNothing);
    expect(find.text('Definir consumo'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('consumption-item-0')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('choose-a')), findsOneWidget);
    expect(find.byKey(const ValueKey('choose-b')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('26 legacy items remain reachable at S20 width with large text', (
    tester,
  ) async {
    final purchase = _purchase(count: 26, legacy: true);
    final f = await fixture(purchase);
    await show(tester, purchase, f.repository, scale: 1.4);
    expect(find.text('Compra registrada'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.scrollUntilVisible(
      find.text('Itens da compra · 26'),
      220,
      scrollable: find.descendant(
        of: find.byKey(const ValueKey('purchase-consumption-scroll')),
        matching: find.byType(Scrollable),
      ),
    );
    expect(find.text('Itens da compra · 26'), findsOneWidget);
    await tester.ensureVisible(
      find.byKey(const ValueKey('consumption-item-25')),
    );
    await tester.pumpAndSettle();
    expect(find.text('Produto 26'), findsOneWidget);
    await select(tester, 'choose-b', index: 25);
    expect(tester.takeException(), isNull);
    await tester.tap(find.byKey(const ValueKey('save-purchase-consumption')));
    await tester.pumpAndSettle();
    final saved = (await f.repository.getPurchaseById(purchase.id))!;
    expect(saved.items, hasLength(26));
    expect(saved.items.last.consumptions.single.consumerId, 'b');
    expect(saved.items.first.consumptions, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('S20 keeps long item and consumer selector in a compact row', (
    tester,
  ) async {
    final base = _purchase(count: 2);
    final first = base.items.first.copyWith(
      name: 'Bebida com descrição bastante longa para uma compra real',
      productCategoryId: 'drinks',
      productCategoryName: 'Bebidas',
    );
    final purchase = base.copyWith(items: [first, base.items.last]);
    final f = await fixture(purchase);
    await show(tester, purchase, f.repository, scale: 1.4);

    final firstSelector = find.byKey(const ValueKey('consumption-item-0'));
    final secondSelector = find.byKey(const ValueKey('consumption-item-1'));
    await tester.scrollUntilVisible(
      firstSelector,
      150,
      scrollable: find.descendant(
        of: find.byKey(const ValueKey('purchase-consumption-scroll')),
        matching: find.byType(Scrollable),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.local_drink_outlined), findsOneWidget);
    expect(
      (tester.getTopLeft(firstSelector).dy -
              tester.getTopLeft(find.text(first.name)).dy)
          .abs(),
      lessThan(35),
    );
    expect(
      tester.getTopLeft(secondSelector).dy -
          tester.getTopLeft(firstSelector).dy,
      lessThan(110),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('existing custom Both percentages shown without replacing them', (
    tester,
  ) async {
    final purchase = _purchase(
      consumptions: const [
        ItemConsumption(consumerId: 'a', percentage: .7),
        ItemConsumption(consumerId: 'b', percentage: .3),
      ],
    );
    final f = await fixture(purchase);
    await show(tester, purchase, f.repository);
    await tester.tap(find.byKey(const ValueKey('consumption-item-0')));
    await tester.pumpAndSettle();
    expect(find.text('Pessoa A 70% • Pessoa B 30%'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('choose-both')));
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<FilledButton>(
            find.byKey(const ValueKey('save-purchase-consumption')),
          )
          .onPressed,
      isNull,
    );
  });

  testWidgets('concurrent item change shows conflict and preserves draft', (
    tester,
  ) async {
    final purchase = _purchase();
    final f = await fixture(purchase);
    await show(tester, purchase, f.repository);
    await select(tester, 'choose-a');
    await f.repository.savePurchase(
      purchase.copyWith(items: [purchase.items.single.copyWith(quantity: 3)]),
    );
    await tester.tap(find.byKey(const ValueKey('save-purchase-consumption')));
    await tester.pumpAndSettle();
    expect(
      find.text('Este item foi atualizado. Abra a compra novamente.'),
      findsOneWidget,
    );
    expect(
      (await f.repository.getPurchaseById(
        purchase.id,
      ))!.items.single.consumptions,
      isEmpty,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('leaving an unsaved draft requires explicit discard', (
    tester,
  ) async {
    final purchase = _purchase();
    final f = await fixture(purchase);
    await show(tester, purchase, f.repository);
    await select(tester, 'choose-a');
    final context = tester.element(find.byType(PurchaseConsumptionPage));
    Navigator.of(context).maybePop();
    await tester.pumpAndSettle();
    expect(find.text('Sair sem salvar o consumo?'), findsOneWidget);
    await tester.tap(find.text('Continuar revisando'));
    await tester.pumpAndSettle();
    expect(
      (await f.repository.getPurchaseById(
        purchase.id,
      ))!.items.single.consumptions,
      isEmpty,
    );
  });
}
