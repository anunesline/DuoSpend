import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import '../../../home/presentation/widgets/orbit_home_primitives.dart';
import '../../../consumption/application/purchase_consumption_loader.dart';
import '../../../auth/data/repositories/user_repository.dart';
import '../../../home/data/repositories/wallet_repository.dart';
import '../../../consumption/presentation/pages/purchase_consumption_page.dart';
import '../../data/models/transaction_model.dart';
import '../../domain/models/payment_method.dart';
import '../../domain/purchase/models/purchase_model.dart';
import '../../domain/purchase/repositories/purchase_repository.dart';
import '../../domain/purchase/models/purchase_item_metadata_update.dart';
import 'transaction_detail_actions.dart';
import 'transaction_detail_page.dart';
import 'purchase_items_editor_page.dart';
import '../widgets/transaction_payment_sheet.dart';
import '../widgets/card_purchase_financial_summary.dart';
import '../../domain/services/transaction_maintenance_service.dart';

enum _TotalPeriod { month, threeMonths, sixMonths, year, all }

class PurchaseDetailPage extends StatefulWidget {
  const PurchaseDetailPage({
    super.key,
    required this.transaction,
    required this.data,
    required this.repository,
    this.recurrenceOccurrenceDate,
    this.saveEdits,
    this.maintenanceService,
    this.paymentResourcesLoader,
    this.paymentSubmit,
    this.currentUserId,
  });
  final TransactionModel transaction;
  final PurchaseConsumptionData data;
  final PurchaseRepository repository;
  final DateTime? recurrenceOccurrenceDate;
  final TransactionDetailSave? saveEdits;
  final TransactionMaintenanceService? maintenanceService;
  final TransactionPaymentResourcesLoader? paymentResourcesLoader;
  final TransactionPaymentSubmit? paymentSubmit;
  final String? currentUserId;
  @override
  State<PurchaseDetailPage> createState() => _PurchaseDetailPageState();
}

class _PurchaseDetailPageState extends State<PurchaseDetailPage>
    with TransactionDetailActions<PurchaseDetailPage> {
  String? get _currentUserId {
    final injectedUserId = widget.currentUserId;
    if (injectedUserId != null) return injectedUserId;
    if (Firebase.apps.isEmpty) return null;
    return FirebaseAuth.instance.currentUser?.uid;
  }
  int tab = 0;
  int consumptionRevision = 0;
  final TransactionDetailEditController _summaryEditController =
      TransactionDetailEditController();
  @override
  late TransactionModel actionTransaction = widget.transaction;
  late PurchaseConsumptionData currentData = widget.data;

  TransactionDetailContext get _currentDetailContext =>
      TransactionDetailContext(
        wallet: currentData.wallet,
        wallets: currentData.availableWallets,
        memberNames: {
          for (final member in currentData.members) member.userId: member,
        },
      );

  Future<TransactionDetailContext> _contextForTransaction(
    TransactionModel transaction,
  ) async {
    // The initial projection is already loaded by the caller. After a wallet
    // migration, however, it belongs to the old collection and must not be
    // reused to render or edit the newly persisted transaction.
    if (currentData.wallet?.id == transaction.walletId) {
      return _currentDetailContext;
    }
    return _loadCurrentContext(transaction);
  }

  Future<TransactionDetailContext> _loadCurrentContext(
    TransactionModel transaction,
  ) async {
    final userId = _currentUserId;
    if (userId == null || userId.trim().isEmpty) {
      throw StateError(
        'É necessário estar autenticado para abrir esta compra.',
      );
    }
    final loader = PurchaseConsumptionLoader(
      purchases: widget.repository,
      wallets: WalletRepository(),
      users: UserRepository(),
    );
    final refreshed = await loader.loadForDetail(
      transaction: transaction,
      currentUserId: userId,
    );
    if (mounted) setState(() => currentData = refreshed);
    return TransactionDetailContext(
      wallet: refreshed.wallet,
      wallets: refreshed.availableWallets,
      memberNames: {
        for (final member in refreshed.members) member.userId: member,
      },
    );
  }

  Future<void> _refreshCurrentData(TransactionModel transaction) async {
    try {
      await _loadCurrentContext(transaction);
    } catch (_) {
      // The transaction itself was already persisted. Keep the last known
      // purchase projection if its optional consumption context cannot refresh.
    }
  }

  Future<void> _editPurchaseItems() async {
    final result = await Navigator.of(context).push<PurchaseItemsEditorResult>(
      MaterialPageRoute(
        builder: (_) => PurchaseItemsEditorPage(
          purchase: currentData.purchase,
          onSave: (updates) => _persistItemMetadata(updates),
          members: currentData.members,
          currentUserId: _currentUserId,
          scopeId: currentData.scopeId,
        ),
      ),
    );
    if (result == PurchaseItemsEditorResult.openConsumption && mounted) {
      setState(() => tab = 1);
    }
  }

  Future<void> _persistItemMetadata(
    List<PurchaseItemMetadataUpdate> updates,
  ) async {
    final saved = await widget.repository.updateItemMetadata(
      original: currentData.purchase,
      transaction: actionTransaction,
      scopeId: currentData.scopeId,
      updates: updates,
    );
    if (!mounted) return;
    setState(() {
      currentData = PurchaseConsumptionData(
        purchase: saved,
        scopeId: currentData.scopeId,
        walletName: currentData.walletName,
        wallet: currentData.wallet,
        availableWallets: currentData.availableWallets,
        members: currentData.members,
      );
      consumptionRevision++;
    });
  }

  @override
  Widget build(BuildContext context) => Theme(
    data: Theme.of(context).copyWith(
      brightness: Brightness.dark,
      textTheme: Theme.of(context).textTheme.apply(
        bodyColor: OrbitHomeTokens.text,
        displayColor: OrbitHomeTokens.text,
      ),
      dividerColor: OrbitHomeTokens.border,
    ),
    child: Scaffold(
      backgroundColor: OrbitHomeTokens.background,
      appBar: AppBar(
        backgroundColor: OrbitHomeTokens.background,
        surfaceTintColor: Colors.transparent,
        foregroundColor: OrbitHomeTokens.purple,
        title: const Text(
          'Detalhes da compra',
          style: TextStyle(
            color: OrbitHomeTokens.text,
            fontSize: 21,
            fontWeight: FontWeight.w600,
          ),
        ),
        actions: [
          PopupMenuButton<String>(
            tooltip: 'Ações da transação',
            enabled: !processingTransaction,
            position: PopupMenuPosition.under,
            onSelected: (action) {
              deleteTransaction();
            },
            itemBuilder: (_) => const [
              PopupMenuItem(
                value: 'delete',
                child: ListTile(
                  leading: Icon(Icons.delete_outline),
                  title: Text('Excluir transação'),
                ),
              ),
            ],
          ),
        ],
      ),
      body: SafeArea(
        top: false,
        child: IndexedStack(
          index: tab,
          children: [
            TransactionDetailPage(
              transaction: actionTransaction,
              currentUserId: _currentUserId,
              contextLoader: _contextForTransaction,
              leading: _leading(),
              trailing: [
                const SizedBox(height: 12),
                OutlinedButton.icon(
                  key: const ValueKey('edit-purchase-items'),
                  onPressed: _editPurchaseItems,
                  icon: const Icon(Icons.edit_note_outlined),
                  label: const Text('Editar itens da compra'),
                ),
                const SizedBox(height: 12),
                _PurchaseItems(purchase: currentData.purchase),
              ],
              embedded: true,
              showIdentityHeader: false,
              showEditActions: false,
              contentKey: const ValueKey('purchase-summary-scroll'),
              editController: _summaryEditController,
              recurrenceOccurrenceDate: widget.recurrenceOccurrenceDate,
              saveEdits: widget.saveEdits,
              maintenanceService: widget.maintenanceService,
              paymentResourcesLoader: widget.paymentResourcesLoader,
              paymentSubmit: widget.paymentSubmit,
              onTransactionChanged: (updated) {
                setState(() => actionTransaction = updated);
                _refreshCurrentData(updated);
              },
            ),
            PurchaseConsumptionPage(
              data: currentData,
              repository: widget.repository,
              embedded: true,
              leading: _leading(),
              onSaved: (saved) => setState(() {
                currentData = PurchaseConsumptionData(
                  purchase: saved,
                  scopeId: currentData.scopeId,
                  walletName: currentData.walletName,
                  wallet: currentData.wallet,
                  availableWallets: currentData.availableWallets,
                  members: currentData.members,
                );
                consumptionRevision++;
              }),
            ),
            _TotalView(
              repository: widget.repository,
              data: currentData,
              leading: _leading(dashboard: true),
              revision: consumptionRevision,
            ),
          ],
        ),
      ),
    ),
  );

  List<Widget> _leading({bool dashboard = false}) => [
    if (!dashboard) ...[
      _Header(
        transaction: actionTransaction,
        data: currentData,
        onDescriptionTap: _summaryEditController.editDescription,
      ),
      const SizedBox(height: 12),
    ],
    _tabs(),
    const SizedBox(height: 12),
  ];

  Widget _tabs() => OrbitHomeSurface(
    radius: 28,
    padding: const EdgeInsets.all(3),
    child: Row(
      children: [
        for (final entry in const [
          (Icons.receipt_long_outlined, 'Resumo'),
          (Icons.shopping_bag_outlined, 'Consumo por item'),
          (Icons.bar_chart_rounded, 'Visão total'),
        ].indexed)
          Expanded(
            flex: entry.$1 == 1 ? 15 : 11,
            child: Semantics(
              selected: tab == entry.$1,
              child: TextButton(
                onPressed: () => setState(() => tab = entry.$1),
                style: TextButton.styleFrom(
                  backgroundColor: tab == entry.$1
                      ? OrbitHomeTokens.purple.withValues(alpha: .19)
                      : Colors.transparent,
                  foregroundColor: tab == entry.$1
                      ? OrbitHomeTokens.text
                      : OrbitHomeTokens.muted,
                  minimumSize: const Size(0, 44),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 4,
                    vertical: 8,
                  ),
                ),
                child: Flex(
                  direction: MediaQuery.textScalerOf(context).scale(12) > 13
                      ? Axis.vertical
                      : Axis.horizontal,
                  mainAxisAlignment: MainAxisAlignment.center,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(entry.$2.$1, size: 17),
                    const SizedBox(height: 3, width: 4),
                    Flexible(
                      child: Text(
                        entry.$2.$2,
                        textAlign: TextAlign.center,
                        style: const TextStyle(fontSize: 12),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
      ],
    ),
  );
}

class _Header extends StatelessWidget {
  const _Header({
    required this.transaction,
    required this.data,
    this.onDescriptionTap,
  });
  final TransactionModel transaction;
  final PurchaseConsumptionData data;
  final VoidCallback? onDescriptionTap;
  @override
  Widget build(BuildContext context) {
    final purchase = data.purchase;
    final plannedOrActualPayer = transaction.isFinanciallySettled
        ? transaction.paidByMemberId
        : transaction.plannedPayerMemberId;
    final payer = data.members
        .where((member) => member.userId == plannedOrActualPayer)
        .firstOrNull;
    final author = data.members
        .where((member) => member.userId == transaction.createdByUserId)
        .firstOrNull;
    return OrbitHomeSurface(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              const OrbitHomeIcon(
                icon: Icons.shopping_cart_outlined,
                color: OrbitHomeTokens.purple,
                size: 46,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    InkWell(
                      onTap: onDescriptionTap,
                      borderRadius: BorderRadius.circular(8),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(vertical: 2),
                        child: Row(
                          children: [
                            Expanded(
                              child: Text(
                                transaction.description,
                                style: const TextStyle(
                                  fontSize: 18,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                            if (onDescriptionTap != null)
                              const Icon(
                                Icons.edit_outlined,
                                size: 17,
                                color: OrbitHomeTokens.muted,
                              ),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      orbitMoney(purchase.total),
                      style: const TextStyle(
                        color: OrbitHomeTokens.muted,
                        fontSize: 13,
                      ),
                    ),
                    if (purchase.merchantName.trim().isNotEmpty)
                      Text(
                        purchase.merchantName,
                        style: const TextStyle(
                          color: OrbitHomeTokens.muted,
                          fontSize: 12,
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),
          Wrap(
            spacing: 14,
            runSpacing: 10,
            children: [
              _headerFact(
                transaction.isFinanciallySettled
                    ? Icons.check_circle_outline_rounded
                    : Icons.schedule_rounded,
                'Situação',
                transaction.financialStatusLabel,
              ),
              _headerFact(
                Icons.person_outline_rounded,
                transaction.isFinanciallySettled
                    ? 'Quem pagou'
                    : 'Responsável previsto',
                payer?.displayName ??
                    (transaction.isFinanciallySettled
                        ? 'Não informado'
                        : 'Não definido'),
              ),
              _headerFact(
                Icons.calendar_today_outlined,
                'Competência',
                DateFormat('dd/MM/yy').format(transaction.date),
              ),
              _headerFact(
                Icons.access_time_rounded,
                'Incluída em',
                DateFormat(
                  'dd/MM/yy HH:mm',
                ).format(transaction.createdAt.toLocal()),
              ),
              if (author != null)
                _headerFact(
                  Icons.edit_note_rounded,
                  'Cadastrada por',
                  author.displayName,
                ),
            ],
          ),
          CardPurchaseFinancialSummary(
            transaction: transaction,
            memberNames: {
              for (final member in data.members)
                member.userId: member.displayName,
            },
          ),
          if (transaction.hasFinancialSplit) ...[
            const SizedBox(height: 12),
            const Divider(height: 1),
            const SizedBox(height: 10),
            const Text(
              'Divisão financeira',
              style: TextStyle(color: OrbitHomeTokens.muted, fontSize: 11),
            ),
            const SizedBox(height: 4),
            Wrap(
              spacing: 16,
              runSpacing: 4,
              children: [
                for (final member in data.members)
                  if (transaction.memberShares.containsKey(member.userId))
                    Text(
                      '${member.displayName} · ${orbitMoney(transaction.memberShares[member.userId]!)}',
                      style: const TextStyle(fontSize: 12),
                    ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  Widget _headerFact(
    IconData icon,
    String label,
    String value, {
    Key? key,
    VoidCallback? onTap,
  }) => SizedBox(
    width: 132,
    child: Material(
      color: Colors.transparent,
      child: InkWell(
        key: key,
        onTap: onTap,
        borderRadius: BorderRadius.circular(8),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 2),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(icon, size: 18, color: OrbitHomeTokens.purple),
              const SizedBox(width: 7),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      label,
                      style: const TextStyle(
                        color: OrbitHomeTokens.muted,
                        fontSize: 11,
                      ),
                    ),
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            value,
                            style: const TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ),
                        if (onTap != null)
                          const Icon(
                            Icons.edit_outlined,
                            size: 14,
                            color: OrbitHomeTokens.muted,
                          ),
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}

// Kept as the compact summary primitive used by older golden fixtures.
// ignore: unused_element
class _Summary extends StatelessWidget {
  const _Summary({
    required this.transaction,
    required this.purchase,
    required this.leading,
  });
  final List<Widget> leading;
  final TransactionModel transaction;
  final PurchaseModel purchase;
  @override
  Widget build(BuildContext context) => ListView(
    key: const ValueKey('purchase-summary-scroll'),
    padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
    children: [
      ...leading,
      _Section(
        title: 'Resumo financeiro',
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              orbitMoney(transaction.value),
              style: const TextStyle(fontSize: 28, fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 6),
            Row(
              children: [
                const Icon(
                  Icons.receipt_long_outlined,
                  size: 16,
                  color: OrbitHomeTokens.purple,
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    transaction.financialStatusLabel,
                    style: const TextStyle(color: OrbitHomeTokens.purple),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 16),
            if (transaction.category.trim().isNotEmpty)
              _fact(Icons.category_outlined, 'Categoria', transaction.category),
            if (PaymentMethod.fromValue(transaction.paymentMethod)
                case final method?)
              _fact(Icons.payments_outlined, 'Pagamento', method.label),
            _fact(
              Icons.calendar_today_outlined,
              'Data',
              DateFormat('dd/MM/yyyy').format(purchase.purchaseDate),
            ),
            const Divider(height: 24),
            _amount('Subtotal dos itens', purchase.subtotal),
            _amount('Desconto da compra', purchase.discount),
            _amount('Total da compra', purchase.total, emphasis: true),
          ],
        ),
      ),
      const SizedBox(height: 12),
      _Section(
        title: 'Itens da compra (${purchase.items.length})',
        child: Column(
          children: [
            for (final entry in purchase.items.indexed) ...[
              if (entry.$1 > 0) const Divider(height: 20),
              Row(
                children: [
                  const OrbitHomeIcon(
                    icon: Icons.shopping_bag_outlined,
                    color: OrbitHomeTokens.purple,
                    size: 38,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          entry.$2.name.isEmpty
                              ? 'Item sem nome registrado'
                              : entry.$2.name,
                          style: const TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          '${NumberFormat('0.######', 'pt_BR').format(entry.$2.quantity)} ${entry.$2.unit}',
                          style: const TextStyle(
                            color: OrbitHomeTokens.muted,
                            fontSize: 12,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    orbitMoney(entry.$2.totalPrice),
                    style: const TextStyle(fontSize: 13),
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
    ],
  );
  Widget _fact(IconData icon, String label, String value) => Padding(
    padding: const EdgeInsets.only(bottom: 10),
    child: Row(
      children: [
        Icon(icon, size: 18, color: OrbitHomeTokens.muted),
        const SizedBox(width: 8),
        Text(
          label,
          style: const TextStyle(color: OrbitHomeTokens.muted, fontSize: 12),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Text(
            value,
            textAlign: TextAlign.end,
            style: const TextStyle(fontSize: 13),
          ),
        ),
      ],
    ),
  );
  Widget _amount(String label, double value, {bool emphasis = false}) =>
      Padding(
        padding: const EdgeInsets.symmetric(vertical: 5),
        child: Row(
          children: [
            Expanded(
              child: Text(
                label,
                style: TextStyle(
                  color: emphasis
                      ? OrbitHomeTokens.text
                      : OrbitHomeTokens.muted,
                  fontSize: 13,
                ),
              ),
            ),
            Text(
              orbitMoney(value),
              style: TextStyle(
                fontSize: emphasis ? 18 : 14,
                fontWeight: emphasis ? FontWeight.w600 : FontWeight.normal,
              ),
            ),
          ],
        ),
      );
}

class _Section extends StatelessWidget {
  const _Section({required this.title, required this.child});
  final String title;
  final Widget child;
  @override
  Widget build(BuildContext context) => OrbitHomeSurface(
    padding: const EdgeInsets.all(16),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          title,
          style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
        ),
        const SizedBox(height: 16),
        child,
      ],
    ),
  );
}

class _PurchaseItems extends StatelessWidget {
  const _PurchaseItems({required this.purchase});

  final PurchaseModel purchase;

  @override
  Widget build(BuildContext context) => _Section(
    title: 'Itens da compra (${purchase.items.length})',
    child: Column(
      children: [
        if (purchase.items.isEmpty)
          const Text(
            'Nenhum item detalhado nesta transação.',
            style: TextStyle(color: OrbitHomeTokens.muted),
          ),
        for (final entry in purchase.items.indexed) ...[
          if (entry.$1 > 0) const Divider(height: 20),
          Row(
            children: [
              const OrbitHomeIcon(
                icon: Icons.shopping_bag_outlined,
                color: OrbitHomeTokens.purple,
                size: 38,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      entry.$2.name.isEmpty
                          ? 'Item sem nome registrado'
                          : entry.$2.name,
                      style: const TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      '${NumberFormat('0.######', 'pt_BR').format(entry.$2.quantity)} ${entry.$2.unit}',
                      style: const TextStyle(
                        color: OrbitHomeTokens.muted,
                        fontSize: 12,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Text(orbitMoney(entry.$2.totalPrice)),
            ],
          ),
        ],
      ],
    ),
  );
}

class _TotalView extends StatefulWidget {
  const _TotalView({
    required this.repository,
    required this.data,
    required this.leading,
    required this.revision,
  });
  final List<Widget> leading;
  final int revision;
  final PurchaseRepository repository;
  final PurchaseConsumptionData data;
  @override
  State<_TotalView> createState() => _TotalViewState();
}

class _TotalViewState extends State<_TotalView> {
  late Future<List<PurchaseModel>> allPurchases;
  _TotalPeriod period = _TotalPeriod.all;
  @override
  void initState() {
    super.initState();
    allPurchases = _loadHistory();
  }

  @override
  void didUpdateWidget(covariant _TotalView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.revision != widget.revision) allPurchases = _loadHistory();
  }

  Future<List<PurchaseModel>> _loadHistory() async {
    final history = await widget.repository.getPurchasesByScope(
      scopeId: widget.data.scopeId,
    );
    final current = widget.data.purchase;
    if (history.any((p) => p.id == current.id)) return history;
    // The detail resolver also supports a legacy owner. Revalidate that exact
    // purchase through the same authorized repository; never append a draft.
    final persisted = await widget.repository.getPurchaseByContext(
      purchaseId: current.id,
      walletId: current.walletId,
      scopeId: widget.data.scopeId,
    );
    if (persisted == null ||
        persisted.id != current.id ||
        persisted.walletId != current.walletId ||
        persisted.scopeId != widget.data.scopeId) {
      return history;
    }
    return [...history, persisted];
  }

  DateTime? _start(DateTime now) => switch (period) {
    _TotalPeriod.month => DateTime(now.year, now.month),
    _TotalPeriod.threeMonths => DateTime(now.year, now.month - 2),
    _TotalPeriod.sixMonths => DateTime(now.year, now.month - 5),
    _TotalPeriod.year => DateTime(now.year),
    _TotalPeriod.all => null,
  };

  @override
  Widget build(BuildContext context) => FutureBuilder<List<PurchaseModel>>(
    future: allPurchases,
    builder: (context, snap) {
      if (snap.hasError) {
        return ListView(
          padding: const EdgeInsets.all(16),
          children: [
            ...widget.leading,
            const _Empty(
              icon: Icons.cloud_off_outlined,
              title: 'Não foi possível carregar o consumo',
              detail:
                  'Tente novamente para consultar o histórico desta compra.',
            ),
            TextButton(
              onPressed: () => setState(() => allPurchases = _loadHistory()),
              child: const Text('Tentar novamente'),
            ),
          ],
        );
      }
      if (!snap.hasData) {
        return ListView(
          padding: const EdgeInsets.all(16),
          children: [
            ...widget.leading,
            const Center(child: CircularProgressIndicator()),
          ],
        );
      }
      final start = _start(DateTime.now());
      final purchases =
          snap.data!
              .where((p) => start == null || !p.purchaseDate.isBefore(start))
              .toList()
            ..sort((a, b) => a.purchaseDate.compareTo(b.purchaseDate));
      final totals = <String, double>{};
      final categories = <String, double>{};
      final evolution = <String, double>{};
      var total = 0.0;
      for (final purchase in purchases) {
        final bucket = DateFormat('MM/yyyy').format(purchase.purchaseDate);
        for (final item in purchase.items) {
          if (item.consumptions.isEmpty) continue;
          total += item.totalPrice;
          final category = item.financialCategory.trim().isNotEmpty
              ? item.financialCategory.trim()
              : item.productCategoryName.trim().isNotEmpty
              ? item.productCategoryName.trim()
              : 'Sem categoria';
          categories[category] = (categories[category] ?? 0) + item.totalPrice;
          evolution[bucket] = (evolution[bucket] ?? 0) + item.totalPrice;
          for (final c in item.consumptions) {
            totals[c.consumerId] =
                (totals[c.consumerId] ?? 0) +
                item.totalPrice * (c.percentage ?? 0);
          }
        }
      }

      final sortedCategories = categories.entries.toList()
        ..sort((a, b) => b.value.compareTo(a.value));
      return ListView(
        key: const ValueKey('purchase-total-scroll'),
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
        children: [
          ...widget.leading,
          const Text(
            'Visão total do consumo',
            style: TextStyle(fontSize: 20, fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: 12),
          OrbitHomeSurface(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: Row(
              children: [
                const Icon(
                  Icons.calendar_month_outlined,
                  color: OrbitHomeTokens.purple,
                  size: 20,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: DropdownButtonHideUnderline(
                    child: DropdownButton<_TotalPeriod>(
                      value: period,
                      isExpanded: true,
                      dropdownColor: OrbitHomeTokens.surface,
                      style: Theme.of(context).textTheme.bodyMedium!.copyWith(
                        color: OrbitHomeTokens.text,
                        fontSize: 13,
                      ),
                      items: const [
                        DropdownMenuItem(
                          value: _TotalPeriod.month,
                          child: Text('Mês atual'),
                        ),
                        DropdownMenuItem(
                          value: _TotalPeriod.threeMonths,
                          child: Text('Últimos 3 meses'),
                        ),
                        DropdownMenuItem(
                          value: _TotalPeriod.sixMonths,
                          child: Text('Últimos 6 meses'),
                        ),
                        DropdownMenuItem(
                          value: _TotalPeriod.year,
                          child: Text('Este ano'),
                        ),
                        DropdownMenuItem(
                          value: _TotalPeriod.all,
                          child: Text('Todo o período'),
                        ),
                      ],
                      onChanged: (value) {
                        if (value != null) setState(() => period = value);
                      },
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 10),
          Text(
            'Histórico comprovado: ${purchases.length} compras',
            style: const TextStyle(color: OrbitHomeTokens.muted, fontSize: 12),
          ),
          const SizedBox(height: 12),
          LayoutBuilder(
            builder: (context, constraints) {
              final columns = MediaQuery.textScalerOf(context).scale(14) > 19
                  ? 1
                  : widget.data.members.length + 1;
              final width =
                  (constraints.maxWidth - (columns - 1) * 8) / columns;
              return Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  SizedBox(
                    width: width,
                    child: _metric(
                      'Total atribuído',
                      total,
                      total,
                      OrbitHomeTokens.text,
                    ),
                  ),
                  for (final member in widget.data.members.indexed)
                    SizedBox(
                      width: width,
                      child: _metric(
                        member.$2.displayName,
                        totals[member.$2.userId] ?? 0,
                        total,
                        member.$1 == 0
                            ? OrbitHomeTokens.purple
                            : OrbitHomeTokens.cyan,
                      ),
                    ),
                ],
              );
            },
          ),
          const SizedBox(height: 12),
          if (purchases.isEmpty) ...[
            const _Empty(
              key: ValueKey('purchase-total-empty'),
              icon: Icons.shopping_bag_outlined,
              title: 'Nenhuma compra neste período',
              detail:
                  'Não há compras comprovadas neste contexto e período. Experimente outro período.',
            ),
          ] else if (evolution.isEmpty) ...[
            const _Empty(
              key: ValueKey('purchase-total-unassigned'),
              icon: Icons.people_outline,
              title: 'Consumo ainda não definido',
              detail:
                  'As compras estão no histórico. Atribua o consumo dos itens e salve para acompanhar a evolução e as categorias.',
            ),
          ] else ...[
            _Section(
              title: 'Evolução do consumo',
              child: _Evolution(values: evolution),
            ),
            const SizedBox(height: 12),
            _Section(
              title: 'Categorias mais consumidas',
              child: Column(
                children: [
                  for (final entry in sortedCategories)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 16),
                      child: Row(
                        children: [
                          const OrbitHomeIcon(
                            icon: Icons.category_outlined,
                            color: OrbitHomeTokens.purple,
                            size: 34,
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                Row(
                                  children: [
                                    Expanded(
                                      child: Text(
                                        entry.key,
                                        style: const TextStyle(fontSize: 13),
                                      ),
                                    ),
                                    const SizedBox(width: 8),
                                    Text(
                                      orbitMoney(entry.value),
                                      style: const TextStyle(fontSize: 12),
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 8),
                                OrbitHomeProgress(
                                  value: total > 0 ? entry.value / total : 0,
                                  colors: const [
                                    OrbitHomeTokens.purple,
                                    OrbitHomeTokens.cyan,
                                  ],
                                ),
                                const SizedBox(height: 4),
                                Text(
                                  '${total > 0 ? (entry.value / total * 100).toStringAsFixed(0) : 0}% do total atribuído',
                                  textAlign: TextAlign.end,
                                  style: const TextStyle(
                                    color: OrbitHomeTokens.muted,
                                    fontSize: 11,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                ],
              ),
            ),
          ],
          const SizedBox(height: 12),
          OrbitHomeSurface(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Tooltip(
                  message: widget.data.members.length > 1
                      ? 'Consumo não altera quem pagou nem a divisão financeira.'
                      : 'Consumo atribuído aos itens é independente do pagamento.',
                  child: const Icon(
                    Icons.info_outline,
                    color: OrbitHomeTokens.muted,
                    size: 18,
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    widget.data.members.length > 1
                        ? 'Ambos já está distribuído nos valores de cada pessoa. É uma sobreposição informativa, nunca uma terceira parcela. Consumo não altera quem pagou nem a divisão financeira.'
                        : 'Os valores representam seu consumo atribuído aos itens, independentemente do pagamento.',
                    style: const TextStyle(
                      color: OrbitHomeTokens.muted,
                      fontSize: 12,
                      height: 1.4,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      );
    },
  );
  Widget _metric(String label, double value, double total, Color color) =>
      Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: color.withValues(alpha: .06),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: color.withValues(alpha: .35)),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            ConstrainedBox(
              constraints: BoxConstraints(
                minHeight: MediaQuery.textScalerOf(context).scale(32),
              ),
              child: Text(label, style: TextStyle(fontSize: 12, color: color)),
            ),
            const SizedBox(height: 8),
            Text(
              orbitMoney(value),
              style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 4),
            Text(
              '${total > 0 ? (value / total * 100).toStringAsFixed(0) : 0}%',
              style: const TextStyle(
                color: OrbitHomeTokens.muted,
                fontSize: 12,
              ),
            ),
          ],
        ),
      );
}

class _Empty extends StatelessWidget {
  const _Empty({
    super.key,
    required this.icon,
    required this.title,
    required this.detail,
  });
  final IconData icon;
  final String title;
  final String detail;
  @override
  Widget build(BuildContext context) => OrbitHomeSurface(
    padding: const EdgeInsets.all(24),
    child: Column(
      children: [
        OrbitHomeIcon(icon: icon, color: OrbitHomeTokens.purple, size: 52),
        const SizedBox(height: 16),
        Text(
          title,
          textAlign: TextAlign.center,
          style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w600),
        ),
        const SizedBox(height: 8),
        Text(
          detail,
          textAlign: TextAlign.center,
          style: const TextStyle(
            color: OrbitHomeTokens.muted,
            fontSize: 13,
            height: 1.5,
          ),
        ),
      ],
    ),
  );
}

/// Plot the existing monthly totals; no interpolated purchases or fake points.
class _Evolution extends StatelessWidget {
  const _Evolution({required this.values});
  final Map<String, double> values;
  @override
  Widget build(BuildContext context) {
    final entries = values.entries.toList();
    final maximum = values.values.fold<double>(0, (a, b) => a > b ? a : b);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Text(
          'Valor atribuído por mês',
          style: TextStyle(color: OrbitHomeTokens.muted, fontSize: 12),
        ),
        const SizedBox(height: 16),
        if (entries.length > 1) ...[
          Semantics(
            label: entries
                .map((e) => '${e.key}: ${orbitMoney(e.value)}')
                .join('; '),
            child: SizedBox(
              height: 130,
              child: CustomPaint(
                painter: _EvolutionPainter(values.values.toList(), maximum),
              ),
            ),
          ),
          const SizedBox(height: 12),
        ],
        for (final entry in entries)
          Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: Column(
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text(
                      entry.key,
                      style: const TextStyle(
                        color: OrbitHomeTokens.muted,
                        fontSize: 12,
                      ),
                    ),
                    Text(
                      orbitMoney(entry.value),
                      style: const TextStyle(fontSize: 12),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                OrbitHomeProgress(
                  value: maximum > 0 ? entry.value / maximum : 0,
                  colors: const [OrbitHomeTokens.purple, OrbitHomeTokens.cyan],
                ),
              ],
            ),
          ),
      ],
    );
  }
}

class _EvolutionPainter extends CustomPainter {
  const _EvolutionPainter(this.values, this.maximum);
  final List<double> values;
  final double maximum;
  @override
  void paint(Canvas canvas, Size size) {
    final grid = Paint()
      ..color = OrbitHomeTokens.border.withValues(alpha: .6)
      ..strokeWidth = 1;
    for (var i = 0; i < 4; i++) {
      final y = 5 + (size.height - 10) * i / 3;
      canvas.drawLine(Offset(5, y), Offset(size.width - 5, y), grid);
    }
    final line = Paint()
      ..color = OrbitHomeTokens.purple
      ..strokeWidth = 2
      ..style = PaintingStyle.stroke;
    final points = [
      for (var i = 0; i < values.length; i++)
        Offset(
          5 + (size.width - 10) * i / (values.length - 1),
          size.height -
              5 -
              (maximum > 0 ? values[i] / maximum : 0) * (size.height - 10),
        ),
    ];
    final path = Path()..moveTo(points.first.dx, points.first.dy);
    for (final point in points.skip(1)) {
      path.lineTo(point.dx, point.dy);
    }
    canvas.drawPath(path, line);
    for (final point in points) {
      canvas.drawCircle(point, 4, Paint()..color = OrbitHomeTokens.purple);
    }
  }

  @override
  bool shouldRepaint(_EvolutionPainter oldDelegate) =>
      oldDelegate.values != values || oldDelegate.maximum != maximum;
}
