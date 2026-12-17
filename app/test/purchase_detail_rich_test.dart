import 'package:app/features/consumption/application/purchase_consumption_loader.dart';
import 'package:app/features/auth/data/repositories/user_repository.dart';
import 'package:app/features/transactions/data/models/transaction_model.dart';
import 'package:app/features/home/presentation/widgets/orbit_home_primitives.dart';
import 'package:app/features/transactions/domain/purchase/models/item_consumption.dart';
import 'package:app/features/transactions/domain/purchase/models/purchase_item_metadata_update.dart';
import 'package:app/features/transactions/domain/purchase/models/purchase_model.dart';
import 'package:app/features/transactions/domain/purchase/repositories/purchase_repository.dart';
import 'package:app/features/transactions/presentation/pages/purchase_detail_page.dart';
import 'package:app/features/transactions/presentation/pages/purchase_items_editor_page.dart';
import 'package:app/features/transactions/presentation/pages/transaction_detail_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fixtures/purchase_consumption_fixture.dart';

class _RichRepository implements PurchaseRepository {
  _RichRepository(this.purchases);
  List<PurchaseModel> purchases;
  bool updated = false;

  @override
  Future<void> savePurchase(PurchaseModel purchase) async =>
      purchases = [...purchases, purchase];
  @override
  Future<PurchaseModel?> getPurchaseById(String id) async =>
      purchases.where((p) => p.id == id).firstOrNull;
  @override
  Future<PurchaseModel?> getPurchaseByContext({
    required String purchaseId,
    required String walletId,
    required String scopeId,
    bool allowLegacy = true,
  }) async => purchases
      .where(
        (p) =>
            p.id == purchaseId &&
            p.walletId == walletId &&
            p.scopeId == scopeId,
      )
      .firstOrNull;
  @override
  Future<List<PurchaseModel>> getPurchasesByScope({
    required String scopeId,
    DateTime? startDate,
    DateTime? endDate,
  }) async => purchases
      .where(
        (p) =>
            p.scopeId == scopeId &&
            (startDate == null || !p.purchaseDate.isBefore(startDate)) &&
            (endDate == null || !p.purchaseDate.isAfter(endDate)),
      )
      .toList();
  @override
  Future<PurchaseModel> updateItemConsumptions({
    required PurchaseModel original,
    required String scopeId,
    required Map<String, List<ItemConsumption>> assignments,
  }) async {
    updated = true;
    return original;
  }

  @override
  Future<PurchaseModel> updateItemMetadata({
    required PurchaseModel original,
    required TransactionModel transaction,
    required String scopeId,
    required List<PurchaseItemMetadataUpdate> updates,
  }) async {
    final byId = {for (final update in updates) update.itemId: update};
    final updated = original.copyWith(
      items: [
        for (final item in original.items)
          if (byId.containsKey(item.id))
            item.copyWith(
              name: byId[item.id]!.name,
              brand: byId[item.id]!.brand,
              barcode: byId[item.id]!.barcode,
              clearBarcode: byId[item.id]!.barcode == null,
            )
          else
            item,
      ],
    );
    purchases = [
      for (final purchase in purchases)
        if (purchase.id == original.id) updated else purchase,
    ];
    return updated;
  }

  @override
  Future<List<PurchaseModel>> getPurchasesByWallet(String walletId) async =>
      purchases.where((p) => p.walletId == walletId).toList();
  @override
  Future<List<PurchaseModel>> getPurchasesByMerchant(String merchantId) async =>
      purchases.where((p) => p.merchantId == merchantId).toList();
  @override
  Future<List<PurchaseModel>> getPurchasesByDateRange({
    required String walletId,
    required DateTime startDate,
    required DateTime endDate,
  }) async => getPurchasesByScope(
    scopeId: consumptionScope,
    startDate: startDate,
    endDate: endDate,
  );
  @override
  Future<void> deletePurchase(String purchaseId) async {}
}

PurchaseConsumptionData _data(PurchaseModel purchase) =>
    PurchaseConsumptionData(
      purchase: purchase,
      scopeId: purchase.scopeId ?? 'user:member-a',
      walletName: 'Conta real',
      wallet: consumptionWallet(),
      availableWallets: [consumptionWallet()],
      members: const [
        UserProfileSummary(userId: 'member-a', displayName: 'Aline'),
        UserProfileSummary(userId: 'member-b', displayName: 'Matheus'),
      ],
    );

Future<void> _pump(
  WidgetTester tester, {
  required PurchaseModel purchase,
  required _RichRepository repository,
  TransactionModel? transaction,
  TransactionDetailSave? saveEdits,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      home: PurchaseDetailPage(
        transaction: transaction ?? consumptionTransaction(),
        currentUserId: 'member-a',
        data: _data(purchase),
        repository: repository,
        saveEdits: saveEdits,
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  Future<List<PurchaseItemMetadataUpdate>?> pumpItemEditor(
    WidgetTester tester, {
    required PurchaseModel purchase,
    required PurchaseItemBarcodeScanner scanner,
    List<UserProfileSummary> members = const [
      UserProfileSummary(userId: 'member-a', displayName: 'Aline'),
      UserProfileSummary(userId: 'member-b', displayName: 'Matheus'),
    ],
  }) async {
    List<PurchaseItemMetadataUpdate>? saved;
    await tester.pumpWidget(
      MaterialApp(
        home: PurchaseItemsEditorPage(
          purchase: purchase,
          members: members,
          currentUserId: 'member-a',
          scanBarcode: scanner,
          onSave: (updates) async {
            saved = updates;
          },
        ),
      ),
    );
    await tester.pumpAndSettle();
    return saved;
  }

  Future<void> enterEdit(WidgetTester tester) async {
    final scrollable = find.byType(Scrollable).first;
    tester.state<ScrollableState>(scrollable).position.jumpTo(0);
    await tester.pumpAndSettle();
    final field = find.text('Compra da semana').first;
    await tester.scrollUntilVisible(
      field,
      300,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pump();
    await tester.tap(field);
    await tester.pumpAndSettle();
  }

  testWidgets('header uses description and merchant as secondary data', (
    tester,
  ) async {
    final repository = _RichRepository([consumptionPurchase()]);
    await _pump(
      tester,
      purchase: consumptionPurchase(),
      repository: repository,
    );
    expect(find.text('Compra da semana'), findsWidgets);
    expect(find.text('Mercado informado'), findsOneWidget);
  });

  testWidgets('autoria persistida usa o nome do membro no Resumo', (
    tester,
  ) async {
    final repository = _RichRepository([consumptionPurchase()]);
    await _pump(
      tester,
      purchase: consumptionPurchase(),
      repository: repository,
      transaction: consumptionTransaction().copyWith(
        createdByUserId: 'member-a',
      ),
    );
    expect(find.text('Cadastrada por'), findsOneWidget);
    expect(find.text('Aline'), findsWidgets);
    expect(find.text('Responsabilidade'), findsNothing);
    expect(find.text('Datas e histórico'), findsNothing);
  });

  testWidgets(
    'responsável previsto é alterado no Resumo sem abrir Pagar nem efetivar',
    (tester) async {
      final repository = _RichRepository([consumptionPurchase()]);
      TransactionDetailEditDraft? persisted;
      await _pump(
        tester,
        purchase: consumptionPurchase(),
        repository: repository,
        transaction: consumptionTransaction().copyWith(
          plannedPayerMemberId: 'member-b',
          paidByMemberId: null,
        ),
        saveEdits: (original, draft) async {
          persisted = draft;
          return original.copyWith(
            plannedPayerMemberId: draft.payerMemberId,
            paidByMemberId: null,
          );
        },
      );

      final responsible = find.text('Responsável previsto').last;
      await tester.scrollUntilVisible(
        responsible,
        240,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(responsible);
      await tester.pumpAndSettle();

      expect(find.text('Responsável pelo pagamento'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('transaction-payment-sheet')),
        findsNothing,
      );
      await tester.tap(find.text('Aline').last);
      await tester.pumpAndSettle();

      expect(persisted?.payerMemberId, 'member-a');
      expect(find.text('Responsável previsto atualizado.'), findsOneWidget);
      expect(find.text('Quem pagou'), findsNothing);
    },
  );

  testWidgets('registro legado sem autoria permanece neutro e pode editar', (
    tester,
  ) async {
    final repository = _RichRepository([consumptionPurchase()]);
    final legacyMap = consumptionTransaction().toMap()
      ..remove('createdByUserId');
    await _pump(
      tester,
      purchase: consumptionPurchase(),
      repository: repository,
      transaction: TransactionModel.fromMap(legacyMap),
    );
    expect(find.text('Cadastrada por'), findsNothing);
    await enterEdit(tester);
    expect(find.byType(AlertDialog), findsOneWidget);
  });

  testWidgets('negação de permissão ao salvar é exibida explicitamente', (
    tester,
  ) async {
    final repository = _RichRepository([consumptionPurchase()]);
    await _pump(
      tester,
      purchase: consumptionPurchase(),
      repository: repository,
      transaction: consumptionTransaction().copyWith(
        createdByUserId: 'member-a',
      ),
      saveEdits: (_, _) async =>
          throw StateError('Você não participa desta carteira.'),
    );
    await enterEdit(tester);
    await tester.tap(find.widgetWithText(FilledButton, 'Salvar'));
    await tester.pumpAndSettle();
    expect(find.text('Você não participa desta carteira.'), findsOneWidget);
  });

  testWidgets('summary supports one item and 26 items', (tester) async {
    final one = consumptionPurchase().copyWith(
      items: [consumptionPurchase().items.first],
    );
    final many = consumptionPurchase().copyWith(
      items: List.generate(
        26,
        (i) => consumptionPurchase().items.first.copyWith(id: 'i-$i'),
      ),
    );
    final repository = _RichRepository([many]);
    await _pump(tester, purchase: one, repository: repository);
    expect(find.text('Resumo'), findsOneWidget);
    await tester.tap(find.text('Resumo'));
    await tester.pump();
    await tester.tap(find.text('Visão total'));
    await tester.pumpAndSettle();
    expect(find.text('Todo o período'), findsOneWidget);
  });

  testWidgets('tabs use IndexedStack and preserve consumption draft', (
    tester,
  ) async {
    final repository = _RichRepository([consumptionPurchase()]);
    await _pump(
      tester,
      purchase: consumptionPurchase(),
      repository: repository,
    );
    await tester.tap(find.text('Consumo por item'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Visão total'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Consumo por item'));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('save-purchase-consumption')),
      findsOneWidget,
    );
  });

  testWidgets(
    'editar itens abre o editor próprio e não redireciona para Consumo',
    (tester) async {
      final repository = _RichRepository([consumptionPurchase()]);
      await _pump(
        tester,
        purchase: consumptionPurchase(),
        repository: repository,
      );

      await tester.scrollUntilVisible(
        find.byKey(const ValueKey('edit-purchase-items')),
        300,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(find.byKey(const ValueKey('edit-purchase-items')));
      await tester.pumpAndSettle();

      expect(find.text('Editar itens da compra'), findsOneWidget);
      expect(
        find.textContaining('Quantidade, unidade, preço, inclusão e remoção'),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('save-purchase-consumption')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('purchase-item-name-item-0')),
        findsNothing,
      );
    },
  );

  testWidgets(
    'editor salva correção cadastral e atualiza a lista sem reiniciar',
    (tester) async {
      final repository = _RichRepository([consumptionPurchase()]);
      await _pump(
        tester,
        purchase: consumptionPurchase(),
        repository: repository,
      );
      await tester.scrollUntilVisible(
        find.byKey(const ValueKey('edit-purchase-items')),
        300,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(find.byKey(const ValueKey('edit-purchase-items')));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('orbit-item-toggle-item-0')));
      await tester.pumpAndSettle();
      final name = find.byKey(const ValueKey('purchase-item-name-item-0'));
      await tester.enterText(name, 'Café orgânico');
      await tester.tap(
        find.byKey(const ValueKey('save-purchase-item-metadata')),
      );
      await tester.pumpAndSettle();

      expect(find.text('Café orgânico'), findsOneWidget);
      expect(repository.purchases.single.items.first.name, 'Café orgânico');
    },
  );

  testWidgets('editor abre os 26 itens sem perder a lista da compra', (
    tester,
  ) async {
    final many = consumptionPurchase().copyWith(
      items: List.generate(
        26,
        (index) => consumptionPurchase().items.first.copyWith(
          id: 'item-$index',
          purchaseId: 'purchase',
          name: 'Produto $index',
        ),
      ),
    );
    final repository = _RichRepository([many]);
    await _pump(tester, purchase: many, repository: repository);
    await tester.scrollUntilVisible(
      find.byKey(const ValueKey('edit-purchase-items')),
      300,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(find.byKey(const ValueKey('edit-purchase-items')));
    await tester.pumpAndSettle();

    expect(find.text('Produto 0'), findsOneWidget);
    final listScrollable = find
        .descendant(
          of: find.byKey(const ValueKey('purchase-items-editor-scroll')),
          matching: find.byType(Scrollable),
        )
        .first;
    await tester.scrollUntilVisible(
      find.text('Produto 25'),
      500,
      scrollable: listScrollable,
    );
    expect(find.text('Produto 25'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('save-purchase-item-metadata')),
      findsOneWidget,
    );
  });

  testWidgets('editor expõe classificação, valores e consumo persistidos', (
    tester,
  ) async {
    final item = consumptionPurchase().items.first.copyWith(
      financialCategory: 'Alimentação',
      financialSubcategory: 'Mercado',
      productCategoryName: 'Bebidas',
      consumptions: consumptionSeventyThirty,
    );
    final purchase = consumptionPurchase().copyWith(items: [item]);
    final repository = _RichRepository([purchase]);
    await _pump(tester, purchase: purchase, repository: repository);

    await tester.scrollUntilVisible(
      find.byKey(const ValueKey('edit-purchase-items')),
      300,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(find.byKey(const ValueKey('edit-purchase-items')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('orbit-item-toggle-item-0')));
    await tester.pumpAndSettle();

    expect(find.text('Classificação'), findsOneWidget);
    expect(find.text('Tipo de gasto'), findsOneWidget);
    expect(find.textContaining('Alimentação'), findsWidgets);
    expect(find.text('Contexto da compra'), findsOneWidget);
    expect(find.textContaining('Mercado'), findsWidgets);
    expect(find.text('Categoria do produto'), findsOneWidget);
    expect(find.textContaining('Bebidas'), findsWidgets);
    expect(find.text('Valores do lançamento original'), findsOneWidget);
    expect(find.text('Consumido por'), findsWidgets);
    expect(find.text('Ambos'), findsOneWidget);
    expect(find.textContaining('70%'), findsOneWidget);
    expect(find.textContaining('30%'), findsOneWidget);
  });

  testWidgets('editor mantém somente um item expandido por vez', (
    tester,
  ) async {
    final repository = _RichRepository([consumptionPurchase()]);
    await _pump(
      tester,
      purchase: consumptionPurchase(),
      repository: repository,
    );
    await tester.scrollUntilVisible(
      find.byKey(const ValueKey('edit-purchase-items')),
      300,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(find.byKey(const ValueKey('edit-purchase-items')));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('orbit-item-toggle-item-0')));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('purchase-item-name-item-0')),
      findsOneWidget,
    );
    await tester.scrollUntilVisible(
      find.byKey(const ValueKey('orbit-item-toggle-item-1')),
      300,
      scrollable: find
          .descendant(
            of: find.byKey(const ValueKey('purchase-items-editor-scroll')),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('orbit-item-toggle-item-1')));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('purchase-item-name-item-0')),
      findsNothing,
    );
    expect(
      find.byKey(const ValueKey('purchase-item-name-item-1')),
      findsOneWidget,
    );
  });

  testWidgets('scanner preenche somente o código do item expandido', (
    tester,
  ) async {
    List<PurchaseItemMetadataUpdate>? saved;
    await tester.pumpWidget(
      MaterialApp(
        home: PurchaseItemsEditorPage(
          purchase: consumptionPurchase(),
          members: const [
            UserProfileSummary(userId: 'member-a', displayName: 'Aline'),
            UserProfileSummary(userId: 'member-b', displayName: 'Matheus'),
          ],
          currentUserId: 'member-a',
          scanBarcode: (_) async => '7890000000001',
          onSave: (updates) async {
            saved = updates;
          },
        ),
      ),
    );
    await tester.tap(find.byKey(const ValueKey('orbit-item-toggle-item-1')));
    await tester.pumpAndSettle();
    await tester.ensureVisible(
      find.byKey(const ValueKey('purchase-item-scan-item-1')),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('purchase-item-scan-item-1')));
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<TextField>(
            find.byKey(const ValueKey('purchase-item-barcode-item-1')),
          )
          .controller!
          .text,
      '7890000000001',
    );
    await tester.tap(find.byKey(const ValueKey('save-purchase-item-metadata')));
    await tester.pumpAndSettle();
    expect(saved, hasLength(1));
    expect(saved!.single.itemId, 'item-1');
  });

  testWidgets('cancelar scanner preserva o código digitado', (tester) async {
    await pumpItemEditor(
      tester,
      purchase: consumptionPurchase(),
      scanner: (_) async => null,
    );
    await tester.tap(find.byKey(const ValueKey('orbit-item-toggle-item-0')));
    await tester.pumpAndSettle();
    final barcode = find.byKey(const ValueKey('purchase-item-barcode-item-0'));
    await tester.enterText(barcode, '123');
    await tester.ensureVisible(
      find.byKey(const ValueKey('purchase-item-scan-item-0')),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('purchase-item-scan-item-0')));
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(barcode).controller!.text, '123');
  });

  testWidgets('classificação e consumo são reunidos no mesmo salvamento', (
    tester,
  ) async {
    List<PurchaseItemMetadataUpdate>? saved;
    await tester.pumpWidget(
      MaterialApp(
        home: PurchaseItemsEditorPage(
          purchase: consumptionPurchase(),
          members: const [
            UserProfileSummary(userId: 'member-a', displayName: 'Aline'),
            UserProfileSummary(userId: 'member-b', displayName: 'Matheus'),
          ],
          currentUserId: 'member-a',
          scanBarcode: (_) async => null,
          onSave: (updates) async {
            saved = updates;
          },
        ),
      ),
    );
    await tester.tap(find.byKey(const ValueKey('orbit-item-toggle-item-0')));
    await tester.pumpAndSettle();
    await tester.ensureVisible(
      find.byKey(const ValueKey('purchase-item-product-category-item-0')),
    );
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey('purchase-item-product-category-item-0')),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.textContaining('Bebidas').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Matheus'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('save-purchase-item-metadata')));
    await tester.pumpAndSettle();
    expect(saved, hasLength(1));
    expect(saved!.single.productCategoryName, 'Bebidas');
    expect(saved!.single.consumptions!.single.consumerId, 'member-b');
  });

  testWidgets('editor mantém consumo no fluxo unificado', (tester) async {
    final repository = _RichRepository([consumptionPurchase()]);
    await _pump(
      tester,
      purchase: consumptionPurchase(),
      repository: repository,
    );
    await tester.scrollUntilVisible(
      find.byKey(const ValueKey('edit-purchase-items')),
      300,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(find.byKey(const ValueKey('edit-purchase-items')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('orbit-item-toggle-item-0')));
    await tester.pumpAndSettle();
    expect(find.text('Consumido por'), findsWidgets);
    expect(find.text('Eu'), findsOneWidget);
    expect(find.text('Matheus'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('save-purchase-item-metadata')),
      findsOneWidget,
    );
  });

  testWidgets('destinação exibe apenas opções permitidas pela carteira', (
    tester,
  ) async {
    final repository = _RichRepository([consumptionPurchase()]);
    await _pump(
      tester,
      purchase: consumptionPurchase(),
      repository: repository,
    );
    final destination = find.text('Destinada a');
    await tester.scrollUntilVisible(
      destination,
      300,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(destination);
    await tester.pumpAndSettle();

    expect(find.text('Eu'), findsOneWidget);
    expect(find.text('Parceiro'), findsOneWidget);
    expect(find.text('Nós'), findsWidgets);
  });

  testWidgets('save consumption remains wired in rich detail', (tester) async {
    final repository = _RichRepository([consumptionPurchase()]);
    await _pump(
      tester,
      purchase: consumptionPurchase(),
      repository: repository,
    );
    await tester.tap(find.text('Consumo por item'));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('save-purchase-consumption')),
      findsOneWidget,
    );
  });

  testWidgets('period selector exposes all supported periods', (tester) async {
    final repository = _RichRepository([consumptionPurchase()]);
    await _pump(
      tester,
      purchase: consumptionPurchase(),
      repository: repository,
    );
    await tester.tap(find.text('Visão total'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Todo o período'));
    await tester.pumpAndSettle();
    expect(find.text('Mês atual'), findsOneWidget);
    expect(find.text('Últimos 3 meses'), findsOneWidget);
    expect(find.text('Últimos 6 meses'), findsOneWidget);
    expect(find.text('Este ano'), findsOneWidget);
    expect(find.text('Todo o período'), findsWidgets);
  });

  testWidgets(
    'Visão total usa consumo atribuído dos itens, não orçamento nem valor da transação',
    (tester) async {
      final purchase = consumptionPurchase().copyWith(
        items: [
          for (final item in consumptionPurchase().items)
            item.copyWith(consumptions: consumptionSeventyThirty),
        ],
      );
      final repository = _RichRepository([purchase]);
      await _pump(tester, purchase: purchase, repository: repository);

      await tester.tap(find.text('Visão total'));
      await tester.pumpAndSettle();

      expect(find.text('Histórico comprovado: 1 compras'), findsOneWidget);
      expect(find.text('Categorias mais consumidas'), findsOneWidget);
      expect(find.text('Alimentação'), findsOneWidget);
      expect(find.text(orbitMoney(40)), findsNWidgets(3));
      expect(find.text('100% do total atribuído'), findsOneWidget);
      expect(find.text('Evolução do consumo'), findsOneWidget);
    },
  );

  test(
    'historical repository fixture excludes another scope and keeps Solo isolated',
    () async {
      final solo = consumptionPurchase(scopeId: 'user:member-a');
      final other = consumptionPurchase(
        id: 'other',
        scopeId: 'household:member-a|other',
      );
      final repository = _RichRepository([solo, other]);
      expect(
        (await repository.getPurchasesByScope(
          scopeId: 'user:member-a',
        )).single.id,
        'purchase',
      );
      expect(
        await repository.getPurchasesByScope(scopeId: consumptionScope),
        isEmpty,
      );
    },
  );
}
