import 'package:app/features/home/data/models/wallet_model.dart';
import 'package:app/features/transactions/data/models/transaction_model.dart';
import 'package:app/features/transactions/domain/purchase/models/item_consumption.dart';
import 'package:app/features/transactions/domain/purchase/models/purchase_item_model.dart';
import 'package:app/features/transactions/domain/purchase/models/purchase_model.dart';

const consumptionScope = 'household:member-a|member-b';
final consumptionDate = DateTime.utc(2026, 10, 4);

PurchaseModel consumptionPurchase({
  String id = 'purchase',
  String? scopeId = consumptionScope,
}) => PurchaseModel(
  id: id,
  userId: 'member-a',
  walletId: 'shared-wallet',
  scopeId: scopeId,
  merchantName: 'Mercado informado',
  financialCategory: 'Alimentação',
  financialSubcategory: 'Mercado',
  items: [
    for (var index = 0; index < 2; index++)
      PurchaseItemModel(
        id: 'item-$index',
        purchaseId: id,
        productId: 'product-$index',
        name: 'Produto $index',
        brand: '',
        quantity: 2,
        unit: 'un',
        unitPrice: 10,
        totalPrice: 20,
        taxonomyId: 'market',
        financialCategory: 'Alimentação',
        financialSubcategory: 'Mercado',
        productCategoryId: '',
        productCategoryName: '',
        createdAt: consumptionDate,
      ),
  ],
  subtotal: 40,
  discount: 5,
  total: 35,
  purchaseDate: consumptionDate,
  createdAt: consumptionDate,
  updatedAt: consumptionDate,
);

WalletModel consumptionWallet({bool shared = true, List<String>? members}) =>
    WalletModel(
      id: 'shared-wallet',
      name: 'Conta real',
      balance: 1234,
      ownerId: 'member-a',
      type: shared ? WalletType.shared : WalletType.individual,
      memberIds: members ?? (shared ? ['member-b', 'member-a'] : ['member-a']),
      createdAt: consumptionDate,
      updatedAt: consumptionDate,
    );

TransactionModel consumptionTransaction({
  String id = 'purchase',
  bool installment = false,
  String? groupId,
}) => TransactionModel(
  id: id,
  description: 'Compra da semana',
  value: 35,
  type: 'expense',
  date: consumptionDate,
  createdAt: consumptionDate,
  walletId: 'shared-wallet',
  paidByMemberId: 'member-b',
  purchaseFor: 'both',
  splitType: 'custom',
  memberShares: const {'member-a': 21, 'member-b': 14},
  paymentMethod: 'pix',
  financialStatus: 'pending',
  isInstallment: installment,
  installmentGroupId: groupId,
  installmentNumber: installment ? 2 : null,
  installmentCount: installment ? 3 : null,
  category: 'Alimentação',
  subcategory: 'Mercado',
);

const consumptionSeventyThirty = [
  ItemConsumption(
    consumerId: 'member-a',
    percentage: 0.7,
    quantity: 1.4,
    source: ItemConsumptionSource.intelligence,
    confidence: 0.95,
  ),
  ItemConsumption(consumerId: 'member-b', percentage: 0.3, quantity: 0.6),
];
