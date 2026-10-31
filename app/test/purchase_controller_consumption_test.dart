import 'package:app/features/transactions/data/models/transaction_item_model.dart';
import 'package:app/features/transactions/domain/purchase/models/item_consumption.dart';
import 'package:app/features/transactions/domain/purchase/models/purchase_model.dart';
import 'package:app/features/transactions/domain/purchase/repositories/purchase_repository.dart';
import 'package:app/features/transactions/domain/purchase/services/purchase_flow_service.dart';
import 'package:app/features/transactions/domain/purchase/usecases/analyze_purchase_usecase.dart';
import 'package:app/features/transactions/domain/purchase/usecases/complete_purchase_usecase.dart';
import 'package:app/features/transactions/domain/purchase/usecases/save_purchase_to_repository_usecase.dart';
import 'package:app/features/transactions/presentation/controllers/purchase_controller.dart';
import 'package:flutter_test/flutter_test.dart';

class _FakePurchaseRepository implements PurchaseRepository {
  @override
  Future<void> savePurchase(PurchaseModel purchase) async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  late PurchaseController controller;

  setUp(() {
    controller = PurchaseController(
      purchaseFlowService: PurchaseFlowService(
        completePurchaseUseCase: CompletePurchaseUseCase(
          analyzePurchaseUseCase: const AnalyzePurchaseUseCase(),
          savePurchaseUseCase: SavePurchaseToRepositoryUseCase(
            purchaseRepository: _FakePurchaseRepository(),
          ),
        ),
      ),
    );
  });

  tearDown(() => controller.dispose());

  TransactionItemModel item(List<ItemConsumption> consumptions) =>
      TransactionItemModel(
        id: 'item-1',
        transactionId: 'transaction-1',
        name: 'Leite',
        brand: '',
        quantity: 1,
        unit: 'un',
        unitPrice: 5,
        totalPrice: 5,
        taxonomyId: 'market',
        category: 'Alimentação',
        subcategory: 'Mercado',
        productCategoryId: '',
        productCategoryName: '',
        consumptions: consumptions,
        createdAt: DateTime(2026, 10, 30),
      );

  test('keeps the new partner assignment when an item is edited', () {
    controller.addTransactionItem(
      item(const [
        ItemConsumption(consumerId: 'current-user', percentage: 1),
      ]),
    );

    controller.updateTransactionItem(
      originalItemId: 'item-1',
      updatedItem: item(const [
        ItemConsumption(consumerId: 'partner-user', percentage: 1),
      ]),
    );

    expect(
      controller.items.single.consumptions.single.consumerId,
      'partner-user',
    );
  });

  test('does not clear consumption when an unrelated update omits it', () {
    controller.addTransactionItem(
      item(const [
        ItemConsumption(consumerId: 'partner-user', percentage: 1),
      ]),
    );

    controller.updateTransactionItem(
      originalItemId: 'item-1',
      updatedItem: item(const []),
    );

    expect(
      controller.items.single.consumptions.single.consumerId,
      'partner-user',
    );
  });
}
