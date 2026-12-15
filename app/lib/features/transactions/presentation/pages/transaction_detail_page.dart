import 'package:flutter/material.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';

import '../../../../core/design_system/duo_card.dart';
import '../../../../core/design_system/duo_colors.dart';
import '../../../../core/theme/app_spacing.dart';
import '../../data/models/transaction_model.dart';
import '../../../home/data/models/wallet_model.dart';
import 'transaction_detail_actions.dart';
export 'transaction_detail_actions.dart' show TransactionDetailResult;
import '../transaction_timestamp_presentation.dart';
import '../../../auth/data/repositories/user_repository.dart';
import '../../../home/data/repositories/wallet_repository.dart';
import '../../../home/presentation/widgets/orbit_home_primitives.dart';
import '../../../consumption/application/purchase_consumption_loader.dart';
import '../../../finances/domain/services/custom_category_taxonomy.dart';
import '../../../finances/presentation/widgets/custom_category_dialog.dart';
import 'purchase_detail_page.dart';
import '../../data/repositories/firebase_purchase_repository.dart';
import '../../../home/data/models/credit_card_model.dart';
import '../../../../shared/knowledge/taxonomy/duo_taxonomy.dart';
import '../../../../shared/knowledge/taxonomy/taxonomy_item.dart';
import '../../domain/financial_split/financial_split_rules.dart';
import '../../domain/services/transaction_maintenance_service.dart';
import '../widgets/transaction_payment_sheet.dart';

typedef TransactionDetailContextLoader =
    Future<TransactionDetailContext> Function(TransactionModel transaction);
typedef TransactionDetailSave =
    Future<TransactionModel> Function(
      TransactionModel original,
      TransactionDetailEditDraft draft,
    );

class TransactionDetailEditController {
  VoidCallback? _beginEdit;
  VoidCallback? _editDescription;
  VoidCallback? _editPlannedPayer;

  void beginEdit() => _beginEdit?.call();

  void editDescription() => _editDescription?.call();

  /// Changes only the expected payer of a pending shared transaction. This is
  /// intentionally separate from payment, which selects a source and settles
  /// the financial operation.
  void editPlannedPayer() => _editPlannedPayer?.call();
}

class TransactionDetailContext {
  const TransactionDetailContext({
    required this.wallet,
    required this.wallets,
    this.cards = const [],
    this.memberNames = const {},
  });

  final WalletModel? wallet;
  final List<WalletModel> wallets;
  final List<CreditCardModel> cards;
  final Map<String, UserProfileSummary> memberNames;
}

class TransactionDetailEditDraft {
  const TransactionDetailEditDraft({
    required this.description,
    required this.value,
    required this.category,
    required this.subcategory,
    required this.notes,
    required this.dueDate,
    required this.walletId,
    required this.payerMemberId,
    this.financialReason,
    this.invoiceMemberSharesCents,
  });

  final String description;
  final double value;
  final String category;
  final String subcategory;
  final String notes;
  final DateTime? dueDate;
  final String walletId;
  final String? payerMemberId;
  final String? financialReason;
  final Map<String, int>? invoiceMemberSharesCents;
}

class TransactionDetailPage extends StatefulWidget {
  final TransactionModel transaction;
  final DateTime? recurrenceOccurrenceDate;
  final TransactionDetailContextLoader? contextLoader;
  final TransactionDetailSave? saveEdits;
  final TransactionMaintenanceService? maintenanceService;
  final TransactionPaymentResourcesLoader? paymentResourcesLoader;
  final TransactionPaymentSubmit? paymentSubmit;
  final bool embedded;
  final List<Widget> leading;
  final List<Widget> trailing;
  final ValueChanged<TransactionModel>? onTransactionChanged;
  final Key? contentKey;
  final TransactionDetailEditController? editController;
  final String? currentUserId;
  final ValueChanged<bool>? onEditingChanged;
  final bool shrinkWrap;
  final bool showIdentityHeader;
  final bool showEditActions;
  final ScrollPhysics? physics;

  const TransactionDetailPage({
    super.key,
    required this.transaction,
    this.recurrenceOccurrenceDate,
    this.contextLoader,
    this.saveEdits,
    this.maintenanceService,
    this.paymentResourcesLoader,
    this.paymentSubmit,
    this.embedded = false,
    this.leading = const [],
    this.trailing = const [],
    this.onTransactionChanged,
    this.contentKey,
    this.editController,
    this.currentUserId,
    this.onEditingChanged,
    this.shrinkWrap = false,
    this.showIdentityHeader = true,
    this.showEditActions = true,
    this.physics,
  });

  @override
  State<TransactionDetailPage> createState() => _TransactionDetailPageState();
}

class _TransactionDetailPageState extends State<TransactionDetailPage>
    with TransactionDetailActions<TransactionDetailPage> {
  String? get _currentUserId {
    final injectedUserId = widget.currentUserId;
    if (injectedUserId != null) return injectedUserId;
    if (Firebase.apps.isEmpty) return null;
    return FirebaseAuth.instance.currentUser?.uid;
  }
  late TransactionModel _transaction;
  WalletModel? _transactionWallet;
  List<WalletModel> _availableSourceWallets = const [];
  Map<String, UserProfileSummary> _memberNames = const {};
  bool _loadingAssignment = true;
  bool _pendingEditRequest = false;
  String? _assignmentError;
  List<TaxonomyItem> _availableCategories = DuoTaxonomy.items;
  bool _editing = false;
  bool _saving = false;
  bool _dirty = false;
  late final TextEditingController _descriptionController;
  late final TextEditingController _valueController;
  late final TextEditingController _subcategoryController;
  late final TextEditingController _notesController;
  String? _editCategory;
  String? _editWalletId;
  String _editContext = 'Eu';
  String? _editPayerId;
  DateTime? _editDueDate;
  @override
  TransactionModel get actionTransaction => _transaction;
  @override
  set actionTransaction(TransactionModel value) => _transaction = value;
  @override
  DateTime? get recurrenceOccurrenceDate => widget.recurrenceOccurrenceDate;
  @override
  TransactionMaintenanceService? get injectedMaintenanceService =>
      widget.maintenanceService;

  @override
  void initState() {
    super.initState();
    _transaction = widget.transaction;
    _descriptionController = TextEditingController();
    _valueController = TextEditingController();
    _subcategoryController = TextEditingController();
    _notesController = TextEditingController();
    for (final controller in [
      _descriptionController,
      _valueController,
      _subcategoryController,
      _notesController,
    ]) {
      controller.addListener(_markDirty);
    }
    widget.editController?._beginEdit = _beginInlineEdit;
    widget.editController?._editDescription = _editDescription;
    widget.editController?._editPlannedPayer = _editPlannedPayer;
    _loadAssignmentContext();
  }

  @override
  void dispose() {
    if (widget.editController?._beginEdit == _beginInlineEdit) {
      widget.editController?._beginEdit = null;
    }
    if (widget.editController?._editDescription == _editDescription) {
      widget.editController?._editDescription = null;
    }
    if (widget.editController?._editPlannedPayer == _editPlannedPayer) {
      widget.editController?._editPlannedPayer = null;
    }
    _descriptionController.dispose();
    _valueController.dispose();
    _subcategoryController.dispose();
    _notesController.dispose();
    super.dispose();
  }

  void _markDirty() {
    if (_editing && !_dirty && mounted) setState(() => _dirty = true);
  }

  Future<void> _loadAssignmentContext() async {
    try {
      if (widget.contextLoader != null) {
        final loaded = await widget.contextLoader!(_transaction);
        if (!mounted) return;
        setState(() {
          _transactionWallet = loaded.wallet;
          _availableSourceWallets = loaded.wallets;
          _memberNames = loaded.memberNames;
          _assignmentError = null;
          _loadingAssignment = false;
        });
        _loadCustomCategories(loaded.wallet);
        _startPendingEdit();
        return;
      }
      final repository = WalletRepository();
      final wallet = await repository.getWalletById(_transaction.walletId);
      final wallets = await repository.getAllUserWallets();
      final identityIds = <String>{
        ...?wallet?.memberIds,
        if ((_transaction.createdByUserId ?? '').trim().isNotEmpty)
          _transaction.createdByUserId!.trim(),
        if ((_transaction.plannedPayerMemberId ?? '').trim().isNotEmpty)
          _transaction.plannedPayerMemberId!.trim(),
        if ((_transaction.paidByMemberId ?? '').trim().isNotEmpty)
          _transaction.paidByMemberId!.trim(),
      };
      final memberNames = wallet == null
          ? await UserRepository().getUserProfileSummaries(identityIds)
          : await UserRepository().getWalletProfileSummaries(wallet, identityIds);
      if (!mounted) return;
      setState(() {
        _transactionWallet = wallet;
        _availableSourceWallets = wallets
            .where((item) => item.hasMember(_currentUserId ?? ''))
            .toList(growable: false);
        _memberNames = memberNames;
        _assignmentError = null;
        _loadingAssignment = false;
      });
      _loadCustomCategories(wallet);
      _startPendingEdit();
    } catch (error) {
      if (mounted) {
        setState(() {
          _loadingAssignment = false;
          _assignmentError = error
              .toString()
              .replaceFirst('Bad state: ', '')
              .replaceFirst('StateError: ', '');
        });
      }
    }
  }

  Future<void> _loadCustomCategories(WalletModel? wallet) async {
    final userId = _currentUserId;
    if (userId == null || userId.isEmpty) return;
    final scopeId = wallet?.isShared == true
        ? 'wallet:${wallet!.id}'
        : 'user:$userId';
    try {
      final categories = await CustomCategoryTaxonomy.load(scopeId: scopeId);
      if (mounted) setState(() => _availableCategories = categories);
    } catch (_) {}
  }

  List<String> get _categoryNames => {
    _transaction.category,
    ..._availableCategories.map((item) => item.name),
  }.toList();

  void _startPendingEdit() {
    if (!_pendingEditRequest || !mounted) return;
    _pendingEditRequest = false;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _beginInlineEdit();
    });
  }

  void _beginInlineEdit() {
    if (_loadingAssignment) {
      _pendingEditRequest = true;
      return;
    }
    if (_transactionWallet == null || _availableSourceWallets.isEmpty) {
      _showMessage(
        _assignmentError ??
            'Não foi possível validar sua permissão para editar esta transação.',
      );
      return;
    }
    _descriptionController.text = _transaction.description;
    _valueController.text = _transaction.value
        .toStringAsFixed(2)
        .replaceAll('.', ',');
    _subcategoryController.text = _transaction.subcategory;
    _notesController.text = _transaction.notes ?? '';
    _editCategory = _transaction.category;
    _editWalletId = _transaction.walletId;
    _editContext = _transactionWallet?.isShared == true ? 'Nós' : 'Eu';
    _editPayerId = _transaction.isFinanciallySettled
        ? _transaction.paidByMemberId
        : _transaction.plannedPayerMemberId;
    _editDueDate = _transaction.dueDate;
    setState(() {
      _editing = true;
      _dirty = false;
    });
    widget.onEditingChanged?.call(true);
  }

  void _cancelInlineEdit() {
    setState(() {
      _editing = false;
      _dirty = false;
    });
    widget.onEditingChanged?.call(false);
  }

  Future<bool> _confirmDiscard() async {
    if (!_editing || !_dirty) return true;
    return await showDialog<bool>(
          context: context,
          builder: (dialogContext) => AlertDialog(
            title: const Text('Descartar alterações?'),
            content: const Text(
              'As alterações feitas nesta transação ainda não foram salvas.',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialogContext, false),
                child: const Text('Continuar editando'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(dialogContext, true),
                child: const Text('Descartar'),
              ),
            ],
          ),
        ) ??
        false;
  }

  Future<void> _saveInlineEdit() async {
    if (_saving) return;
    final value = double.tryParse(
      _valueController.text.trim().replaceAll('.', '').replaceAll(',', '.'),
    );
    if (_descriptionController.text.trim().isEmpty ||
        value == null ||
        value <= 0 ||
        _editWalletId == null ||
        _editCategory == null) {
      _showMessage('Confira descrição, valor, categoria e carteira.');
      return;
    }
    final needsFinancialReason =
        (_transaction.isFinanciallySettled ||
            _transaction.paymentMethod == 'creditCard') &&
        value != _transaction.value;
    final financialReason = needsFinancialReason
        ? await _requestFinancialReason()
        : null;
    if (needsFinancialReason && financialReason == null) return;
    Map<String, int>? invoiceMemberSharesCents;
    if (_transaction.paymentMethod == 'creditCard' &&
        _transaction.memberShares.isNotEmpty &&
        value != _transaction.value) {
      final wallet = _transactionWallet;
      if (wallet == null) {
        _showMessage('Carteira da compra não está disponível.');
        return;
      }
      invoiceMemberSharesCents = await requestInvoiceCorrectionShares(
        transaction: _transaction, wallet: wallet,
        memberNames: _memberNames, correctedAmountCents: (value * 100).round(),
      );
      if (invoiceMemberSharesCents == null || !mounted) return;
    }
    final draft = TransactionDetailEditDraft(
      description: _descriptionController.text.trim(),
      value: value,
      category: _editCategory!,
      subcategory: _subcategoryController.text.trim(),
      notes: _notesController.text.trim(),
      dueDate: _editDueDate,
      walletId: _editWalletId!,
      payerMemberId: _editPayerId,
      financialReason: financialReason,
      invoiceMemberSharesCents: invoiceMemberSharesCents,
    );
    setState(() => _saving = true);
    try {
      final updated = widget.saveEdits != null
          ? await widget.saveEdits!(_transaction, draft)
          : await _persistInlineEdit(_transaction, draft);
      if (!mounted) return;
      setState(() {
        _transaction = updated;
        _editing = false;
        _dirty = false;
        _saving = false;
      });
      widget.onTransactionChanged?.call(updated);
      widget.onEditingChanged?.call(false);
      await _loadAssignmentContext();
      if (mounted) _showMessage('Transação atualizada.');
    } catch (error) {
      if (!mounted) return;
      setState(() => _saving = false);
      _showMessage(
        error
            .toString()
            .replaceFirst('Bad state: ', '')
            .replaceFirst('Invalid argument(s): ', ''),
      );
    }
  }

  Future<void> _saveField(TransactionDetailEditDraft draft) async {
    if (_saving) return;
    setState(() => _saving = true);
    try {
      final updated = widget.saveEdits != null
          ? await widget.saveEdits!(_transaction, draft)
          : await _persistInlineEdit(_transaction, draft);
      if (!mounted) return;
      setState(() {
        _transaction = updated;
        _saving = false;
      });
      widget.onTransactionChanged?.call(updated);
      await _loadAssignmentContext();
      if (mounted) _showMessage('Transação atualizada.');
    } catch (error) {
      if (!mounted) return;
      setState(() => _saving = false);
      _showMessage(error.toString().replaceFirst('Bad state: ', ''));
    }
  }

  TransactionDetailEditDraft _fieldDraft({
    String? description,
    double? value,
    String? category,
    String? subcategory,
    String? notes,
    DateTime? dueDate,
    String? walletId,
    String? payerMemberId,
  }) => TransactionDetailEditDraft(
    description: description ?? _transaction.description,
    value: value ?? _transaction.value,
    category: category ?? _transaction.category,
    subcategory: subcategory ?? _transaction.subcategory,
    notes: notes ?? _transaction.notes ?? '',
    dueDate: dueDate ?? _transaction.dueDate,
    walletId: walletId ?? _transaction.walletId,
    payerMemberId: payerMemberId ?? _transaction.plannedPayerMemberId,
  );

  Future<void> _editDescription() async {
    final controller = TextEditingController(text: _transaction.description);
    final value = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Descrição'),
        content: TextField(controller: controller, autofocus: true),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('Cancelar'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, controller.text),
            child: const Text('Salvar'),
          ),
        ],
      ),
    );
    if (value != null && value.trim().isNotEmpty) {
      await _saveField(_fieldDraft(description: value.trim()));
    }
  }

  Future<void> _pickDueDate() async {
    final value = await showDatePicker(
      context: context,
      initialDate: _transaction.dueDate ?? _transaction.date,
      firstDate: DateTime(2000),
      lastDate: DateTime.now().add(const Duration(days: 3650)),
    );
    if (value != null) await _saveField(_fieldDraft(dueDate: value));
  }

  Future<void> _pickCategory() async {
    final categories = <String>{
      _transaction.category,
      ..._categoryNames,
    }.toList(growable: false);
    final value = await showModalBottomSheet<String>(
      context: context,
      builder: (sheetContext) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          children: [
            const ListTile(title: Text('Categoria')),
            ListTile(
              leading: const Icon(Icons.add),
              title: const Text('+ Nova categoria'),
              onTap: () async {
                final userId = _currentUserId;
                if (userId == null) return;
                final scopeId = _transactionWallet?.isShared == true
                    ? 'wallet:${_transactionWallet!.id}'
                    : 'user:$userId';
                final created = await showCustomCategoryDialog(
                  context: context,
                  scopeId: scopeId,
                );
                if (created == null || !mounted) return;
                final categories = await CustomCategoryTaxonomy.load(
                  scopeId: scopeId,
                );
                setState(() => _availableCategories = categories);
                await _saveField(
                  _fieldDraft(
                    category: created.name,
                    subcategory: 'Sem subcategoria',
                  ),
                );
              },
            ),
            for (final category in categories)
              ListTile(
                title: Text(category),
                trailing: category == _transaction.category
                    ? const Icon(Icons.check)
                    : null,
                onTap: () => Navigator.pop(sheetContext, category),
              ),
          ],
        ),
      ),
    );
    if (value == null) return;
    final subcategories = _subcategoriesFor(value);
    final keepsCurrentSubcategory = subcategories.contains(
      _transaction.subcategory,
    );
    await _saveField(
      _fieldDraft(
        category: value,
        subcategory: keepsCurrentSubcategory
            ? _transaction.subcategory
            : 'Sem subcategoria',
      ),
    );
  }

  List<String> _subcategoriesFor(String category) {
    final canonical = DuoTaxonomy.canonicalCategory(category);
    for (final item in _availableCategories) {
      if (item.name == canonical) {
        return item.children.map((child) => child.name).toList(growable: false);
      }
    }
    return const [];
  }

  Future<void> _pickSubcategory() async {
    final subcategories = _subcategoriesFor(_transaction.category);
    if (subcategories.isEmpty) {
      _showMessage('Não há subcategorias disponíveis para esta categoria.');
      return;
    }
    final value = await showModalBottomSheet<String>(
      context: context,
      builder: (sheetContext) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          children: [
            const ListTile(title: Text('Subcategoria')),
            ListTile(
              title: const Text('Sem subcategoria'),
              trailing: _transaction.subcategory == 'Sem subcategoria'
                  ? const Icon(Icons.check)
                  : null,
              onTap: () => Navigator.pop(sheetContext, 'Sem subcategoria'),
            ),
            ListTile(
              leading: const Icon(Icons.add),
              title: const Text('+ Nova subcategoria'),
              onTap: () async {
                final userId = _currentUserId;
                final parent = _availableCategories.firstWhere(
                  (item) => item.name == _transaction.category,
                  orElse: () => const TaxonomyItem(id: '', name: '', icon: ''),
                );
                if (userId == null || parent.id.isEmpty) return;
                final scopeId = _transactionWallet?.isShared == true
                    ? 'wallet:${_transactionWallet!.id}'
                    : 'user:$userId';
                final created = await showCustomCategoryDialog(
                  context: context,
                  scopeId: scopeId,
                  parentId: parent.id,
                  parentName: parent.name,
                );
                if (created == null || !mounted) return;
                final categories = await CustomCategoryTaxonomy.load(
                  scopeId: scopeId,
                );
                setState(() => _availableCategories = categories);
                await _saveField(_fieldDraft(subcategory: created.name));
              },
            ),
            for (final subcategory in subcategories)
              ListTile(
                title: Text(subcategory),
                trailing: subcategory == _transaction.subcategory
                    ? const Icon(Icons.check)
                    : null,
                onTap: () => Navigator.pop(sheetContext, subcategory),
              ),
          ],
        ),
      ),
    );
    if (value != null && value != _transaction.subcategory) {
      await _saveField(_fieldDraft(subcategory: value));
    }
  }

  Future<void> _editWallet() async {
    // The context loader already returns only organization wallets the current
    // user can access. The maintenance service validates the destination again
    // before moving anything, so do not discard a valid injected context here.
    final wallets = _availableSourceWallets;
    final value = await showModalBottomSheet<WalletModel>(
      context: context,
      builder: (sheetContext) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          children: [
            const ListTile(title: Text('Carteira de organização')),
            for (final wallet in wallets)
              ListTile(
                title: Text(wallet.name),
                subtitle: Text(wallet.isShared ? 'Nós' : 'Eu'),
                trailing: wallet.id == _transaction.walletId
                    ? const Icon(Icons.check)
                    : null,
                onTap: () => Navigator.pop(sheetContext, wallet),
              ),
          ],
        ),
      ),
    );
    if (value == null || value.id == _transaction.walletId) return;
    await _saveField(_fieldDraft(walletId: value.id));
  }

  Future<void> _editPurchaseDestination() async {
    final wallet = _transactionWallet;
    if (wallet == null) {
      _showMessage('A carteira da transação não está disponível.');
      return;
    }
    final options = wallet.isShared
        ? const [
            FinancialSplitRules.purchaseForSelf,
            FinancialSplitRules.purchaseForPartner,
            FinancialSplitRules.purchaseForBoth,
          ]
        : const [FinancialSplitRules.purchaseForSelf];
    final selected = await showModalBottomSheet<String>(
      context: context,
      builder: (sheetContext) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          children: [
            const ListTile(title: Text('Destinada a')),
            for (final option in options)
              ListTile(
                title: Text(_purchaseForLabel(option)),
                trailing: option == _transaction.purchaseFor
                    ? const Icon(Icons.check)
                    : null,
                onTap: () => Navigator.pop(sheetContext, option),
              ),
          ],
        ),
      ),
    );
    if (selected == null || selected == _transaction.purchaseFor) return;

    setState(() => _saving = true);
    try {
      final updated = await maintenanceService.updatePurchaseContext(
        original: _transaction,
        purchaseFor: selected,
      );
      if (!mounted) return;
      setState(() {
        _transaction = updated;
        _saving = false;
      });
      widget.onTransactionChanged?.call(updated);
      await _loadAssignmentContext();
      if (mounted) _showMessage('Destinação atualizada.');
    } catch (error) {
      if (!mounted) return;
      setState(() => _saving = false);
      _showMessage(error.toString().replaceFirst('Bad state: ', ''));
    }
  }

  Future<void> _editPlannedPayer() async {
    final wallet = _transactionWallet;
    if (_loadingAssignment) {
      _showMessage('Aguarde enquanto validamos a carteira da transação.');
      return;
    }
    if (wallet == null || !wallet.isShared) {
      _showMessage(
        'O responsável previsto só pode ser definido em uma transação Nós.',
      );
      return;
    }
    if (_transaction.isFinanciallySettled) {
      _showMessage(
        'Uma transação efetivada deve corrigir o pagador e a origem financeira.',
      );
      return;
    }

    final selected = await showModalBottomSheet<String>(
      context: context,
      builder: (sheetContext) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          children: [
            const ListTile(
              title: Text('Responsável pelo pagamento'),
              subtitle: Text('A atribuição não efetiva a transação.'),
            ),
            for (final memberId in wallet.memberIds)
              ListTile(
                leading: const Icon(Icons.person_outline_rounded),
                title: Text(
                  _memberLabel(memberId, fallback: 'Membro do casal'),
                ),
                trailing: memberId == _transaction.plannedPayerMemberId
                    ? const Icon(Icons.check)
                    : null,
                onTap: () => Navigator.pop(sheetContext, memberId),
              ),
          ],
        ),
      ),
    );
    if (selected == null || selected == _transaction.plannedPayerMemberId) {
      return;
    }

    setState(() => _saving = true);
    try {
      final updated = widget.saveEdits != null
          ? await widget.saveEdits!(
              _transaction,
              _fieldDraft(payerMemberId: selected),
            )
          : await maintenanceService.updatePlannedPayer(
              original: _transaction,
              plannedPayerMemberId: selected,
            );
      if (!mounted) return;
      setState(() {
        _transaction = updated;
        _saving = false;
      });
      widget.onTransactionChanged?.call(updated);
      await _loadAssignmentContext();
      if (mounted) _showMessage('Responsável previsto atualizado.');
    } catch (error) {
      if (!mounted) return;
      setState(() => _saving = false);
      _showMessage(error.toString().replaceFirst('Bad state: ', ''));
    }
  }

  void _showTypeChangeRestriction() {
    _showMessage(
      'A alteração entre despesa e receita não está disponível para uma transação existente.',
    );
  }

  Future<TransactionModel> _persistInlineEdit(
    TransactionModel original,
    TransactionDetailEditDraft draft,
  ) async {
    var updated = await maintenanceService.updateTransaction(
      original: original,
      description: draft.description,
      value: draft.value,
      date: original.date,
      dueDate: draft.dueDate,
      category: draft.category,
      subcategory: draft.subcategory,
      notes: draft.notes,
      financialReason: draft.financialReason,
      invoiceMemberSharesCents: draft.invoiceMemberSharesCents,
    );
    if (draft.walletId != original.walletId) {
      final destination = _availableSourceWallets.firstWhere(
        (wallet) => wallet.id == draft.walletId,
      );
      updated = await maintenanceService.migrateTransactionWallet(
        original: updated,
        destinationWallet: destination,
      );
    }
    if (!original.isFinanciallySettled &&
        draft.payerMemberId != original.plannedPayerMemberId) {
      if (draft.payerMemberId == null) {
        throw StateError('Informe o responsável previsto.');
      }
      updated = await maintenanceService.updatePlannedPayer(
        original: updated,
        plannedPayerMemberId: draft.payerMemberId!,
      );
    }
    return updated;
  }

  String _walletLabel(String walletId) {
    for (final wallet in _availableSourceWallets) {
      if (wallet.id == walletId) return wallet.name;
    }
    return walletId;
  }

  String _memberLabel(String? memberId, {required String fallback}) {
    final normalized = memberId?.trim() ?? '';
    if (normalized.isEmpty) return fallback;
    return _memberNames[normalized]?.displayName ?? fallback;
  }

  String _purchaseForLabel(String value) => switch (value) {
    FinancialSplitRules.purchaseForPartner => 'Parceiro',
    FinancialSplitRules.purchaseForBoth => 'Nós',
    _ => 'Eu',
  };

  String get _contextLabel {
    if (_transactionWallet?.isShared == true ||
        _transaction.purchaseFor == 'both' ||
        _transaction.hasFinancialSplit) {
      return 'Nós';
    }
    return 'Eu';
  }

  String get _paymentLabel {
    return switch (_transaction.paymentMethod) {
      'pix' => 'Pix',
      'debitCard' => 'Débito',
      'creditCard' when _transaction.isSettledByInvoice => 'Cartão de crédito',
      'creditCard' when _transaction.isFinanciallySettled => 'Saldo/benefício',
      'creditCard' => 'Cartão de crédito',
      'cash' => 'Dinheiro',
      'other' => 'Outro',
      _ => 'Não informado',
    };
  }

  Future<void> _payTransaction() async {
    if (processingTransaction || _transaction.isFinanciallySettled) return;
    final updated = await TransactionPaymentSheet.show(
      context,
      transaction: _transaction,
      loadResources: widget.paymentResourcesLoader,
      submit: widget.paymentSubmit,
    );
    if (updated == null || !mounted) return;
    setState(() => _transaction = updated);
    widget.onTransactionChanged?.call(updated);
    _showMessage(
      updated.isSettledByInvoice
          ? 'Compra vinculada à fatura.'
          : 'Pagamento efetivado.',
    );
  }

  Future<void> _editFinancialAssignment() async {
    if (processingTransaction || _loadingAssignment) return;
    final wallet = _transactionWallet;
    final userId = _currentUserId;
    if (wallet == null || userId == null) {
      _showMessage('Não foi possível validar a carteira desta transação.');
      return;
    }
    final members = wallet.memberIds;
    if (members.isEmpty || _availableSourceWallets.isEmpty) {
      _showMessage(
        'Nenhuma carteira de origem autorizada está disponível. '
        'A carteira pessoal de outro membro não pode ser acessada sem permissão.',
      );
      return;
    }
    var payer = _transaction.paidByMemberId ?? userId;
    if (!members.contains(payer)) payer = members.first;
    var source = _transaction.paymentSourceId;
    if (source == null ||
        !_availableSourceWallets.any((item) => item.id == source)) {
      source = _availableSourceWallets
          .where((item) => item.id == wallet.id)
          .map((item) => item.id)
          .firstOrNull;
    }
    source ??= _availableSourceWallets.first.id;

    final result = await showDialog<(String, String)?>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          title: const Text('Pagador e origem financeira'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                DropdownButtonFormField<String>(
                  value: _contextLabel,
                  decoration: const InputDecoration(labelText: 'Contexto'),
                  items: [
                    for (final item in const ['Eu', 'Nós'])
                      DropdownMenuItem(value: item, child: Text(item)),
                  ],
                  onChanged: null,
                ),
                const SizedBox(height: 12),
                DropdownButtonFormField<String>(
                  value: _transactionWallet?.id,
                  decoration: const InputDecoration(labelText: 'Carteira'),
                  items: _transactionWallet == null
                      ? const []
                      : [
                          DropdownMenuItem(
                            value: _transactionWallet!.id,
                            child: Text(_transactionWallet!.name),
                          ),
                        ],
                  onChanged: null,
                ),
                const SizedBox(height: 12),
                DropdownButtonFormField<String>(
                  value: _paymentLabel,
                  decoration: const InputDecoration(
                    labelText: 'Meio de pagamento e origem',
                  ),
                  items: [
                    DropdownMenuItem(
                      value: _paymentLabel,
                      child: Text(
                        '$_paymentLabel · ${_walletLabel(_transaction.paymentSourceId ?? 'Não informada')}',
                      ),
                    ),
                  ],
                  onChanged: null,
                ),
                const SizedBox(height: 8),
                const Text(
                  'Contexto, carteira e modalidade só serão editáveis quando houver operação financeira segura disponível.',
                  style: TextStyle(fontSize: 12),
                ),
                const SizedBox(height: 12),
                DropdownButtonFormField<String>(
                  value: payer,
                  decoration: const InputDecoration(labelText: 'Quem pagou'),
                  items: [
                    for (final member in members)
                      DropdownMenuItem(
                        value: member,
                        child: Text(
                          _memberLabel(member, fallback: 'Membro do casal'),
                        ),
                      ),
                  ],
                  onChanged: (value) {
                    if (value != null) setDialogState(() => payer = value);
                  },
                ),
                const SizedBox(height: 12),
                DropdownButtonFormField<String>(
                  value: source,
                  decoration: const InputDecoration(
                    labelText: 'Carteira que forneceu o dinheiro',
                  ),
                  items: [
                    for (final item in _availableSourceWallets)
                      DropdownMenuItem(
                        value: item.id,
                        child: Text(
                          '${item.name} · ${item.isShared ? 'Nós' : 'Solo'}',
                        ),
                      ),
                  ],
                  onChanged: (value) {
                    if (value != null) setDialogState(() => source = value);
                  },
                ),
                const SizedBox(height: 12),
                const Text(
                  'Carteiras pessoais de outros membros só aparecem se estiverem autorizadas para esta conta.',
                  style: TextStyle(fontSize: 12),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('Cancelar'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialogContext, (payer, source!)),
              child: const Text('Continuar'),
            ),
          ],
        ),
      ),
    );
    if (result == null || !mounted) return;

    final changed =
        result.$1 != _transaction.paidByMemberId ||
        result.$2 != _transaction.paymentSourceId;
    if (!changed) return;
    final oldSource = _walletLabel(
      _transaction.paymentSourceId ?? 'não informado',
    );
    final newSource = _walletLabel(result.$2);
    final effect = _transaction.isFinanciallySettled
        ? (_transaction.type == 'income'
              ? _transaction.value
              : -_transaction.value)
        : 0.0;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Confirmar correção financeira'),
        content: Text(
          'Pagador: ${result.$1}\n'
          'Origem anterior: $oldSource\n'
          'Nova origem: $newSource\n\n'
          '${_transaction.isFinanciallySettled ? 'A origem anterior será revertida e a nova receberá o mesmo efeito: '
                    '${effect >= 0 ? '+' : '-'} R\$ ${effect.abs().toStringAsFixed(2).replaceAll('.', ',')}.' : 'A transação ainda não efetivada não altera saldo.'}',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Cancelar'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Confirmar'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    final financialReason = await _requestFinancialReason();
    if (financialReason == null || !mounted) return;
    setState(() => processingTransaction = true);
    try {
      final updated = await maintenanceService.updateFinancialAssignment(
        original: _transaction,
        payerMemberId: result.$1,
        financialWalletId: result.$2,
        financialReason: financialReason,
      );
      if (!mounted) return;
      setState(() {
        _transaction = updated;
        processingTransaction = false;
      });
      _showMessage('Pagador e origem financeira atualizados.');
    } catch (error) {
      if (!mounted) return;
      setState(() => processingTransaction = false);
      _showMessage(error.toString().replaceFirst('Bad state: ', ''));
    }
  }

  bool get _isIncome => _transaction.type == 'income';

  Future<String?> _requestFinancialReason() async {
    final controller = TextEditingController();
    final reason = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Motivo da correção financeira'),
        content: TextField(
          controller: controller,
          autofocus: true,
          minLines: 2,
          maxLines: 4,
          decoration: const InputDecoration(
            labelText: 'Justificativa',
            helperText: 'Obrigatória e registrada no histórico.',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('Cancelar'),
          ),
          FilledButton(
            onPressed: () {
              final value = controller.text.trim();
              if (value.isNotEmpty) Navigator.pop(dialogContext, value);
            },
            child: const Text('Confirmar'),
          ),
        ],
      ),
    );
    await Future<void>.delayed(const Duration(milliseconds: 320));
    controller.dispose();
    return reason;
  }

  String get _formattedValue {
    final prefix = _isIncome ? '+' : '-';
    return '$prefix R\$ ${_transaction.value.toStringAsFixed(2).replaceAll('.', ',')}';
  }

  String _formatDate(DateTime value) {
    final day = value.day.toString().padLeft(2, '0');
    final month = value.month.toString().padLeft(2, '0');
    return '$day/$month/${value.year}';
  }

  String _formatTime(DateTime value) {
    final hour = value.hour.toString().padLeft(2, '0');
    final minute = value.minute.toString().padLeft(2, '0');
    return '$hour:$minute';
  }

  String _formatDateTime(DateTime value) =>
      '${_formatDate(value)} às ${_formatTime(value)}';

  void _showMessage(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(content: Text(message), behavior: SnackBarBehavior.floating),
      );
  }

  Future<void> _openConsumption() async {
    if (processingTransaction) return;
    final userId = _currentUserId;
    if (userId == null) return;
    setState(() => processingTransaction = true);
    try {
      final repository = FirebasePurchaseRepository();
      final data = await PurchaseConsumptionLoader(
        purchases: repository,
        wallets: WalletRepository(),
        users: UserRepository(),
      ).load(transaction: _transaction, currentUserId: userId);
      if (!mounted) return;
      final result = await Navigator.of(context).push<TransactionDetailResult>(
        MaterialPageRoute(
          builder: (_) => PurchaseDetailPage(
            transaction: _transaction,
            data: data,
            repository: repository,
          ),
        ),
      );
      if (mounted && result != null) Navigator.pop(context, result);
    } catch (error) {
      if (!mounted) return;
      _showMessage(
        error is StateError
            ? error.message.toString()
            : 'Não foi possível abrir o consumo desta compra. Tente novamente.',
      );
    } finally {
      if (mounted) setState(() => processingTransaction = false);
    }
  }

  Widget _buildInlineEditor() {
    final categories = <String>{
      _transaction.category,
      ..._categoryNames,
    }.toList(growable: false);
    final editableWallets = _availableSourceWallets
        .where(
          (wallet) =>
              _editContext == 'Nós' ? wallet.isShared : !wallet.isShared,
        )
        .toList(growable: false);
    final selectedWallet = editableWallets
        .where((wallet) => wallet.id == _editWalletId)
        .firstOrNull;
    final payerIds = selectedWallet?.memberIds ?? const <String>[];
    final financialEditLocked = _transaction.isFinanciallySettled;
    return Column(
      key: const ValueKey('transaction-inline-editor'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Text(
          'Dados',
          style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
        ),
        const SizedBox(height: AppSpacing.sm),
        DuoCard(
          child: Column(
            children: [
              TextField(
                key: const ValueKey('edit-description'),
                controller: _descriptionController,
                decoration: const InputDecoration(labelText: 'Descrição'),
              ),
              const SizedBox(height: AppSpacing.sm),
              TextField(
                key: const ValueKey('edit-value'),
                controller: _valueController,
                enabled:
                    (!_transaction.hasFinancialSplit &&
                        _transaction.paymentMethod != 'creditCard') ||
                    (_transaction.paymentMethod == 'creditCard' &&
                        _transaction.memberShares.isNotEmpty),
                keyboardType: const TextInputType.numberWithOptions(
                  decimal: true,
                ),
                decoration: InputDecoration(
                  labelText: 'Valor',
                  prefixText: 'R\$ ',
                  helperText: _transaction.paymentMethod == 'creditCard' &&
                          _transaction.memberShares.isNotEmpty
                      ? 'Corrigir exige fatura reaberta e nova divisão explícita.'
                      : _transaction.hasFinancialSplit
                      ? 'Valores divididos exigem refazer a divisão.'
                      : _transaction.paymentMethod == 'creditCard'
                      ? 'O valor pertence à fatura do cartão.'
                      : null,
                ),
              ),
              const SizedBox(height: AppSpacing.sm),
              DropdownButtonFormField<String>(
                key: const ValueKey('edit-category'),
                initialValue: _editCategory,
                decoration: const InputDecoration(labelText: 'Categoria'),
                items: [
                  for (final category in categories)
                    DropdownMenuItem(value: category, child: Text(category)),
                ],
                onChanged: (value) => setState(() {
                  _editCategory = value;
                  _dirty = true;
                }),
              ),
              const SizedBox(height: AppSpacing.sm),
              TextField(
                controller: _subcategoryController,
                decoration: const InputDecoration(labelText: 'Subcategoria'),
              ),
              const SizedBox(height: AppSpacing.sm),
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Vencimento'),
                subtitle: Text(
                  _editDueDate == null
                      ? 'Não informado'
                      : _formatDate(_editDueDate!),
                ),
                trailing: const Icon(Icons.calendar_month_outlined),
                onTap: () async {
                  final picked = await showDatePicker(
                    context: context,
                    initialDate:
                        _editDueDate ??
                        _transaction.dueDate ??
                        _transaction.date,
                    firstDate: DateTime(2000),
                    lastDate: DateTime.now().add(const Duration(days: 3650)),
                  );
                  if (picked != null && mounted) {
                    setState(() {
                      _editDueDate = picked;
                      _dirty = true;
                    });
                  }
                },
              ),
              TextField(
                controller: _notesController,
                minLines: 2,
                maxLines: 4,
                decoration: const InputDecoration(labelText: 'Observações'),
              ),
              const SizedBox(height: AppSpacing.sm),
              Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  _transaction.items.isEmpty
                      ? 'Itens: nenhum item detalhado'
                      : 'Itens: ${_transaction.items.length} preservados. A edição dos itens continua no fluxo de consumo.',
                  style: const TextStyle(color: DuoColors.textSecondary),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: AppSpacing.lg),
        const Text(
          'Organização',
          style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
        ),
        const SizedBox(height: AppSpacing.sm),
        DuoCard(
          child: Column(
            children: [
              DropdownButtonFormField<String>(
                key: const ValueKey('edit-context'),
                initialValue: _editContext,
                decoration: const InputDecoration(labelText: 'Contexto'),
                items: const [
                  DropdownMenuItem(value: 'Eu', child: Text('Eu')),
                  DropdownMenuItem(value: 'Nós', child: Text('Nós')),
                ],
                onChanged: (value) {
                  if (value == null) return;
                  final wallets = _availableSourceWallets
                      .where(
                        (wallet) =>
                            value == 'Nós' ? wallet.isShared : !wallet.isShared,
                      )
                      .toList(growable: false);
                  setState(() {
                    _editContext = value;
                    if (!wallets.any((wallet) => wallet.id == _editWalletId)) {
                      _editWalletId = wallets.firstOrNull?.id;
                    }
                    _dirty = true;
                  });
                },
              ),
              const SizedBox(height: AppSpacing.sm),
              DropdownButtonFormField<String>(
                key: const ValueKey('edit-wallet'),
                isExpanded: true,
                initialValue: _editWalletId,
                decoration: const InputDecoration(
                  labelText: 'Carteira de lançamento',
                ),
                items: [
                  for (final wallet in editableWallets)
                    DropdownMenuItem(
                      value: wallet.id,
                      child: Text(
                        '${wallet.name} · ${wallet.isShared ? 'Nós' : 'Eu'}',
                      ),
                    ),
                ],
                onChanged: (value) => setState(() {
                  _editWalletId = value;
                  final wallet = _availableSourceWallets
                      .where((item) => item.id == value)
                      .firstOrNull;
                  if (wallet != null &&
                      !wallet.memberIds.contains(_editPayerId)) {
                    _editPayerId = wallet.memberIds.firstOrNull;
                  }
                  _dirty = true;
                }),
              ),
            ],
          ),
        ),
        const SizedBox(height: AppSpacing.lg),
        const Text(
          'Financeiro',
          style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
        ),
        const SizedBox(height: AppSpacing.sm),
        DuoCard(
          child: Column(
            children: [
              DropdownButtonFormField<String>(
                key: const ValueKey('edit-payer'),
                isExpanded: true,
                initialValue: payerIds.contains(_editPayerId)
                    ? _editPayerId
                    : null,
                decoration: InputDecoration(
                  labelText: financialEditLocked
                      ? 'Pagador efetivo'
                      : 'Responsável previsto',
                  helperText: financialEditLocked
                      ? 'Para corrigir o pagador, use a operação financeira rastreável abaixo.'
                      : 'A atribuição não movimenta saldo nem registra pagamento.',
                ),
                items: [
                  for (final memberId in payerIds)
                    DropdownMenuItem(
                      value: memberId,
                      child: Text(
                        _memberLabel(memberId, fallback: 'Membro do casal'),
                      ),
                    ),
                ],
                onChanged: financialEditLocked
                    ? null
                    : (value) => setState(() {
                        _editPayerId = value;
                        _dirty = true;
                      }),
              ),
              const SizedBox(height: AppSpacing.sm),
              InputDecorator(
                decoration: const InputDecoration(
                  labelText: 'Origem financeira',
                ),
                child: Text(
                  _transaction.isFinanciallySettled
                      ? _walletLabel(
                          _transaction.paymentSourceId ?? 'Não informada',
                        )
                      : 'Não definida enquanto estiver pendente',
                ),
              ),
              if (_transaction.financialSettledAt != null) ...[
                const SizedBox(height: AppSpacing.sm),
                InputDecorator(
                  decoration: const InputDecoration(labelText: 'Pago em'),
                  child: Text(_formatDate(_transaction.financialSettledAt!)),
                ),
              ],
            ],
          ),
        ),
        const SizedBox(height: AppSpacing.lg),
        Row(
          children: [
            Expanded(
              child: OutlinedButton(
                key: const ValueKey('cancel-inline-edit'),
                onPressed: _saving ? null : _cancelInlineEdit,
                child: const Text('Cancelar'),
              ),
            ),
            const SizedBox(width: AppSpacing.sm),
            Expanded(
              child: FilledButton(
                key: const ValueKey('save-inline-edit'),
                onPressed: _saving ? null : _saveInlineEdit,
                child: _saving
                    ? const SizedBox(
                        width: 20,
                        height: 20,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Text('Salvar'),
              ),
            ),
          ],
        ),
      ],
    );
  }

  List<Widget> _buildEmbeddedSummaryCards() {
    return [
      _SummaryCard(
        key: const ValueKey('summary-editable-card'),
        title: 'Organização',
        children: [
          _DetailRow(
            icon: Icons.swap_vert,
            label: 'Tipo',
            value: _isIncome ? 'Receita' : 'Despesa',
            onTap: _showTypeChangeRestriction,
          ),
          const Divider(height: 1),
          _DetailRow(
            icon: Icons.group_outlined,
            label: 'Destinada a',
            value: _purchaseForLabel(_transaction.purchaseFor),
            onTap: _editPurchaseDestination,
          ),
          if (_transactionWallet?.isShared == true) ...[
            const Divider(height: 1),
            _DetailRow(
              icon: Icons.person_outline_rounded,
              label: _transaction.isFinanciallySettled
                  ? 'Quem pagou'
                  : 'Responsável previsto',
              value: _transaction.isFinanciallySettled
                  ? _memberLabel(
                      _transaction.paidByMemberId,
                      fallback: 'Não informado',
                    )
                  : _memberLabel(
                      _transaction.plannedPayerMemberId,
                      fallback: 'Não definido',
                    ),
              onTap: _transaction.isFinanciallySettled || widget.showEditActions
                  ? null
                  : _editPlannedPayer,
            ),
          ],
          const Divider(height: 1),
          _DetailRow(
            icon: Icons.account_balance_wallet_outlined,
            label: 'Carteira de organização',
            value: _transactionWallet?.name ?? 'Não informada',
            onTap: widget.showEditActions ? null : _editWallet,
          ),
          const Divider(height: 1),
          _DetailRow(
            icon: Icons.category_outlined,
            label: 'Categoria',
            value: _transaction.subcategory.isEmpty
                ? _transaction.category
                : '${_transaction.category} • ${_transaction.subcategory}',
            onTap: widget.showEditActions ? null : _pickCategory,
          ),
          const Divider(height: 1),
          _DetailRow(
            icon: Icons.sell_outlined,
            label: 'Subcategoria',
            value: _transaction.subcategory,
            onTap: widget.showEditActions ? null : _pickSubcategory,
          ),
          if (_transaction.dueDate != null) ...[
            const Divider(height: 1),
            _DetailRow(
              icon: Icons.event_rounded,
              label: 'Vencimento',
              value: _formatDate(_transaction.dueDate!),
              onTap: widget.showEditActions ? null : _pickDueDate,
            ),
          ],
          if ((_transaction.notes ?? '').trim().isNotEmpty) ...[
            const Divider(height: 1),
            _DetailRow(
              icon: Icons.notes_rounded,
              label: 'Observações',
              value: _transaction.notes!,
            ),
          ],
        ],
      ),
      if (_transaction.isFinanciallySettled) ...[
        const SizedBox(height: AppSpacing.md),
        _SummaryCard(
          title: 'Pagamento',
          children: [
            _DetailRow(
              icon: Icons.account_balance_outlined,
              label: 'Origem financeira',
              value: _walletLabel(
                _transaction.paymentSourceId ?? 'Não informada',
              ),
            ),
            if ((_transaction.paymentMethod ?? '').trim().isNotEmpty) ...[
              const Divider(height: 1),
              _DetailRow(
                icon: Icons.payments_outlined,
                label: 'Forma de pagamento',
                value: _transaction.paymentMethod!,
              ),
            ],
            if (_transaction.financialSettledAt != null) ...[
              const Divider(height: 1),
              _DetailRow(
                icon: Icons.event_available_outlined,
                label: 'Pago em',
                value: _formatDateTime(
                  localTransactionTimestamp(_transaction.financialSettledAt!),
                ),
              ),
            ],
          ],
        ),
      ],
    ];
  }

  @override
  Widget build(BuildContext context) {
    final content = SafeArea(
      child: ListView(
        key: widget.contentKey,
        shrinkWrap: widget.shrinkWrap,
        physics: widget.physics,
        padding: const EdgeInsets.all(AppSpacing.lg),
        children: [
          ...widget.leading,
          if (_editing)
            _buildInlineEditor()
          else ...[
            if (widget.showIdentityHeader) ...[
              Text(
                _transaction.description,
                style: const TextStyle(
                  color: DuoColors.textPrimary,
                  fontSize: 28,
                  fontWeight: FontWeight.bold,
                ),
              ),
              const SizedBox(height: AppSpacing.sm),
              Text(
                _formattedValue,
                style: TextStyle(
                  fontSize: 32,
                  fontWeight: FontWeight.bold,
                  color: _isIncome
                      ? OrbitHomeTokens.income
                      : OrbitHomeTokens.red,
                ),
              ),
              const SizedBox(height: AppSpacing.xl),
            ],
            if (widget.embedded)
              ..._buildEmbeddedSummaryCards()
            else
              DuoCard(
                key: const ValueKey('summary-editable-card'),
                child: Column(
                  children: [
                    _DetailRow(
                      icon: Icons.edit_outlined,
                      label: 'Descrição',
                      value: _transaction.description,
                      onTap: widget.showEditActions ? null : _editDescription,
                    ),
                    const Divider(),
                    const Padding(
                      padding: EdgeInsets.only(bottom: AppSpacing.sm),
                      child: Align(
                        alignment: Alignment.centerLeft,
                        child: Text(
                          'Organização',
                          style: TextStyle(
                            color: DuoColors.textSecondary,
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                    ),
                    _DetailRow(
                      icon: Icons.swap_vert,
                      label: 'Tipo',
                      value: _isIncome ? 'Receita' : 'Despesa',
                    ),
                    const Divider(),
                    _DetailRow(
                      icon: Icons.person_outline_rounded,
                      label: _transaction.isFinanciallySettled
                          ? 'Quem pagou'
                          : 'Responsável previsto',
                      value: _transaction.isFinanciallySettled
                          ? _memberLabel(
                              _transaction.paidByMemberId,
                              fallback: 'Não informado',
                            )
                          : _memberLabel(
                              _transaction.plannedPayerMemberId,
                              fallback: 'Não definido',
                            ),
                    ),
                    const Divider(),
                    _DetailRow(
                      icon: Icons.group_outlined,
                      label: 'Para quem',
                      value: _purchaseForLabel(_transaction.purchaseFor),
                    ),
                    const Divider(),
                    _DetailRow(
                      icon: Icons.account_balance_wallet_outlined,
                      label: 'Conta de organização',
                      value: _transactionWallet?.name ?? 'Não informada',
                      onTap: widget.showEditActions ? null : _editWallet,
                    ),
                    const Divider(),
                    _DetailRow(
                      icon: Icons.category_outlined,
                      label: 'Categoria',
                      value: _transaction.subcategory.isEmpty
                          ? _transaction.category
                          : '${_transaction.category} • ${_transaction.subcategory}',
                      onTap: widget.showEditActions ? null : _pickCategory,
                    ),
                    const Divider(),
                    _DetailRow(
                      icon: Icons.sell_outlined,
                      label: 'Subcategoria',
                      value: _transaction.subcategory,
                      onTap: widget.showEditActions ? null : _pickSubcategory,
                    ),
                    if (_transaction.dueDate != null) ...[
                      const Divider(),
                      _DetailRow(
                        icon: Icons.event_rounded,
                        label: 'Vencimento',
                        value: _formatDate(_transaction.dueDate!),
                        onTap: widget.showEditActions ? null : _pickDueDate,
                      ),
                    ],
                    if ((_transaction.notes ?? '').trim().isNotEmpty) ...[
                      const Divider(),
                      _DetailRow(
                        icon: Icons.notes_rounded,
                        label: 'Observações',
                        value: _transaction.notes!,
                      ),
                    ],
                    const Divider(),
                    const Padding(
                      padding: EdgeInsets.only(bottom: AppSpacing.sm),
                      child: Align(
                        alignment: Alignment.centerLeft,
                        child: Text(
                          'Financeiro',
                          style: TextStyle(
                            color: DuoColors.textSecondary,
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                    ),
                    _DetailRow(
                      icon: _transaction.isFinanciallySettled
                          ? Icons.check_circle_outline_rounded
                          : Icons.schedule_rounded,
                      label: 'Situação',
                      value: _transaction.financialStatusLabel,
                    ),
                    const Divider(),
                    _DetailRow(
                      icon: Icons.account_balance_outlined,
                      label: 'Origem financeira',
                      value: _transaction.isFinanciallySettled
                          ? _walletLabel(
                              _transaction.paymentSourceId ?? 'Não informada',
                            )
                          : 'Definida ao registrar o pagamento',
                    ),
                    if ((_transaction.paymentMethod ?? '')
                        .trim()
                        .isNotEmpty) ...[
                      const Divider(),
                      _DetailRow(
                        icon: Icons.payments_outlined,
                        label: 'Forma de pagamento',
                        value: _transaction.paymentMethod!,
                      ),
                    ],
                    const Divider(),
                    _DetailRow(
                      icon: Icons.calendar_today,
                      label: 'Competência',
                      value: _formatDate(_transaction.date),
                    ),
                    if (_transaction.financialSettledAt != null) ...[
                      const Divider(),
                      _DetailRow(
                        icon: Icons.check_circle_outline_rounded,
                        label: 'Efetivada em',
                        value: _formatDateTime(
                          localTransactionTimestamp(
                            _transaction.financialSettledAt!,
                          ),
                        ),
                      ),
                    ],
                    const Divider(),
                    const Padding(
                      padding: EdgeInsets.only(bottom: AppSpacing.sm),
                      child: Align(
                        alignment: Alignment.centerLeft,
                        child: Text(
                          'Registro',
                          style: TextStyle(
                            color: DuoColors.textSecondary,
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                    ),
                    _DetailRow(
                      icon: Icons.edit_note_rounded,
                      label: 'Incluída por',
                      value: _memberLabel(
                        _transaction.createdByUserId,
                        fallback: 'Autoria não informada',
                      ),
                    ),
                    const Divider(),
                    _DetailRow(
                      icon: Icons.access_time_rounded,
                      label: 'Incluída em',
                      value: _formatDateTime(
                        localTransactionTimestamp(_transaction.createdAt),
                      ),
                    ),
                  ],
                ),
              ),
            const SizedBox(height: AppSpacing.xl),
            if (!widget.embedded &&
                !_isIncome &&
                _transaction.items.isNotEmpty) ...[
              OutlinedButton.icon(
                key: const ValueKey('open-purchase-consumption'),
                onPressed: processingTransaction ? null : _openConsumption,
                icon: const Icon(Icons.people_outline_rounded),
                label: const Text('Consumo por item'),
              ),
              const SizedBox(height: AppSpacing.md),
            ],
            FilledButton.icon(
              onPressed:
                  processingTransaction || _transaction.isFinanciallySettled
                  ? null
                  : _payTransaction,
              icon: const Icon(Icons.payments_outlined),
              label: const Text('Pagar'),
            ),
            const SizedBox(height: AppSpacing.sm),
            if (widget.showEditActions) ...[
              const SizedBox(height: AppSpacing.sm),
              FilledButton.icon(
                key: const ValueKey('enter-inline-edit'),
                onPressed: processingTransaction || _loadingAssignment
                    ? null
                    : _beginInlineEdit,
                icon: const Icon(Icons.edit_rounded),
                label: const Text('Editar transação'),
              ),
              const SizedBox(height: AppSpacing.sm),
              OutlinedButton.icon(
                key: const ValueKey('edit-financial-assignment'),
                onPressed: processingTransaction || _loadingAssignment
                    ? null
                    : _editFinancialAssignment,
                icon: const Icon(Icons.account_balance_wallet_outlined),
                label: const Text('Corrigir pagador e origem'),
              ),
            ],
            if (!widget.embedded) ...[
              const SizedBox(height: AppSpacing.sm),
              OutlinedButton.icon(
                onPressed: processingTransaction ? null : deleteTransaction,
                icon: processingTransaction
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.delete_outline_rounded),
                label: const Text('Excluir transação'),
              ),
            ],
            ...widget.trailing,
          ],
        ],
      ),
    );
    final page = widget.embedded
        ? content
        : Scaffold(
            backgroundColor: DuoColors.background,
            appBar: AppBar(
              title: const Text('Detalhes'),
              centerTitle: true,
              leading: Navigator.of(context).canPop()
                  ? BackButton(
                      onPressed: () async {
                        if (await _confirmDiscard() && context.mounted) {
                          Navigator.of(context).pop();
                        }
                      },
                    )
                  : null,
            ),
            body: content,
          );
    return PopScope(
      canPop: !_editing || !_dirty,
      onPopInvokedWithResult: (didPop, result) async {
        if (didPop) return;
        if (await _confirmDiscard() && mounted) {
          _cancelInlineEdit();
          Navigator.of(context).pop(result);
        }
      },
      child: page,
      /*child: Scaffold(
        backgroundColor: DuoColors.background,
        appBar: AppBar(
          title: const Text('Detalhes'),
          centerTitle: true,
          leading: Navigator.of(context).canPop()
              ? BackButton(
                  onPressed: () async {
                    if (await _confirmDiscard() && context.mounted) {
                      Navigator.of(context).pop();
                    }
                  },
                )
              : null,
        ),
        body: SafeArea(
          child: ListView(
            padding: const EdgeInsets.all(AppSpacing.lg),
            children: [
              if (_editing)
                _buildInlineEditor()
              else ...[
                Text(
                  _transaction.description,
                  style: const TextStyle(
                    color: DuoColors.textPrimary,
                    fontSize: 28,
                    fontWeight: FontWeight.bold,
                  ),
                ),
                const SizedBox(height: AppSpacing.sm),
                Text(
                  _formattedValue,
                  style: TextStyle(
                    fontSize: 32,
                    fontWeight: FontWeight.bold,
                    color: _isIncome
                        ? OrbitHomeTokens.income
                        : OrbitHomeTokens.red,
                  ),
                ),
                const SizedBox(height: AppSpacing.xl),
                DuoCard(
                  child: Column(
                    children: [
                      _DetailRow(
                        icon: Icons.swap_vert,
                        label: 'Tipo',
                        value: _isIncome ? 'Receita' : 'Despesa',
                      ),
                      _DetailRow(
                        icon: Icons.person_outline_rounded,
                        label: _transaction.isFinanciallySettled
                            ? 'Quem pagou'
                            : 'Responsável previsto',
                        value: _transaction.isFinanciallySettled
                            ? _memberLabel(
                                _transaction.paidByMemberId,
                                fallback: 'Não informado',
                              )
                            : _memberLabel(
                                _transaction.plannedPayerMemberId,
                                fallback: 'Não definido',
                              ),
                      ),
                      const Divider(),
                      _DetailRow(
                        icon: Icons.group_outlined,
                        label: 'Para quem',
                        value: _purchaseForLabel(_transaction.purchaseFor),
                      ),
                      const Divider(),
                      _DetailRow(
                        icon: Icons.account_balance_wallet_outlined,
                        label: 'Carteira de organização',
                        value: _transactionWallet?.name ?? 'Não informada',
                      ),
                      const Divider(),
                      _DetailRow(
                        icon: Icons.account_balance_outlined,
                        label: 'Origem financeira',
                        value: _transaction.isFinanciallySettled
                            ? _walletLabel(
                                _transaction.paymentSourceId ?? 'Não informada',
                              )
                            : 'Não definida',
                      ),
                      const Divider(),
                      _DetailRow(
                        icon: Icons.edit_note_rounded,
                        label: 'Cadastrada por',
                        value: _memberLabel(
                          _transaction.createdByUserId,
                          fallback: 'Autoria não informada',
                        ),
                      ),
                      const Divider(),
                      _DetailRow(
                        icon: _transaction.isFinanciallySettled
                            ? Icons.check_circle_outline_rounded
                            : Icons.schedule_rounded,
                        label: 'Estado financeiro',
                        value: _transaction.financialStatusLabel,
                      ),
                      const Divider(),
                      _DetailRow(
                        icon: Icons.calendar_today,
                        label: 'Competência',
                        value: _formatDate(_transaction.date),
                      ),
                      if (_transaction.dueDate != null) ...[
                        const Divider(),
                        _DetailRow(
                          icon: Icons.event_rounded,
                          label: 'Vencimento',
                          value: _formatDate(_transaction.dueDate!),
                        ),
                      ],
                      const Divider(),
                      _DetailRow(
                        icon: Icons.access_time,
                        label: 'Incluída em',
                        value: _formatDateTime(
                          localTransactionTimestamp(_transaction.createdAt),
                        ),
                      ),
                      if (_transaction.financialSettledAt != null) ...[
                        const Divider(),
                        _DetailRow(
                          icon: Icons.check_circle_outline_rounded,
                          label: 'Liquidada em',
                          value: _formatDateTime(
                            localTransactionTimestamp(
                              _transaction.financialSettledAt!,
                            ),
                          ),
                        ),
                      ],
                      const Divider(),
                      _DetailRow(
                        icon: Icons.category_outlined,
                        label: 'Categoria',
                        value: _transaction.subcategory.isEmpty
                            ? _transaction.category
                            : '${_transaction.category} • ${_transaction.subcategory}',
                      ),
                      if ((_transaction.notes ?? '').trim().isNotEmpty) ...[
                        const Divider(),
                        _DetailRow(
                          icon: Icons.notes_rounded,
                          label: 'Observações',
                          value: _transaction.notes!,
                        ),
                      ],
                    ],
                  ),
                ),
                const SizedBox(height: AppSpacing.xl),
                if (!_isIncome && _transaction.items.isNotEmpty) ...[
                  OutlinedButton.icon(
                    key: const ValueKey('open-purchase-consumption'),
                    onPressed: processingTransaction ? null : _openConsumption,
                    icon: const Icon(Icons.people_outline_rounded),
                    label: const Text('Consumo por item'),
                  ),
                  const SizedBox(height: AppSpacing.md),
                ],
                FilledButton.icon(
                  onPressed:
                      processingTransaction || _transaction.isFinanciallySettled
                      ? null
                      : _payTransaction,
                  icon: const Icon(Icons.payments_outlined),
                  label: const Text('Pagar'),
                ),
                const SizedBox(height: AppSpacing.sm),
                FilledButton.icon(
                  key: const ValueKey('enter-inline-edit'),
                  onPressed: processingTransaction || _loadingAssignment
                      ? null
                      : _beginInlineEdit,
                  icon: const Icon(Icons.edit_rounded),
                  label: const Text('Editar transação'),
                ),
                const SizedBox(height: AppSpacing.sm),
                OutlinedButton.icon(
                  key: const ValueKey('edit-financial-assignment'),
                  onPressed: processingTransaction || _loadingAssignment
                      ? null
                      : _editFinancialAssignment,
                  icon: const Icon(Icons.account_balance_wallet_outlined),
                  label: const Text('Corrigir pagador e origem'),
                ),
                const SizedBox(height: AppSpacing.sm),
                OutlinedButton.icon(
                  onPressed: processingTransaction ? null : deleteTransaction,
                  icon: processingTransaction
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.delete_outline_rounded),
                  label: const Text('Excluir transação'),
                ),
              ],
            ],
          ),
        ),
      ),*/
    );
  }
}

class _SummaryCard extends StatelessWidget {
  const _SummaryCard({super.key, required this.title, required this.children});

  final String title;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => OrbitHomeSurface(
    padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          title,
          style: const TextStyle(
            color: OrbitHomeTokens.muted,
            fontSize: 12,
            fontWeight: FontWeight.w600,
          ),
        ),
        const SizedBox(height: 4),
        ...children,
      ],
    ),
  );
}

class _DetailRow extends StatelessWidget {
  final IconData icon;
  final String label;
  final String value;
  final VoidCallback? onTap;

  const _DetailRow({
    required this.icon,
    required this.label,
    required this.value,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 10),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(icon, size: 20, color: OrbitHomeTokens.purple),
            const SizedBox(width: AppSpacing.md),
            Expanded(
              child: Text(
                label,
                style: const TextStyle(
                  color: OrbitHomeTokens.muted,
                  fontSize: 13,
                ),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                value,
                textAlign: TextAlign.end,
                style: const TextStyle(
                  color: OrbitHomeTokens.text,
                  fontWeight: FontWeight.w600,
                  fontSize: 13,
                ),
              ),
            ),
            if (onTap != null) ...[
              const SizedBox(width: 4),
              const Icon(
                Icons.chevron_right_rounded,
                size: 18,
                color: OrbitHomeTokens.muted,
              ),
            ],
          ],
        ),
      ),
    );
  }
}
