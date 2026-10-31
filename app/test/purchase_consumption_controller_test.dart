import 'package:app/features/consumption/presentation/controllers/purchase_consumption_controller.dart';
import 'package:app/features/transactions/domain/purchase/models/item_consumption.dart';
import 'package:app/features/transactions/domain/purchase/models/purchase_item_model.dart';
import 'package:app/features/transactions/domain/purchase/models/purchase_model.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final date = DateTime.utc(2026, 10, 4);

  PurchaseItemModel item({
    String id = 'item-1',
    String? productId = 'product-1',
    double quantity = 2,
    String unit = 'un',
    double totalPrice = 20,
    List<ItemConsumption> consumptions = const [],
  }) => PurchaseItemModel(
    id: id,
    purchaseId: 'purchase-1',
    productId: productId,
    merchantId: 'merchant-1',
    name: 'Produto real',
    brand: '',
    quantity: quantity,
    unit: unit,
    unitPrice: 10,
    totalPrice: totalPrice,
    barcode: '123',
    printedCode: '7',
    discount: 0,
    taxonomyId: '',
    financialCategory: 'Alimentação',
    financialSubcategory: 'Mercado',
    productCategoryId: '',
    productCategoryName: '',
    consumptions: consumptions,
    createdAt: date,
  );

  PurchaseModel purchase(List<PurchaseItemModel> items) => PurchaseModel(
    id: 'purchase-1',
    userId: 'member-a',
    walletId: 'shared-wallet',
    merchantId: 'merchant-1',
    merchantName: 'Mercado real',
    financialCategory: 'Alimentação',
    financialSubcategory: 'Mercado',
    items: items,
    subtotal: 45,
    discount: 5,
    total: 40,
    purchaseDate: date,
    createdAt: date,
    updatedAt: date,
  );

  PurchaseConsumptionController shared(List<PurchaseItemModel> items) =>
      PurchaseConsumptionController(
        purchase: purchase(items),
        scopeId: 'household:member-a|member-b',
        memberIds: const ['member-a', 'member-b'],
      );

  const customBoth = [
    ItemConsumption(
      consumerId: 'member-a',
      percentage: 0.7,
      quantity: 1.4,
      source: ItemConsumptionSource.intelligence,
      confidence: 0.95,
    ),
    ItemConsumption(consumerId: 'member-b', percentage: 0.3, quantity: 0.6),
  ];

  test('Solo atribui somente ao usuário do escopo no rascunho', () {
    final original = purchase([item()]);
    final controller = PurchaseConsumptionController(
      purchase: original,
      scopeId: 'user:member-a',
      memberIds: const ['member-a', 'member-b'],
    );

    expect(controller.isSolo, isTrue);
    expect(controller.memberIds, ['member-a']);
    expect(controller.canSelectBoth, isFalse);
    expect(controller.selectedMemberIds('item-1'), ['member-a']);
    expect(controller.items.single.consumptions.single.percentage, 1);
    expect(controller.hasChanges, isTrue);
    expect(controller.summary.members['member-a']!.value, 20);
    expect(controller.summary.members['member-a']!.quantitiesByUnit, {'un': 2});
    expect(original.items.single.consumptions, isEmpty);
    expect(() => controller.selectBoth('item-1'), throwsStateError);
    expect(
      () => controller.selectMember('item-1', 'member-b'),
      throwsArgumentError,
    );
  });

  test('Nós não inventa consumidor para compra antiga sem atribuição', () {
    final controller = shared([item()]);

    expect(controller.isSolo, isFalse);
    expect(controller.canSelectBoth, isTrue);
    expect(controller.items.single.consumptions, isEmpty);
    expect(controller.hasChanges, isFalse);
    expect(controller.isAssigned('item-1'), isFalse);
    expect(controller.summary.unassignedItemCount, 1);
    expect(controller.summary.unassignedValue, 20);
    expect(controller.summary.assignedValue, 0);
  });

  test('Nós permite membro A com todo valor e quantidade', () {
    final controller = shared([item()]);
    controller.selectMember('item-1', 'member-a');

    expect(controller.selectedMemberIds('item-1'), ['member-a']);
    expect(controller.summary.members['member-a']!.value, 20);
    expect(controller.summary.members['member-a']!.quantitiesByUnit, {'un': 2});
    expect(controller.summary.members['member-a']!.equivalentItemCount, 1);
    expect(controller.summary.members['member-b']!.value, 0);
    expect(controller.editedAssignments.keys, ['item-1']);
  });

  test('Nós permite membro B com todo valor e quantidade', () {
    final controller = shared([item()]);
    controller.selectMember('item-1', 'member-b');

    expect(controller.selectedMemberIds('item-1'), ['member-b']);
    expect(controller.summary.members['member-b']!.value, 20);
    expect(controller.summary.members['member-b']!.quantitiesByUnit, {'un': 2});
    expect(controller.summary.members['member-a']!.value, 0);
    expect(controller.summary.unassignedItemCount, 0);
  });

  test('Ambos usa o padrão existente 50/50 quando não há divisão salva', () {
    final controller = shared([item()]);
    controller.selectBoth('item-1');

    expect(controller.selectedMemberIds('item-1'), ['member-a', 'member-b']);
    expect(
      controller.items.single.consumptions.map((entry) => entry.percentage),
      [0.5, 0.5],
    );
    for (final member in controller.summary.members.values) {
      expect(member.value, 10);
      expect(member.quantitiesByUnit, {'un': 1});
      expect(member.equivalentItemCount, 0.5);
    }
  });

  test('Ambos mantém 70/30 persistido e sua proveniência', () {
    final controller = shared([item(consumptions: customBoth)]);
    controller.selectBoth('item-1');

    expect(controller.hasChanges, isFalse);
    expect(controller.items.single.consumptions, customBoth);
    expect(controller.summary.members['member-a']!.value, 14);
    expect(controller.summary.members['member-a']!.quantitiesByUnit, {
      'un': 1.4,
    });
    expect(controller.summary.members['member-b']!.value, 6);
    expect(controller.summary.members['member-b']!.quantitiesByUnit, {
      'un': 0.6,
    });
  });

  test('voltar a Ambos restaura exatamente os percentuais persistidos', () {
    final controller = shared([item(consumptions: customBoth)]);
    controller.selectMember('item-1', 'member-b');
    expect(controller.hasChanges, isTrue);
    expect(controller.sharesForBoth('item-1'), customBoth);

    controller.selectBoth('item-1');

    expect(controller.hasChanges, isFalse);
    expect(controller.editedAssignments, isEmpty);
    expect(controller.items.single.consumptions, customBoth);
  });

  test('resumo agrega múltiplos itens sem somar unidades incompatíveis', () {
    final controller = shared([
      item(id: 'a', quantity: 2, totalPrice: 20),
      item(id: 'b', quantity: 3, unit: 'kg', totalPrice: 30),
      item(id: 'both', quantity: 4, totalPrice: 40),
    ]);
    controller.selectMember('a', 'member-a');
    controller.selectMember('b', 'member-b');
    controller.selectBoth('both');

    expect(controller.summary.members['member-a']!.value, 40);
    expect(controller.summary.members['member-a']!.quantitiesByUnit, {'un': 4});
    expect(controller.summary.members['member-b']!.value, 50);
    expect(controller.summary.members['member-b']!.quantitiesByUnit, {
      'kg': 3,
      'un': 2,
    });
    expect(controller.summary.assignedValue, 90);
    expect(controller.summary.unassignedValue, 0);
  });

  test('percentual ausente não é deduzido da quantidade ou do consumidor', () {
    const legacy = [ItemConsumption(consumerId: 'member-a', quantity: 2)];
    final controller = shared([item(consumptions: legacy)]);

    expect(controller.items.single.consumptions, legacy);
    expect(controller.hasChanges, isFalse);
    expect(controller.summary.assignedValue, 0);
    expect(controller.summary.unassignedValue, 20);

    controller.selectMember('item-1', 'member-a');
    expect(controller.items.single.consumptions.single.percentage, 1);
    expect(controller.summary.assignedValue, 20);
  });

  test('atribuição de outro contexto é retida sem contaminar o resumo', () {
    const legacy = [
      ItemConsumption(consumerId: 'other-household', percentage: 1),
    ];
    final controller = shared([item(consumptions: legacy)]);

    expect(controller.items.single.consumptions, legacy);
    expect(controller.hasChanges, isFalse);
    expect(controller.isAssigned('item-1'), isFalse);
    expect(controller.summary.unassignedItemCount, 1);
    expect(controller.summary.assignedValue, 0);
    expect(
      () => controller.selectMember('item-1', 'other-household'),
      throwsArgumentError,
    );
  });

  test(
    'percentuais inválidos ou duplicados não são normalizados silenciosamente',
    () {
      final invalidAssignments = [
        const [ItemConsumption(consumerId: 'member-a', percentage: 0.7)],
        const [ItemConsumption(consumerId: 'member-a', percentage: -1)],
        const [ItemConsumption(consumerId: 'member-a', percentage: double.nan)],
        const [
          ItemConsumption(consumerId: 'member-a', percentage: 0.5),
          ItemConsumption(consumerId: 'member-a', percentage: 0.5),
        ],
      ];
      for (final assignments in invalidAssignments) {
        final controller = shared([item(consumptions: assignments)]);
        expect(controller.hasChanges, isFalse);
        expect(controller.isAssigned('item-1'), isFalse);
        expect(controller.summary.assignedValue, 0);
        expect(controller.summary.unassignedItemCount, 1);
        controller.selectBoth('item-1');
        expect(controller.isAssigned('item-1'), isTrue);
      }
    },
  );

  test(
    'compra antiga incompleta permanece legível sem productId ou categoria',
    () {
      final incomplete = PurchaseItemModel.fromMap({
        'id': 'legacy-item',
        'name': 'Item antigo',
        'quantity': 1,
        'totalPrice': 5,
      });
      final original = purchase([incomplete]).copyWith(merchantName: '');
      final controller = PurchaseConsumptionController(
        purchase: original,
        scopeId: 'household:member-a|member-b',
        memberIds: const ['member-a', 'member-b'],
      );

      expect(controller.items.single.productId, isNull);
      expect(controller.items.single.productCategoryId, isEmpty);
      expect(controller.purchase.merchantName, isEmpty);
      expect(controller.summary.unassignedValue, 5);
      controller.selectMember('legacy-item', 'member-a');
      expect(controller.summary.members['member-a']!.value, 5);
      expect(controller.items.single.productId, isNull);
    },
  );

  test('26 itens reais são mantidos na ordem e atribuídos individualmente', () {
    final controller = shared([
      for (var index = 0; index < 26; index++) item(id: 'item-$index'),
    ]);
    controller.selectMember('item-0', 'member-a');
    controller.selectMember('item-25', 'member-b');

    expect(controller.items.length, 26);
    expect(controller.items.first.id, 'item-0');
    expect(controller.items.last.id, 'item-25');
    expect(controller.editedAssignments.keys, ['item-0', 'item-25']);
    expect(controller.summary.unassignedItemCount, 24);
  });

  test(
    'edição preserva a compra original e todos os demais campos dos itens',
    () {
      final original = purchase([item()]);
      final originalMap = original.toMap();
      final originalItemMap = original.items.single.toMap()
        ..remove('consumptions');
      final controller = PurchaseConsumptionController(
        purchase: original,
        scopeId: 'household:member-a|member-b',
        memberIds: const ['member-a', 'member-b'],
      );
      controller.selectBoth('item-1');

      expect(original.toMap(), originalMap);
      expect(controller.purchase.toMap(), originalMap);
      expect(
        controller.items.single.toMap()..remove('consumptions'),
        originalItemMap,
      );
      expect(original.items.single.consumptions, isEmpty);
      expect(controller.purchase.walletId, 'shared-wallet');
      expect(controller.purchase.subtotal, 45);
      expect(controller.purchase.discount, 5);
      expect(controller.purchase.total, 40);
    },
  );

  test('rascunho e resumo não permitem mutação externa', () {
    final controller = shared([item()]);
    controller.selectBoth('item-1');

    expect(() => controller.items.clear(), throwsUnsupportedError);
    expect(
      () => controller.items.single.consumptions.clear(),
      throwsUnsupportedError,
    );
    expect(() => controller.editedAssignments.clear(), throwsUnsupportedError);
    expect(() => controller.summary.members.clear(), throwsUnsupportedError);
    expect(
      () => controller.summary.members['member-a']!.quantitiesByUnit.clear(),
      throwsUnsupportedError,
    );
  });

  test(
    'item sem identidade única permanece visível sem atualização ambígua',
    () {
      final controller = shared([
        item(id: ''),
        item(id: 'dup'),
        item(id: 'dup'),
      ]);

      expect(controller.items.length, 3);
      expect(controller.canEditItem(''), isFalse);
      expect(controller.canEditItem('dup'), isFalse);
      expect(controller.hasChanges, isFalse);
      expect(
        () => controller.selectMember('dup', 'member-a'),
        throwsStateError,
      );
      expect(controller.summary.unassignedItemCount, 3);
    },
  );

  test('escopo desconhecido não oferece consumidor por inferência', () {
    final controller = PurchaseConsumptionController(
      purchase: purchase([item()]),
      scopeId: '',
      memberIds: const ['member-a', 'member-b'],
    );

    expect(controller.memberIds, isEmpty);
    expect(controller.canSelectBoth, isFalse);
    expect(controller.canEditItem('item-1'), isFalse);
    expect(controller.hasChanges, isFalse);
    expect(controller.summary.unassignedItemCount, 1);
  });
}
