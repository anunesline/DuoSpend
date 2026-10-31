import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../../auth/data/repositories/user_repository.dart';
import '../../../home/presentation/widgets/orbit_home_primitives.dart';
import '../../../transactions/domain/purchase/models/purchase_item_model.dart';
import '../../../transactions/domain/purchase/models/purchase_model.dart';
import '../../../transactions/domain/purchase/repositories/purchase_repository.dart';
import '../../application/purchase_consumption_loader.dart';
import '../controllers/purchase_consumption_controller.dart';

class PurchaseConsumptionPage extends StatefulWidget {
  const PurchaseConsumptionPage({
    super.key,
    required this.data,
    required this.repository,
    this.embedded = false,
    this.leading = const [],
    this.onSaved,
  });

  final PurchaseConsumptionData data;
  final PurchaseRepository repository;
  final bool embedded;
  final List<Widget> leading;
  final ValueChanged<PurchaseModel>? onSaved;

  @override
  State<PurchaseConsumptionPage> createState() =>
      _PurchaseConsumptionPageState();
}

class _PurchaseConsumptionPageState extends State<PurchaseConsumptionPage> {
  late PurchaseConsumptionController _controller;
  bool _saving = false;
  bool _allowPop = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _controller = _controllerFor(widget.data);
  }

  @override
  void didUpdateWidget(covariant PurchaseConsumptionPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!_contextChanged(oldWidget.data, widget.data) ||
        _saving ||
        _controller.hasChanges) {
      return;
    }
    // PurchaseDetailPage keeps its three tabs alive. Once a wallet/context
    // change finishes loading, this state must not keep the old household's
    // member IDs until the app is rebuilt.
    _controller = _controllerFor(widget.data);
    _error = null;
  }

  PurchaseConsumptionController _controllerFor(PurchaseConsumptionData data) =>
      PurchaseConsumptionController(
        purchase: data.purchase,
        scopeId: data.scopeId,
        memberIds: data.members.map((member) => member.userId).toList(),
      );

  bool _contextChanged(
    PurchaseConsumptionData previous,
    PurchaseConsumptionData current,
  ) {
    if (previous.scopeId != current.scopeId ||
        previous.wallet?.id != current.wallet?.id ||
        previous.purchase.id != current.purchase.id ||
        previous.purchase.walletId != current.purchase.walletId) {
      return true;
    }
    final before = previous.members.map((member) => member.userId).toSet();
    final after = current.members.map((member) => member.userId).toSet();
    return before.length != after.length || !before.containsAll(after);
  }

  String _number(double value) =>
      NumberFormat('0.######', 'pt_BR').format(value);
  String _memberName(String id) {
    for (final member in widget.data.members) {
      if (member.userId == id) return member.displayName;
    }
    return 'Membro indisponível';
  }

  Color _memberColor(String id) {
    final index = widget.data.members.indexWhere(
      (member) => member.userId == id,
    );
    return index == 0 ? OrbitHomeTokens.purple : OrbitHomeTokens.cyan;
  }

  (IconData, Color) _itemAppearance(PurchaseItemModel item) {
    final category = item.productCategoryId.trim().isNotEmpty
        ? item.productCategoryId.trim().toLowerCase()
        : item.productCategoryName.trim().toLowerCase();
    if (category == 'drinks' || category == 'bebidas') {
      return (Icons.local_drink_outlined, OrbitHomeTokens.cyan);
    }
    if (category == 'dairy' || category == 'laticínios') {
      return (Icons.breakfast_dining_outlined, OrbitHomeTokens.amber);
    }
    if (category == 'grains' || category == 'grãos e cereais') {
      return (Icons.grain_rounded, OrbitHomeTokens.amber);
    }
    if (category == 'bakery_products' || category == 'padaria e massas') {
      return (Icons.bakery_dining_outlined, OrbitHomeTokens.amber);
    }
    if (category == 'produce' || category == 'hortifrúti') {
      return (Icons.eco_outlined, OrbitHomeTokens.green);
    }
    if (category == 'cleaning' || category == 'limpeza') {
      return (Icons.cleaning_services_outlined, OrbitHomeTokens.cyan);
    }
    if (category == 'hygiene' || category == 'higiene') {
      return (Icons.sanitizer_outlined, OrbitHomeTokens.cyan);
    }
    if (category == 'meat' || category == 'carnes') {
      return (Icons.restaurant_outlined, OrbitHomeTokens.red);
    }
    return (Icons.inventory_2_outlined, OrbitHomeTokens.muted);
  }

  Future<void> _confirmExit() async {
    if (_saving) return;
    final leave = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Sair sem salvar o consumo?'),
        content: const Text('As escolhas desta tela ainda não foram salvas.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Continuar revisando'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Sair sem salvar'),
          ),
        ],
      ),
    );
    if (leave != true || !mounted) return;
    setState(() => _allowPop = true);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) Navigator.of(context).pop();
    });
  }

  Future<void> _save() async {
    if (_saving || !_controller.hasChanges) return;
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final saved = await widget.repository.updateItemConsumptions(
        original: _controller.purchase,
        scopeId: widget.data.scopeId,
        assignments: _controller.editedAssignments,
      );
      if (!mounted) return;
      setState(() {
        _controller = PurchaseConsumptionController(
          purchase: saved,
          scopeId: widget.data.scopeId,
          memberIds: widget.data.members
              .map((member) => member.userId)
              .toList(),
        );
      });
      widget.onSaved?.call(saved);
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('Consumo salvo.')));
    } catch (error) {
      if (!mounted) return;
      setState(
        () => _error = error is StateError
            ? error.message.toString()
            : 'Não foi possível salvar o consumo. Tente novamente.',
      );
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  String _selectionLabel(PurchaseItemModel item) {
    if (!_controller.isAssigned(item.id)) return 'Definir consumo';
    final ids = _controller.selectedMemberIds(item.id);
    if (ids.length == 1) return _memberName(ids.single);
    if (ids.length == 2 && _controller.canSelectBoth) return 'Ambos';
    return '${ids.length} pessoas';
  }

  Future<void> _chooseConsumer(PurchaseItemModel item) async {
    if (_saving || !_controller.canEditItem(item.id)) return;
    final assigned = _controller.isAssigned(item.id);
    final selected = assigned
        ? _controller.selectedMemberIds(item.id)
        : <String>[];
    final choice = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      backgroundColor: OrbitHomeTokens.background,
      constraints: const BoxConstraints(maxWidth: 600),
      builder: (sheetContext) => SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
          child: DefaultTextStyle(
            style: Theme.of(context).textTheme.bodyMedium!.copyWith(
              color: OrbitHomeTokens.text,
              fontSize: 15,
              height: 1.4,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    IconButton(
                      tooltip: 'Fechar',
                      onPressed: () => Navigator.pop(sheetContext),
                      icon: const Icon(
                        Icons.close,
                        color: OrbitHomeTokens.text,
                      ),
                    ),
                    const SizedBox(width: 8),
                    const Expanded(
                      child: Text(
                        'Quem consumiu este item?',
                        style: TextStyle(
                          fontSize: 20,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 20),
                _itemDescription(item),
                const SizedBox(height: 20),
                const Text(
                  'Selecione quem consumiu este item',
                  style: TextStyle(color: OrbitHomeTokens.muted),
                ),
                const SizedBox(height: 14),
                if (_controller.canSelectBoth) ...[
                  _ChoiceCard(
                    key: const ValueKey('choose-both'),
                    label: 'Ambos',
                    detail: _controller
                        .sharesForBoth(item.id)
                        .map(
                          (share) =>
                              '${_memberName(share.consumerId)} ${_number(share.percentage! * 100)}%',
                        )
                        .join(' • '),
                    selected: selected.length == 2,
                    color: OrbitHomeTokens.purple,
                    avatar: const OrbitHomeIcon(
                      icon: Icons.people_outline_rounded,
                      color: OrbitHomeTokens.purple,
                      size: 46,
                    ),
                    onTap: () => Navigator.pop(sheetContext, 'both'),
                  ),
                  const SizedBox(height: 10),
                ],
                for (final member in widget.data.members) ...[
                  _ChoiceCard(
                    key: ValueKey('choose-${member.userId}'),
                    label: member.displayName,
                    detail: '100% do consumo deste item',
                    selected:
                        selected.length == 1 &&
                        selected.single == member.userId,
                    color: _memberColor(member.userId),
                    avatar: _MemberAvatar(
                      member: member,
                      color: _memberColor(member.userId),
                    ),
                    onTap: () => Navigator.pop(sheetContext, member.userId),
                  ),
                  const SizedBox(height: 10),
                ],
                const SizedBox(height: 8),
                const _FinancialIndependenceNotice(),
              ],
            ),
          ),
        ),
      ),
    );
    if (!mounted || choice == null) return;
    setState(() {
      _error = null;
      if (choice == 'both') {
        _controller.selectBoth(item.id);
      } else {
        _controller.selectMember(item.id, choice);
      }
    });
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !_saving && (_allowPop || !_controller.hasChanges),
    onPopInvokedWithResult: (didPop, _) {
      if (!didPop) _confirmExit();
    },
    child: Scaffold(
      backgroundColor: OrbitHomeTokens.background,
      appBar: widget.embedded
          ? null
          : AppBar(
              backgroundColor: OrbitHomeTokens.background,
              foregroundColor: OrbitHomeTokens.purple,
              surfaceTintColor: Colors.transparent,
              title: const Text(
                'Consumo por item',
                style: TextStyle(
                  color: OrbitHomeTokens.text,
                  fontSize: 21,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
      body: DefaultTextStyle(
        style: Theme.of(context).textTheme.bodyMedium!.copyWith(
          color: OrbitHomeTokens.text,
          fontSize: 15,
          height: 1.4,
        ),
        child: SafeArea(
          top: false,
          child: ListView(
            key: const ValueKey('purchase-consumption-scroll'),
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
            children: [
              ...widget.leading,
              if (!widget.embedded) ...[
                const Text(
                  'Acompanhe quem consumiu cada item',
                  style: TextStyle(color: OrbitHomeTokens.muted, fontSize: 13),
                ),
                const SizedBox(height: 12),
                _purchaseHeader(),
                const SizedBox(height: 12),
              ],
              const _FinancialIndependenceNotice(),
              const SizedBox(height: 12),
              OrbitHomeSurface(
                padding: const EdgeInsets.fromLTRB(14, 14, 14, 8),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      'Itens da compra · ${_controller.items.length}',
                      style: const TextStyle(
                        fontSize: 17,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    if (_controller.items.isEmpty) ...[
                      const SizedBox(height: 16),
                      const Text(
                        'Esta compra não possui itens registrados.',
                        style: TextStyle(color: OrbitHomeTokens.muted),
                      ),
                    ],
                    for (var i = 0; i < _controller.items.length; i++) ...[
                      if (i == 0) const SizedBox(height: 10),
                      if (i > 0)
                        Divider(
                          height: 1,
                          color: OrbitHomeTokens.border.withValues(alpha: .48),
                        ),
                      _itemRow(_controller.items[i], i),
                    ],
                  ],
                ),
              ),
              const SizedBox(height: 12),
              _summary(),
            ],
          ),
        ),
      ),
      bottomNavigationBar: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (_error != null)
                Padding(
                  padding: const EdgeInsets.only(bottom: 10),
                  child: Text(
                    _error!,
                    style: const TextStyle(color: OrbitHomeTokens.red),
                  ),
                ),
              SizedBox(
                width: double.infinity,
                child: FilledButton.icon(
                  key: const ValueKey('save-purchase-consumption'),
                  onPressed: _saving || !_controller.hasChanges ? null : _save,
                  style: FilledButton.styleFrom(
                    backgroundColor: const Color(0xFF782ADD),
                    foregroundColor: OrbitHomeTokens.text,
                    disabledBackgroundColor: OrbitHomeTokens.surface,
                    disabledForegroundColor: OrbitHomeTokens.muted,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 16,
                    ),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(17),
                    ),
                  ),
                  icon: _saving
                      ? const SizedBox(
                          width: 20,
                          height: 20,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.check_rounded),
                  label: Text(
                    _saving ? 'Salvando...' : 'Salvar consumo',
                    style: const TextStyle(fontSize: 17),
                  ),
                ),
              ),
              const SizedBox(height: 7),
              const Text(
                'As alterações são salvas ao confirmar.',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 12, color: OrbitHomeTokens.muted),
              ),
            ],
          ),
        ),
      ),
    ),
  );

  Widget _purchaseHeader() {
    final purchase = _controller.purchase;
    final date = purchase.purchaseDate.millisecondsSinceEpoch > 0
        ? DateFormat('dd/MM/yyyy').format(purchase.purchaseDate)
        : null;
    return OrbitHomeSurface(
      padding: const EdgeInsets.all(16),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const OrbitHomeIcon(
            icon: Icons.shopping_cart_outlined,
            color: OrbitHomeTokens.purple,
            size: 48,
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  purchase.merchantName.trim().isEmpty
                      ? 'Compra registrada'
                      : purchase.merchantName,
                  style: const TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  [?date, orbitMoney(purchase.total)].join(' • '),
                  style: const TextStyle(
                    color: OrbitHomeTokens.muted,
                    fontSize: 13,
                  ),
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 4,
                  children: [
                    Text(
                      _controller.isSolo ? 'Solo' : 'Nós',
                      style: const TextStyle(
                        color: OrbitHomeTokens.purple,
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    Text(
                      '${purchase.items.length} ${purchase.items.length == 1 ? 'item' : 'itens'}',
                      style: const TextStyle(
                        color: OrbitHomeTokens.muted,
                        fontSize: 12,
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _itemDescription(PurchaseItemModel item) => Row(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      OrbitHomeIcon(
        icon: _itemAppearance(item).$1,
        color: _itemAppearance(item).$2,
        size: 36,
      ),
      const SizedBox(width: 8),
      Expanded(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              item.name.trim().isEmpty ? 'Item sem nome registrado' : item.name,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 2),
            Text(
              '${_number(item.quantity)} ${item.unit} • ${orbitMoney(item.totalPrice)}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                color: OrbitHomeTokens.muted,
                fontSize: 12,
              ),
            ),
          ],
        ),
      ),
    ],
  );

  Widget _itemRow(PurchaseItemModel item, int index) {
    final editable = _controller.canEditItem(item.id);
    final assigned = _controller.isAssigned(item.id);
    final selected = assigned
        ? _controller.selectedMemberIds(item.id)
        : <String>[];
    final color = selected.length == 1
        ? _memberColor(selected.single)
        : OrbitHomeTokens.purple;
    final selector = OutlinedButton(
      key: ValueKey('consumption-item-$index'),
      onPressed: !editable || _saving ? null : () => _chooseConsumer(item),
      style: OutlinedButton.styleFrom(
        foregroundColor: color,
        minimumSize: const Size(0, 44),
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 7),
        side: BorderSide(color: color.withValues(alpha: .52)),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(15)),
        backgroundColor: color.withValues(alpha: .08),
      ),
      child: Row(
        children: [
          Icon(
            selected.length == 2 && _controller.canSelectBoth
                ? Icons.people_outline
                : Icons.person_outline,
            size: 18,
          ),
          const SizedBox(width: 5),
          Expanded(
            child: Text(
              editable ? _selectionLabel(item) : 'Item sem identificação',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
            ),
          ),
          if (editable) ...[
            const SizedBox(width: 2),
            const Icon(Icons.expand_more, size: 16),
          ],
        ],
      ),
    );
    return LayoutBuilder(
      builder: (context, constraints) {
        final selectorWidth = (constraints.maxWidth * .38).clamp(108.0, 148.0);
        return Padding(
          padding: const EdgeInsets.symmetric(vertical: 8),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Expanded(child: _itemDescription(item)),
              const SizedBox(width: 8),
              SizedBox(width: selectorWidth, child: selector),
            ],
          ),
        );
      },
    );
  }

  Widget _summary() {
    final summary = _controller.summary;
    final total = summary.assignedValue + summary.unassignedValue;
    final members = widget.data.members;
    final sideBySide =
        members.length == 2 && MediaQuery.textScalerOf(context).scale(14) <= 18;
    final hasBoth = _controller.items.any(
      (item) =>
          _controller.isAssigned(item.id) &&
          _controller.canSelectBoth &&
          _controller.selectedMemberIds(item.id).length == 2,
    );
    return OrbitHomeSurface(
      key: const ValueKey('consumption-summary'),
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Text(
            'Resumo do consumo',
            style: TextStyle(fontSize: 17, fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: 16),
          if (sideBySide)
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(child: _memberSummary(members[0], summary, total)),
                Container(
                  width: 1,
                  height: 136,
                  margin: const EdgeInsets.symmetric(horizontal: 12),
                  color: OrbitHomeTokens.border.withValues(alpha: .6),
                ),
                Expanded(child: _memberSummary(members[1], summary, total)),
              ],
            )
          else
            for (final member in members) ...[
              _memberSummary(member, summary, total),
              const SizedBox(height: 18),
            ],
          if (hasBoth) ...[
            const SizedBox(height: 12),
            const Text(
              'Itens em Ambos já estão distribuídos nos valores de cada pessoa.',
              style: TextStyle(color: OrbitHomeTokens.muted, fontSize: 12),
            ),
          ],
          if (summary.unassignedItemCount > 0) ...[
            const SizedBox(height: 14),
            Text(
              '${summary.unassignedItemCount} item(ns) com consumo não definido',
              style: const TextStyle(color: OrbitHomeTokens.amber),
            ),
            Text(
              '${orbitMoney(summary.unassignedValue)} ainda sem atribuição comprovada.',
              style: const TextStyle(
                color: OrbitHomeTokens.muted,
                fontSize: 13,
              ),
            ),
            const SizedBox(height: 14),
          ],
          const SizedBox(height: 14),
          const Divider(color: OrbitHomeTokens.border, height: 1),
          const SizedBox(height: 12),
          Text(
            'Total da compra: ${orbitMoney(_controller.purchase.total)}',
            textAlign: TextAlign.center,
            style: const TextStyle(color: OrbitHomeTokens.muted),
          ),
          if (_controller.purchase.discount > 0) ...[
            const SizedBox(height: 8),
            Text(
              'Desconto da compra: ${orbitMoney(_controller.purchase.discount)}. '
              'Não rateado no resumo dos itens.',
              style: const TextStyle(
                fontSize: 12,
                color: OrbitHomeTokens.muted,
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _memberSummary(
    UserProfileSummary member,
    PurchaseConsumptionSummary summary,
    double total,
  ) {
    final consumption =
        summary.members[member.userId] ??
        MemberConsumptionSummary(
          value: 0,
          quantitiesByUnit: const {},
          equivalentItemCount: 0,
        );
    final color = _memberColor(member.userId);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            _MemberAvatar(member: member, color: color, size: 36),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                member.displayName,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(color: color, fontSize: 13),
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        Text(
          orbitMoney(consumption.value),
          key: ValueKey('consumption-total-${member.userId}'),
          style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w600),
        ),
        Text(
          '${total > 0 ? _number(consumption.value / total * 100) : '0'}% do valor dos itens',
          style: const TextStyle(color: OrbitHomeTokens.muted, fontSize: 12),
        ),
        if (consumption.quantitiesByUnit.isNotEmpty) ...[
          const SizedBox(height: 3),
          Text(
            consumption.quantitiesByUnit.entries
                .map(
                  (entry) =>
                      '${_number(entry.value)} ${entry.key.isEmpty ? '(unidade não informada)' : entry.key}',
                )
                .join(' • '),
            style: const TextStyle(color: OrbitHomeTokens.muted, fontSize: 12),
          ),
        ],
        const SizedBox(height: 10),
        OrbitHomeProgress(
          value: total > 0 ? consumption.value / total : 0,
          colors: [color, color.withValues(alpha: .4)],
        ),
      ],
    );
  }
}

class _FinancialIndependenceNotice extends StatelessWidget {
  const _FinancialIndependenceNotice();

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.all(12),
    decoration: BoxDecoration(
      color: OrbitHomeTokens.purple.withValues(alpha: .08),
      borderRadius: BorderRadius.circular(16),
      border: Border.all(color: OrbitHomeTokens.purple.withValues(alpha: .12)),
    ),
    child: const Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Tooltip(
          message: 'Consumo não altera quem pagou nem a divisão financeira.',
          child: Icon(
            Icons.info_outline_rounded,
            color: OrbitHomeTokens.purple,
            size: 20,
          ),
        ),
        SizedBox(width: 10),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Consumo não altera o financeiro',
                style: TextStyle(
                  color: OrbitHomeTokens.purple,
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                ),
              ),
              SizedBox(height: 2),
              Text(
                'Quem consumiu não muda quem pagou nem a divisão financeira da compra.',
                style: TextStyle(
                  color: OrbitHomeTokens.muted,
                  fontSize: 12,
                  height: 1.3,
                ),
              ),
            ],
          ),
        ),
      ],
    ),
  );
}

class _MemberAvatar extends StatelessWidget {
  const _MemberAvatar({
    required this.member,
    required this.color,
    this.size = 46,
  });
  final UserProfileSummary member;
  final Color color;
  final double size;

  @override
  Widget build(BuildContext context) {
    final photo = member.photoUrl?.trim();
    final fallback = OrbitHomeIcon(
      icon: Icons.person_outline_rounded,
      color: color,
      size: size,
    );
    if (photo == null || photo.isEmpty) return fallback;
    return ClipOval(
      child: Image.network(
        photo,
        width: size,
        height: size,
        fit: BoxFit.cover,
        errorBuilder: (_, _, _) => fallback,
      ),
    );
  }
}

class _ChoiceCard extends StatelessWidget {
  const _ChoiceCard({
    super.key,
    required this.label,
    required this.detail,
    required this.selected,
    required this.color,
    required this.avatar,
    required this.onTap,
  });
  final String label;
  final String detail;
  final bool selected;
  final Color color;
  final Widget avatar;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Material(
    color: selected ? color.withValues(alpha: .09) : OrbitHomeTokens.surface,
    shape: RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(16),
      side: BorderSide(color: selected ? color : OrbitHomeTokens.border),
    ),
    clipBehavior: Clip.antiAlias,
    child: InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Row(
          children: [
            avatar,
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    label,
                    style: const TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 3),
                  Text(
                    detail,
                    style: const TextStyle(
                      color: OrbitHomeTokens.muted,
                      fontSize: 13,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 12),
            Icon(
              selected ? Icons.check_circle : Icons.radio_button_unchecked,
              color: selected ? color : OrbitHomeTokens.muted,
            ),
          ],
        ),
      ),
    ),
  );
}
