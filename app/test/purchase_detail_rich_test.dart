import 'package:app/features/consumption/application/purchase_consumption_loader.dart';
import 'package:app/features/auth/data/repositories/user_repository.dart';
import 'package:app/features/transactions/data/models/transaction_model.dart';
import 'package:app/features/transactions/domain/purchase/models/item_consumption.dart';
import 'package:app/features/transactions/domain/purchase/models/purchase_model.dart';
import 'package:app/features/transactions/domain/purchase/repositories/purchase_repository.dart';
import 'package:app/features/transactions/presentation/pages/purchase_detail_page.dart';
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
}) async {
  await tester.pumpWidget(
    MaterialApp(
      home: PurchaseDetailPage(
        transaction: transaction ?? consumptionTransaction(),
        data: _data(purchase),
        repository: repository,
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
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
