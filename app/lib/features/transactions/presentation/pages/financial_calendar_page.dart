import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../../../core/design_system/duo_colors.dart';
import '../../../home/data/models/credit_card_model.dart';
import '../../../home/data/models/wallet_model.dart';
import '../../../home/presentation/widgets/orbit_home_chrome.dart';
import '../../../home/presentation/widgets/orbit_home_primitives.dart';
import '../../../auth/data/repositories/user_repository.dart';
import '../../data/models/transaction_model.dart';
import '../../domain/calendar/financial_calendar_entry.dart';
import '../controllers/financial_calendar_controller.dart';
import '../navigation/open_transaction_detail.dart';
import 'transaction_detail_actions.dart';
import '../transaction_timestamp_presentation.dart';
import '../widgets/transaction_payment_sheet.dart';

enum FinancialCalendarEntryContext { general, bills, commitments }

enum FinancialCalendarFilter { all, pending, settled, overdue }

class FinancialCalendarPage extends StatefulWidget {
  final WalletModel wallet;
  final List<TransactionModel> transactions;
  final FinancialCalendarEntryContext entryContext;
  final FinancialCalendarController? calendarController;
  final VoidCallback? onAdd;
  final TransactionPaymentResourcesLoader? paymentResourcesLoader;
  final TransactionPaymentSubmit? paymentSubmit;
  final String? currentUserId;
  final Future<TransactionDetailResult?> Function(
    BuildContext,
    TransactionModel,
  )?
  openTransaction;
  final Future<Map<String, UserProfileSummary>> Function(Set<String> ids)?
  memberNamesLoader;

  const FinancialCalendarPage({
    super.key,
    required this.wallet,
    required this.transactions,
    this.entryContext = FinancialCalendarEntryContext.general,
    this.calendarController,
    this.onAdd,
    this.paymentResourcesLoader,
    this.paymentSubmit,
    this.currentUserId,
    this.openTransaction,
    this.memberNamesLoader,
  });

  @override
  State<FinancialCalendarPage> createState() => _FinancialCalendarPageState();
}

class _FinancialCalendarPageState extends State<FinancialCalendarPage> {
  late final FinancialCalendarController controller;
  bool _showValues = true;
  FinancialCalendarFilter _filter = FinancialCalendarFilter.all;
  String? _expandedEntryId;
  final Map<String, TransactionModel> _updatedTransactions = {};
  Map<String, UserProfileSummary> _memberNames = const {};

  @override
  void initState() {
    super.initState();
    controller = widget.calendarController ?? FinancialCalendarController();
    controller.load(wallet: widget.wallet, transactions: widget.transactions);
    _loadMemberNames();
  }

  Future<void> _loadMemberNames() async {
    final ids = <String>{
      ...widget.wallet.memberIds,
      for (final transaction in widget.transactions) ...[
        if ((transaction.createdByUserId ?? '').trim().isNotEmpty)
          transaction.createdByUserId!.trim(),
        if ((transaction.plannedPayerMemberId ?? '').trim().isNotEmpty)
          transaction.plannedPayerMemberId!.trim(),
        if ((transaction.paidByMemberId ?? '').trim().isNotEmpty)
          transaction.paidByMemberId!.trim(),
      ],
    };
    try {
      final loaded = widget.memberNamesLoader != null
          ? await widget.memberNamesLoader!(ids)
          : await UserRepository().getWalletProfileSummaries(widget.wallet, ids);
      if (mounted) setState(() => _memberNames = loaded);
    } catch (_) {
      // Missing profiles keep neutral labels; technical ids are never shown.
    }
  }

  String _entryId(FinancialCalendarEntry entry) {
    final transaction = entry.transaction;
    if (transaction == null) return '${entry.kind.name}:${entry.date}';
    return '${transaction.id}:${entry.date.millisecondsSinceEpoch}';
  }

  TransactionModel? _transactionFor(FinancialCalendarEntry entry) {
    final transaction = entry.transaction;
    if (transaction == null) return null;
    return _updatedTransactions[transaction.id] ?? transaction;
  }

  void _toggleEntry(FinancialCalendarEntry entry) {
    if (entry.transaction == null) return;
    final id = _entryId(entry);
    setState(() {
      if (_expandedEntryId == id) {
        _expandedEntryId = null;
      } else {
        _expandedEntryId = id;
      }
    });
  }

  Future<void> _editEntry(FinancialCalendarEntry entry) async {
    final transaction = _transactionFor(entry);
    if (transaction == null) return;
    final result = widget.openTransaction != null
        ? await widget.openTransaction!(context, transaction)
        : await openTransactionDetail(
            context,
            transaction: transaction,
            currentUserId: widget.currentUserId,
          );
    if (!mounted || result == null) return;
    setState(() {
      if (result.deleted) {
        _updatedTransactions.remove(transaction.id);
        _expandedEntryId = null;
      } else if (result.transaction != null) {
        _updatedTransactions[transaction.id] = result.transaction!;
        _expandedEntryId = _entryId(entry);
      }
    });
  }

  @override
  void dispose() {
    controller.dispose();
    super.dispose();
  }

  String _formatMoney(double value) {
    if (!_showValues) return 'R\$ ••••';
    return NumberFormat.currency(
      locale: 'pt_BR',
      symbol: 'R\$',
      decimalDigits: 2,
    ).format(value);
  }

  String _monthLabel(DateTime month) {
    final label = DateFormat('MMMM yyyy', 'pt_BR').format(month);
    return '${label[0].toUpperCase()}${label.substring(1)}';
  }

  String _selectedDayLabel(DateTime day) {
    final label = DateFormat("EEEE, d 'de' MMMM", 'pt_BR').format(day);
    return '${label[0].toUpperCase()}${label.substring(1)}';
  }

  bool get _obligationsMode =>
      widget.entryContext != FinancialCalendarEntryContext.general;

  String get _pageTitle => switch (widget.entryContext) {
    FinancialCalendarEntryContext.general => 'Calendário',
    FinancialCalendarEntryContext.bills => 'Calendário',
    FinancialCalendarEntryContext.commitments => 'Calendário',
  };

  String get _scopeLabel => widget.wallet.isShared
      ? 'Nós · ${widget.wallet.name}'
      : 'Solo · ${widget.wallet.name}';

  String get _pageSubtitle => _obligationsMode
      ? 'Obrigações e vencimentos · $_scopeLabel'
      : 'Planeje e organize suas finanças · $_scopeLabel';

  bool _isObligation(FinancialCalendarEntry entry) => entry.isExpense;

  List<FinancialCalendarEntry> _entriesForContext(
    List<FinancialCalendarEntry> entries,
  ) {
    final scoped = _obligationsMode ? entries.where(_isObligation) : entries;
    return List.unmodifiable(scoped.where(_matchesFilter));
  }

  bool _matchesFilter(FinancialCalendarEntry entry) {
    return switch (_filter) {
      FinancialCalendarFilter.all => true,
      FinancialCalendarFilter.pending =>
        entry.isProjected &&
            entry.status != FinancialCalendarEntryStatus.overdue,
      FinancialCalendarFilter.settled =>
        !entry.isProjected &&
            entry.status == FinancialCalendarEntryStatus.settled,
      FinancialCalendarFilter.overdue =>
        entry.status == FinancialCalendarEntryStatus.overdue,
    };
  }

  String _filterLabel(FinancialCalendarFilter filter) => switch (filter) {
    FinancialCalendarFilter.all => 'Todas',
    FinancialCalendarFilter.pending => 'A pagar / pendentes',
    FinancialCalendarFilter.settled => 'Pagas / efetivadas',
    FinancialCalendarFilter.overdue => 'Atrasadas',
  };

  String _entryLabel(FinancialCalendarEntry entry) {
    switch (entry.kind) {
      case FinancialCalendarEntryKind.installment:
        final transaction = entry.transaction;
        if (transaction?.installmentNumber != null &&
            transaction?.installmentCount != null) {
          return 'Parcela ${transaction!.installmentNumber}/'
              '${transaction.installmentCount}';
        }
        return 'Parcela';
      case FinancialCalendarEntryKind.recurring:
        return 'Recorrência';
      case FinancialCalendarEntryKind.creditCardInvoice:
        return 'Fatura';
      case FinancialCalendarEntryKind.transaction:
        return entry.isIncome ? 'Receita' : 'Despesa';
    }
  }

  Color _entryColor(FinancialCalendarEntry entry) {
    switch (entry.kind) {
      case FinancialCalendarEntryKind.creditCardInvoice:
        return const Color(0xFFFFA726);
      case FinancialCalendarEntryKind.recurring:
        return const Color(0xFF9B6CFF);
      case FinancialCalendarEntryKind.installment:
        return const Color(0xFF4AA3FF);
      case FinancialCalendarEntryKind.transaction:
        return entry.isIncome ? OrbitHomeTokens.income : OrbitHomeTokens.red;
    }
  }

  IconData _entryIcon(FinancialCalendarEntry entry) {
    switch (entry.kind) {
      case FinancialCalendarEntryKind.creditCardInvoice:
        return Icons.credit_card_rounded;
      case FinancialCalendarEntryKind.recurring:
        return Icons.event_repeat_rounded;
      case FinancialCalendarEntryKind.installment:
        return Icons.receipt_long_rounded;
      case FinancialCalendarEntryKind.transaction:
        return entry.isIncome
            ? Icons.arrow_upward_rounded
            : Icons.arrow_downward_rounded;
    }
  }

  Future<void> _settleEntry(FinancialCalendarEntry entry) async {
    final isIncome = entry.isIncome;
    if (!isIncome && entry.transaction != null) {
      final updated = await TransactionPaymentSheet.show(
        context,
        transaction: entry.transaction!,
        loadResources: widget.paymentResourcesLoader,
        submit: widget.paymentSubmit,
      );
      if (updated == null || !mounted) return;
      setState(() => _updatedTransactions[updated.id] = updated);
      await controller.load(
        wallet: widget.wallet,
        transactions: widget.transactions,
        reloadTransactions: true,
      );
      if (!mounted) return;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            content: Text(
              updated.isSettledByInvoice
                  ? 'Compra vinculada à fatura.'
                  : 'Pagamento confirmado.',
            ),
            behavior: SnackBarBehavior.floating,
          ),
        );
      return;
    }
    final balanceCards = isIncome
        ? const <CreditCardModel>[]
        : await controller.eligibleBalanceCards(widget.wallet);
    var selectedSource =
        balanceCards.any(
          (card) => card.id == entry.transaction?.paymentSourceId,
        )
        ? entry.transaction!.paymentSourceId!
        : '__wallet__';
    if (!mounted) return;
    final confirmedSource = await showDialog<String>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          title: Text(
            isIncome ? 'Confirmar recebimento' : 'Confirmar pagamento',
          ),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                isIncome
                    ? 'O valor será creditado na carteira vinculada.'
                    : 'Selecione de onde saiu o dinheiro.',
              ),
              if (!isIncome) ...[
                const SizedBox(height: 12),
                DropdownButtonFormField<String>(
                  initialValue: selectedSource,
                  decoration: const InputDecoration(
                    labelText: 'Origem financeira',
                  ),
                  items: [
                    const DropdownMenuItem(
                      value: '__wallet__',
                      child: Text('Carteira bancária vinculada'),
                    ),
                    for (final card in balanceCards)
                      DropdownMenuItem(
                        value: card.id,
                        child: Text('${card.name} · saldo/benefício'),
                      ),
                  ],
                  onChanged: (value) {
                    if (value != null) {
                      setDialogState(() => selectedSource = value);
                    }
                  },
                ),
              ],
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('Cancelar'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialogContext, selectedSource),
              child: Text(isIncome ? 'Recebi' : 'Paguei'),
            ),
          ],
        ),
      ),
    );

    if (confirmedSource == null || !mounted) return;
    final balanceCard = confirmedSource == '__wallet__'
        ? null
        : balanceCards.where((card) => card.id == confirmedSource).firstOrNull;

    final settled = await controller.settleEntry(
      entry: entry,
      transactionWallet: widget.wallet,
      balanceCard: balanceCard,
    );

    if (!mounted) return;

    final message = settled
        ? (isIncome ? 'Recebimento confirmado.' : 'Pagamento confirmado.')
        : controller.errorMessage ?? 'Não foi possível confirmar.';

    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(content: Text(message), behavior: SnackBarBehavior.floating),
      );
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: controller,
      builder: (context, _) {
        final selectedDay = controller.selectedDay ?? DateTime.now();
        final visibleEntries = _entriesForContext(controller.visibleEntries);
        final dayNet = visibleEntries.fold<double>(
          0,
          (total, entry) =>
              total + (entry.isIncome ? entry.value : -entry.value),
        );

        return Scaffold(
          backgroundColor: DuoColors.background,
          appBar: AppBar(
            backgroundColor: DuoColors.background,
            surfaceTintColor: Colors.transparent,
            leading: IconButton(
              onPressed: () => Navigator.maybePop(context),
              tooltip: 'Voltar',
              icon: const Icon(Icons.arrow_back_rounded),
            ),
            titleSpacing: 4,
            title: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  _pageTitle,
                  style: TextStyle(
                    color: DuoColors.textPrimary,
                    fontWeight: FontWeight.w900,
                    fontSize: 20,
                  ),
                ),
                Text(
                  _pageSubtitle,
                  style: TextStyle(
                    color: DuoColors.textSecondary,
                    fontSize: 10,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ],
            ),
            actions: [
              Padding(
                padding: const EdgeInsets.only(right: 10),
                child: IconButton.filled(
                  tooltip: 'Nova movimentação',
                  onPressed: () {},
                  style: IconButton.styleFrom(
                    backgroundColor: DuoColors.primary.withValues(alpha: .22),
                    foregroundColor: DuoColors.primaryLight,
                  ),
                  icon: const Icon(Icons.add_rounded),
                ),
              ),
            ],
          ),
          body: controller.isLoading
              ? const Center(
                  child: CircularProgressIndicator(color: DuoColors.primary),
                )
              : RefreshIndicator(
                  color: DuoColors.primary,
                  onRefresh: () => controller.load(
                    wallet: widget.wallet,
                    transactions: widget.transactions,
                    reloadTransactions: true,
                  ),
                  child: ListView(
                    key: const ValueKey('financial-calendar-scroll'),
                    padding: const EdgeInsets.fromLTRB(12, 6, 12, 18),
                    children: [
                      _ProjectionCard(
                        currentBalance: controller.projection.currentBalance,
                        projectedBalance:
                            controller.projection.projectedBalance,
                        income: controller.projection.projectedIncome,
                        expense: controller.projection.projectedExpense,
                        formatMoney: _formatMoney,
                        showValues: _showValues,
                        onToggleValues: () {
                          setState(() => _showValues = !_showValues);
                        },
                      ),
                      const SizedBox(height: 10),
                      _CalendarFilters(
                        selected: _filter,
                        label: _filterLabel,
                        onChanged: (value) => setState(() => _filter = value),
                      ),
                      const SizedBox(height: 10),
                      _CalendarPanel(
                        monthLabel: _monthLabel(controller.selectedMonth),
                        month: controller.selectedMonth,
                        entries: _entriesForContext(controller.monthEntries),
                        selectedDay: controller.selectedDay,
                        entryColor: _entryColor,
                        onPrevious: () =>
                            controller.previousMonth(wallet: widget.wallet),
                        onNext: () =>
                            controller.nextMonth(wallet: widget.wallet),
                        onDaySelected: controller.selectDay,
                      ),
                      const SizedBox(height: 10),
                      _DayPanel(
                        title: _selectedDayLabel(selectedDay),
                        entries: visibleEntries,
                        dayNet: dayNet,
                        formatMoney: _formatMoney,
                        entryLabel: _entryLabel,
                        entryColor: _entryColor,
                        entryIcon: _entryIcon,
                        isSettling: controller.isSettling,
                        onSettle: _settleEntry,
                        expandedEntryId: _expandedEntryId,
                        entryId: _entryId,
                        transactionFor: _transactionFor,
                        onToggle: _toggleEntry,
                        onEdit: _editEntry,
                        memberNames: _memberNames,
                        wallet: widget.wallet,
                        errorMessage: controller.errorMessage,
                        emptyMessage: _obligationsMode
                            ? 'Nenhuma obrigação financeira neste período.'
                            : 'Nenhuma movimentação financeira neste dia.',
                        onShowMonth: controller.selectedDay == null
                            ? null
                            : controller.clearDaySelection,
                      ),
                      const SizedBox(height: 10),
                      const _Legend(),
                    ],
                  ),
                ),
          bottomNavigationBar: _CalendarBottomNav(onAdd: widget.onAdd),
        );
      },
    );
  }
}

class _ProjectionCard extends StatelessWidget {
  final double currentBalance;
  final double projectedBalance;
  final double income;
  final double expense;
  final String Function(double) formatMoney;
  final bool showValues;
  final VoidCallback onToggleValues;

  const _ProjectionCard({
    required this.currentBalance,
    required this.projectedBalance,
    required this.income,
    required this.expense,
    required this.formatMoney,
    required this.showValues,
    required this.onToggleValues,
  });

  @override
  Widget build(BuildContext context) {
    final difference = projectedBalance - currentBalance;
    final positive = difference >= 0;
    final differenceColor = showValues
        ? OrbitHomeTokens.balanceColor(difference)
        : OrbitHomeTokens.muted;

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        gradient: DuoColors.heroGradient,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: DuoColors.border),
        boxShadow: DuoColors.softShadow,
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    const Text(
                      'Saldo previsto',
                      style: TextStyle(
                        color: DuoColors.textSecondary,
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(width: 5),
                    InkWell(
                      onTap: onToggleValues,
                      borderRadius: BorderRadius.circular(20),
                      child: Padding(
                        padding: const EdgeInsets.all(3),
                        child: Icon(
                          showValues
                              ? Icons.visibility_outlined
                              : Icons.visibility_off_outlined,
                          size: 13,
                          color: DuoColors.textHint,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 5),
                Text(
                  formatMoney(projectedBalance),
                  style: TextStyle(
                    color: showValues
                        ? OrbitHomeTokens.balanceColor(projectedBalance)
                        : OrbitHomeTokens.muted,
                    fontSize: 24,
                    fontWeight: FontWeight.w900,
                    letterSpacing: -.7,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  'até o fim do mês',
                  style: const TextStyle(
                    color: DuoColors.textSecondary,
                    fontSize: 10,
                  ),
                ),
                const SizedBox(height: 12),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 5,
                  ),
                  decoration: BoxDecoration(
                    color: differenceColor.withValues(alpha: .1),
                    borderRadius: BorderRadius.circular(20),
                  ),
                  child: Text(
                    '${positive ? '↑' : '↓'} ${formatMoney(difference.abs())} desde hoje',
                    style: TextStyle(
                      color: differenceColor,
                      fontSize: 10,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ],
            ),
          ),
          SizedBox(
            width: 145,
            height: 82,
            child: CustomPaint(
              painter: _ProjectionTrendPainter(
                positive: positive,
                magnitude: (income + expense).abs(),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _ProjectionTrendPainter extends CustomPainter {
  final bool positive;
  final double magnitude;

  const _ProjectionTrendPainter({
    required this.positive,
    required this.magnitude,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final line = Paint()
      ..color = DuoColors.primaryLight
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.5;
    final fill = Paint()
      ..shader = LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [
          DuoColors.primary.withValues(alpha: .2),
          DuoColors.primary.withValues(alpha: 0),
        ],
      ).createShader(Offset.zero & size)
      ..style = PaintingStyle.fill;

    final mid = size.height * .55;
    final amplitude = magnitude <= 0 ? 6.0 : 14.0;
    final path = Path()..moveTo(0, mid + (positive ? amplitude : -amplitude));
    path.cubicTo(
      size.width * .22,
      mid + 12,
      size.width * .36,
      mid - 2,
      size.width * .50,
      mid + 1,
    );
    path.cubicTo(
      size.width * .66,
      mid + 7,
      size.width * .78,
      mid - 14,
      size.width,
      mid - (positive ? amplitude : -amplitude),
    );
    final area = Path.from(path)
      ..lineTo(size.width, size.height)
      ..lineTo(0, size.height)
      ..close();
    canvas.drawPath(area, fill);
    canvas.drawPath(path, line);
  }

  @override
  bool shouldRepaint(covariant _ProjectionTrendPainter oldDelegate) {
    return oldDelegate.positive != positive ||
        oldDelegate.magnitude != magnitude;
  }
}

class _CalendarFilters extends StatelessWidget {
  final FinancialCalendarFilter selected;
  final String Function(FinancialCalendarFilter) label;
  final ValueChanged<FinancialCalendarFilter> onChanged;

  const _CalendarFilters({
    required this.selected,
    required this.label,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        children: [
          for (final filter in FinancialCalendarFilter.values) ...[
            ChoiceChip(
              key: ValueKey('calendar-filter-${filter.name}'),
              label: Text(label(filter)),
              selected: selected == filter,
              onSelected: (_) => onChanged(filter),
            ),
            const SizedBox(width: 6),
          ],
        ],
      ),
    );
  }
}

class _CalendarPanel extends StatelessWidget {
  final String monthLabel;
  final DateTime month;
  final List<FinancialCalendarEntry> entries;
  final DateTime? selectedDay;
  final Color Function(FinancialCalendarEntry) entryColor;
  final VoidCallback onPrevious;
  final VoidCallback onNext;
  final ValueChanged<DateTime> onDaySelected;

  const _CalendarPanel({
    required this.monthLabel,
    required this.month,
    required this.entries,
    required this.selectedDay,
    required this.entryColor,
    required this.onPrevious,
    required this.onNext,
    required this.onDaySelected,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 11, 12, 13),
      decoration: BoxDecoration(
        gradient: DuoColors.cardGradient,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: DuoColors.border),
        boxShadow: DuoColors.softShadow,
      ),
      child: Column(
        children: [
          Row(
            children: [
              _RoundArrow(icon: Icons.chevron_left_rounded, onTap: onPrevious),
              Expanded(
                child: Text(
                  monthLabel,
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    color: DuoColors.textPrimary,
                    fontWeight: FontWeight.w800,
                    fontSize: 16,
                  ),
                ),
              ),
              _RoundArrow(icon: Icons.chevron_right_rounded, onTap: onNext),
            ],
          ),
          const SizedBox(height: 10),
          _CalendarGrid(
            month: month,
            entries: entries,
            selectedDay: selectedDay,
            entryColor: entryColor,
            onDaySelected: onDaySelected,
          ),
        ],
      ),
    );
  }
}

class _RoundArrow extends StatelessWidget {
  final IconData icon;
  final VoidCallback onTap;

  const _RoundArrow({required this.icon, required this.onTap});

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(20),
      child: Container(
        width: 40,
        height: 40,
        decoration: BoxDecoration(
          color: DuoColors.surfaceLight.withValues(alpha: .8),
          borderRadius: BorderRadius.circular(20),
        ),
        child: Icon(icon, size: 22, color: DuoColors.textPrimary),
      ),
    );
  }
}

class _CalendarGrid extends StatelessWidget {
  final DateTime month;
  final List<FinancialCalendarEntry> entries;
  final DateTime? selectedDay;
  final Color Function(FinancialCalendarEntry) entryColor;
  final ValueChanged<DateTime> onDaySelected;

  const _CalendarGrid({
    required this.month,
    required this.entries,
    required this.selectedDay,
    required this.entryColor,
    required this.onDaySelected,
  });

  @override
  Widget build(BuildContext context) {
    const weekDays = ['SEG', 'TER', 'QUA', 'QUI', 'SEX', 'SÁB', 'DOM'];
    final firstDay = DateTime(month.year, month.month);
    final daysInMonth = DateTime(month.year, month.month + 1, 0).day;
    final leading = firstDay.weekday - 1;
    final previousMonthDays = DateTime(month.year, month.month, 0).day;
    final totalCells = ((leading + daysInMonth + 6) ~/ 7) * 7;

    return Column(
      children: [
        Row(
          children: weekDays
              .map(
                (day) => Expanded(
                  child: Text(
                    day,
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                      color: DuoColors.textHint,
                      fontSize: 9,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              )
              .toList(growable: false),
        ),
        const SizedBox(height: 6),
        for (var row = 0; row < totalCells ~/ 7; row++)
          Row(
            children: List.generate(7, (column) {
              final index = row * 7 + column;
              final relativeDay = index - leading + 1;
              final isCurrentMonth =
                  relativeDay >= 1 && relativeDay <= daysInMonth;
              final displayDay = relativeDay < 1
                  ? previousMonthDays + relativeDay
                  : relativeDay > daysInMonth
                  ? relativeDay - daysInMonth
                  : relativeDay;
              final date = relativeDay < 1
                  ? DateTime(month.year, month.month - 1, displayDay)
                  : relativeDay > daysInMonth
                  ? DateTime(month.year, month.month + 1, displayDay)
                  : DateTime(month.year, month.month, displayDay);
              final dayEntries = entries.where(
                (entry) =>
                    entry.date.year == date.year &&
                    entry.date.month == date.month &&
                    entry.date.day == date.day,
              );
              final colors = <Color>[];
              for (final entry in dayEntries) {
                final color = entryColor(entry);
                if (!colors.contains(color) && colors.length < 4)
                  colors.add(color);
              }
              final selected =
                  selectedDay?.year == date.year &&
                  selectedDay?.month == date.month &&
                  selectedDay?.day == date.day;

              return Expanded(
                child: InkWell(
                  onTap: isCurrentMonth ? () => onDaySelected(date) : null,
                  borderRadius: BorderRadius.circular(14),
                  child: Container(
                    height: 50,
                    margin: const EdgeInsets.all(1),
                    decoration: BoxDecoration(
                      color: selected ? DuoColors.primary : Colors.transparent,
                      borderRadius: BorderRadius.circular(18),
                    ),
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Text(
                          '$displayDay',
                          style: TextStyle(
                            color: isCurrentMonth
                                ? DuoColors.textPrimary
                                : DuoColors.textHint.withValues(alpha: .45),
                            fontSize: 15,
                            fontWeight: selected
                                ? FontWeight.w900
                                : FontWeight.w600,
                          ),
                        ),
                        const SizedBox(height: 5),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            for (var i = 0; i < colors.length; i++) ...[
                              if (i > 0) const SizedBox(width: 2),
                              _CalendarDot(color: colors[i]),
                            ],
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
              );
            }),
          ),
      ],
    );
  }
}

class _CalendarDot extends StatelessWidget {
  final Color color;

  const _CalendarDot({required this.color});

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 6,
      height: 6,
      decoration: BoxDecoration(color: color, shape: BoxShape.circle),
    );
  }
}

class _DayPanel extends StatelessWidget {
  final String title;
  final List<FinancialCalendarEntry> entries;
  final double dayNet;
  final String Function(double) formatMoney;
  final String Function(FinancialCalendarEntry) entryLabel;
  final Color Function(FinancialCalendarEntry) entryColor;
  final IconData Function(FinancialCalendarEntry) entryIcon;
  final bool isSettling;
  final Future<void> Function(FinancialCalendarEntry) onSettle;
  final String? expandedEntryId;
  final String Function(FinancialCalendarEntry) entryId;
  final TransactionModel? Function(FinancialCalendarEntry) transactionFor;
  final ValueChanged<FinancialCalendarEntry> onToggle;
  final Future<void> Function(FinancialCalendarEntry) onEdit;
  final Map<String, UserProfileSummary> memberNames;
  final WalletModel wallet;
  final String? errorMessage;
  final String emptyMessage;
  final VoidCallback? onShowMonth;

  const _DayPanel({
    required this.title,
    required this.entries,
    required this.dayNet,
    required this.formatMoney,
    required this.entryLabel,
    required this.entryColor,
    required this.entryIcon,
    required this.isSettling,
    required this.onSettle,
    required this.expandedEntryId,
    required this.entryId,
    required this.transactionFor,
    required this.onToggle,
    required this.onEdit,
    required this.memberNames,
    required this.wallet,
    required this.errorMessage,
    required this.emptyMessage,
    required this.onShowMonth,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        gradient: DuoColors.cardGradient,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: DuoColors.border),
        boxShadow: DuoColors.softShadow,
      ),
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 12, 14, 10),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    title,
                    style: const TextStyle(
                      color: DuoColors.textPrimary,
                      fontSize: 14,
                      fontWeight: FontWeight.w900,
                    ),
                  ),
                ),
                Text(
                  '${entries.length} ${entries.length == 1 ? 'item' : 'itens'} · ${formatMoney(dayNet.abs())} previstos',
                  style: const TextStyle(
                    color: DuoColors.textSecondary,
                    fontSize: 9,
                  ),
                ),
              ],
            ),
          ),
          const Divider(height: 1, color: DuoColors.divider),
          if (errorMessage != null)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
              child: Text(
                errorMessage!,
                style: const TextStyle(color: DuoColors.error),
              ),
            )
          else if (entries.isEmpty)
            Padding(
              padding: const EdgeInsets.all(18),
              child: Text(
                emptyMessage,
                style: const TextStyle(
                  color: DuoColors.textSecondary,
                  fontSize: 11,
                ),
              ),
            )
          else
            for (final indexedEntry in entries.indexed) ...[
              Builder(
                builder: (context) {
                  final entry = indexedEntry.$2;
                  final id = entryId(entry);
                  final expanded = expandedEntryId == id;
                  final transaction = transactionFor(entry);
                  return Column(
                    children: [
                      _EntryRow(
                        entry: entry,
                        label: entryLabel(entry),
                        color: entryColor(entry),
                        icon: entryIcon(entry),
                        formattedValue: formatMoney(entry.value),
                        isSettling: isSettling,
                        onSettle:
                            entry.isProjected &&
                                (entry.kind ==
                                        FinancialCalendarEntryKind.recurring ||
                                    entry.transaction?.isFinanciallyPending ==
                                        true)
                            ? () => onSettle(entry)
                            : null,
                        onOpenDetail: entry.transaction == null
                            ? null
                            : () => onToggle(entry),
                        expanded: expanded,
                      ),
                      if (expanded && transaction != null)
                        _ExpandedTransactionCard(
                          key: ValueKey('calendar-expanded-$id'),
                          transaction: transaction,
                          wallet: wallet,
                          memberNames: memberNames,
                          onPay:
                              transaction.isFinanciallyPending &&
                                  transaction.type != 'income'
                              ? () => onSettle(entry)
                              : null,
                          onEdit: () => onEdit(entry),
                        ),
                    ],
                  );
                },
              ),
              if (indexedEntry.$1 != entries.length - 1)
                const Divider(height: 1, indent: 52, color: DuoColors.divider),
            ],
          if (onShowMonth != null) ...[
            const Divider(height: 1, color: DuoColors.divider),
            TextButton(
              onPressed: onShowMonth,
              child: const Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Text('Ver todos os itens do mês'),
                  SizedBox(width: 4),
                  Icon(Icons.chevron_right_rounded, size: 18),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _EntryRow extends StatelessWidget {
  final FinancialCalendarEntry entry;
  final String label;
  final Color color;
  final IconData icon;
  final String formattedValue;
  final bool isSettling;
  final VoidCallback? onSettle;
  final VoidCallback? onOpenDetail;
  final bool expanded;

  const _EntryRow({
    required this.entry,
    required this.label,
    required this.color,
    required this.icon,
    required this.formattedValue,
    required this.isSettling,
    required this.onSettle,
    required this.onOpenDetail,
    required this.expanded,
  });

  String get _temporalLabel {
    final settledAt = entry.transaction?.financialSettledAt;
    if (entry.transaction?.isFinanciallySettled == true && settledAt != null) {
      return 'Efetivada em ${DateFormat('dd/MM às HH:mm').format(localTransactionTimestamp(settledAt))}';
    }
    return entry.financialStatusLabel;
  }

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: isSettling ? null : onOpenDetail ?? onSettle,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        child: Row(
          children: [
            Container(
              width: 38,
              height: 38,
              decoration: BoxDecoration(
                color: color.withValues(alpha: .16),
                shape: BoxShape.circle,
              ),
              child: Icon(icon, color: color, size: 18),
            ),
            const SizedBox(width: 8),
            SizedBox(
              width: 38,
              child: Text(
                DateFormat('HH:mm').format(entry.date),
                style: const TextStyle(color: DuoColors.textHint, fontSize: 9),
              ),
            ),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    entry.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: DuoColors.textPrimary,
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    _temporalLabel,
                    style: const TextStyle(
                      color: DuoColors.textSecondary,
                      fontSize: 9,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 6),
            Column(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 6,
                    vertical: 2,
                  ),
                  decoration: BoxDecoration(
                    color: color.withValues(alpha: .12),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Text(
                    label,
                    style: TextStyle(
                      color: color,
                      fontSize: 8,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  '${entry.isIncome ? '+' : '-'} $formattedValue',
                  style: TextStyle(
                    color: entry.isIncome
                        ? OrbitHomeTokens.income
                        : OrbitHomeTokens.red,
                    fontSize: 10,
                    fontWeight: FontWeight.w900,
                  ),
                ),
              ],
            ),
            const SizedBox(width: 2),
            Icon(
              expanded
                  ? Icons.keyboard_arrow_up_rounded
                  : Icons.keyboard_arrow_down_rounded,
              color: DuoColors.textHint,
              size: 16,
            ),
          ],
        ),
      ),
    );
  }
}

class _ExpandedTransactionCard extends StatelessWidget {
  const _ExpandedTransactionCard({
    super.key,
    required this.transaction,
    required this.wallet,
    required this.memberNames,
    required this.onPay,
    required this.onEdit,
  });

  final TransactionModel transaction;
  final WalletModel wallet;
  final Map<String, UserProfileSummary> memberNames;
  final VoidCallback? onPay;
  final Future<void> Function() onEdit;

  String _memberLabel(String? id, String fallback) {
    final normalized = id?.trim() ?? '';
    if (normalized.isEmpty) return fallback;
    return memberNames[normalized]?.displayName ?? 'Membro não identificado';
  }

  String _date(DateTime? value) =>
      value == null ? 'Não informado' : DateFormat('dd/MM/yyyy').format(value);

  @override
  Widget build(BuildContext context) {
    final responsibleId = transaction.isFinanciallySettled
        ? transaction.paidByMemberId
        : transaction.plannedPayerMemberId;
    final responsibleLabel = transaction.isFinanciallySettled
        ? 'Quem pagou'
        : 'Responsável previsto';
    return Container(
      key: const ValueKey('calendar-compact-detail'),
      margin: const EdgeInsets.fromLTRB(12, 0, 12, 12),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: DuoColors.surfaceLight.withValues(alpha: .72),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: DuoColors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            transaction.description,
            style: const TextStyle(
              color: DuoColors.textPrimary,
              fontSize: 14,
              fontWeight: FontWeight.w800,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            NumberFormat.currency(
              locale: 'pt_BR',
              symbol: 'R\$',
            ).format(transaction.value),
            style: TextStyle(
              color: transaction.type == 'income'
                  ? OrbitHomeTokens.income
                  : OrbitHomeTokens.red,
              fontSize: 20,
              fontWeight: FontWeight.w900,
            ),
          ),
          const SizedBox(height: 12),
          _CompactFact(
            label: 'Status',
            value: transaction.financialStatusLabel,
          ),
          _CompactFact(
            label: 'Contexto',
            value: wallet.isShared ? 'Nós' : 'Eu',
          ),
          _CompactFact(label: 'Carteira', value: wallet.name),
          _CompactFact(
            label: responsibleLabel,
            value: _memberLabel(responsibleId, 'Não definido'),
          ),
          _CompactFact(label: 'Vencimento', value: _date(transaction.dueDate)),
          _CompactFact(
            label: 'Cadastrada por',
            value: _memberLabel(
              transaction.createdByUserId,
              'Autoria não informada',
            ),
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: FilledButton.icon(
                  key: const ValueKey('calendar-pay-transaction'),
                  onPressed: onPay,
                  icon: const Icon(Icons.payments_outlined, size: 18),
                  label: const Text('Pagar'),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: OutlinedButton.icon(
                  key: const ValueKey('calendar-edit-transaction'),
                  onPressed: () {
                    onEdit();
                  },
                  icon: const Icon(Icons.edit_outlined, size: 18),
                  label: const Text('Editar'),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _CompactFact extends StatelessWidget {
  const _CompactFact({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 4),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          child: Text(
            label,
            style: const TextStyle(
              color: DuoColors.textSecondary,
              fontSize: 10,
            ),
          ),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Text(
            value,
            textAlign: TextAlign.end,
            style: const TextStyle(
              color: DuoColors.textPrimary,
              fontSize: 10,
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
      ],
    ),
  );
}

class _Legend extends StatelessWidget {
  const _Legend();

  @override
  Widget build(BuildContext context) {
    const items = [
      ('Receitas', OrbitHomeTokens.income),
      ('Despesas', OrbitHomeTokens.red),
      ('Faturas', Color(0xFFFFA726)),
      ('Recorrências', Color(0xFF9B6CFF)),
      ('Parcelas', Color(0xFF4AA3FF)),
    ];

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: DuoColors.surface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: DuoColors.border),
      ),
      child: Wrap(
        alignment: WrapAlignment.spaceBetween,
        runSpacing: 6,
        spacing: 8,
        children: [
          for (final item in items)
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                _CalendarDot(color: item.$2),
                const SizedBox(width: 4),
                Text(
                  item.$1,
                  style: const TextStyle(
                    color: DuoColors.textSecondary,
                    fontSize: 9,
                  ),
                ),
              ],
            ),
        ],
      ),
    );
  }
}

class _CalendarBottomNav extends StatelessWidget {
  final VoidCallback? onAdd;

  const _CalendarBottomNav({this.onAdd});

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      top: false,
      child: Container(
        decoration: const BoxDecoration(
          color: DuoColors.surface,
          border: Border(top: BorderSide(color: DuoColors.border)),
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.spaceAround,
          children: [
            const _NavItem(icon: Icons.home_outlined, label: 'Início'),
            const _NavItem(icon: Icons.swap_horiz_rounded, label: 'Transações'),
            OrbitHomeCreateButton(onTap: onAdd),
            const _NavItem(
              icon: Icons.calendar_month_rounded,
              label: 'Calendário',
              selected: true,
            ),
            const _NavItem(icon: Icons.bar_chart_rounded, label: 'Relatórios'),
          ],
        ),
      ),
    );
  }
}

class _NavItem extends StatelessWidget {
  final IconData icon;
  final String label;
  final bool selected;

  const _NavItem({
    required this.icon,
    required this.label,
    this.selected = false,
  });

  @override
  Widget build(BuildContext context) {
    final color = selected ? DuoColors.primaryLight : DuoColors.textHint;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, color: color, size: 20),
          const SizedBox(height: 2),
          Text(
            label,
            style: TextStyle(
              color: color,
              fontSize: 8,
              fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
            ),
          ),
        ],
      ),
    );
  }
}
