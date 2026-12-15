import 'package:flutter/material.dart';

import '../../../../core/design_system/duo_colors.dart';
import '../../domain/models/household_task.dart';
import '../../domain/models/household_task_event.dart';
import '../../domain/services/household_scope_id.dart';
import '../controllers/household_routines_controller.dart';
import '../widgets/routines_context_menu.dart';

class HouseholdTaskDetailPage extends StatelessWidget {
  final HouseholdTask task;
  final HouseholdRoutinesController controller;
  final String currentUserId;
  final Future<void> Function()? onEdit;
  final Future<void> Function()? onCancel;
  final Future<void> Function()? onRemind;
  final Future<void> Function()? onReopen;

  const HouseholdTaskDetailPage({
    super.key,
    required this.task,
    required this.controller,
    required this.currentUserId,
    this.onEdit,
    this.onCancel,
    this.onRemind,
    this.onReopen,
  });

  bool get _isShared => task.scope == HouseholdTaskScope.shared;

  String? get _partnerId {
    if (!_isShared) return null;
    final sender = currentUserId.trim();
    final assigned = task.assigneeId?.trim();
    if (assigned != null && assigned.isNotEmpty && assigned != sender) {
      return assigned;
    }
    for (final member in HouseholdScopeId.members(task.scopeId)) {
      if (member != sender) return member;
    }
    return null;
  }

  bool get _canDelete =>
      controller.canDeleteTask(task: task, currentUserId: currentUserId);

  Future<void> _deleteTask(BuildContext context) async {
    final deleted = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (_) => _DeleteTaskDialog(
        task: task,
        controller: controller,
        currentUserId: currentUserId,
      ),
    );
    if (deleted == true && context.mounted) Navigator.pop(context);
  }

  String get _scopeLabel => _isShared ? 'Compartilhada' : 'Pessoal';

  String? get _assigneeName {
    final id = task.assigneeId;
    if (id == null || id.trim().isEmpty) return null;
    return controller.memberName(id, currentUserId: currentUserId);
  }

  String? get _frequencyLabel {
    final days = task.repeatEveryDays;
    if (days == null || days <= 0) return 'Uma vez';
    if (days == 1) return 'Todos os dias';
    if (days == 7 && task.dueAt != null) {
      return 'Toda ${_weekdayLabel(task.dueAt!)}';
    }
    return 'A cada $days dias';
  }

  String? get _dateLabel => task.dueAt == null ? null : _timeLabel(task.dueAt!);

  String get _taskCategoryLabel {
    final category = task.taskCategory?.trim();
    if (category != null && category.isNotEmpty) return category;
    final listId = task.listId;
    if (listId == null || listId.trim().isEmpty) return 'Não definida';
    for (final list in controller.lists) {
      if (list.id == listId) return list.name.trim();
    }
    return 'Não definida';
  }

  String get _reminderLabel {
    final minutes = task.reminderMinutesBefore;
    final dueAt = task.dueAt;
    if (minutes == null || minutes <= 0 || dueAt == null) return 'Sem lembrete';
    final reminderAt = dueAt.subtract(Duration(minutes: minutes));
    return '${_timeLabel(reminderAt)} (${_durationBeforeLabel(minutes)})';
  }

  String? _memberNameFor(String? id) {
    if (id == null || id.trim().isEmpty) return null;
    return controller.memberName(id, currentUserId: currentUserId);
  }

  @override
  Widget build(BuildContext context) {
    final canRemindPartner =
        _isShared && task.isPending && _partnerId != null && onRemind != null;

    return Scaffold(
      backgroundColor: DuoColors.orbitBackground,
      body: SafeArea(
        child: Column(
          children: [
            _DetailHeader(
              onEdit: onEdit,
              onCancel: onCancel,
              onDelete: _canDelete ? () => _deleteTask(context) : null,
              onReopen: onReopen,
            ),
            Expanded(
              child: ListView(
                padding: const EdgeInsets.fromLTRB(20, 12, 20, 24),
                children: [
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Container(
                        width: 58,
                        height: 58,
                        decoration: BoxDecoration(
                          color: DuoColors.success.withValues(alpha: .14),
                          borderRadius: BorderRadius.circular(16),
                          border: Border.all(
                            color: DuoColors.success.withValues(alpha: .26),
                          ),
                        ),
                        child: Icon(
                          task.isCompleted
                              ? Icons.task_alt_rounded
                              : task.isRecurring
                              ? Icons.repeat_rounded
                              : Icons.checklist_rounded,
                          color: DuoColors.success,
                          size: 31,
                        ),
                      ),
                      const SizedBox(width: 13),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            _StatusPill(
                              label: _scopeLabel,
                              color: _isShared
                                  ? DuoColors.success
                                  : DuoColors.orbitAccent,
                            ),
                            const SizedBox(height: 6),
                            Text(
                              task.title,
                              style: TextStyle(
                                color: task.isCompleted
                                    ? DuoColors.orbitTextSecondary
                                    : DuoColors.orbitTextPrimary,
                                fontSize: 24,
                                height: 1.08,
                                fontWeight: FontWeight.w800,
                                decoration: task.isCompleted
                                    ? TextDecoration.lineThrough
                                    : null,
                              ),
                            ),
                            if (task.notes?.trim().isNotEmpty == true) ...[
                              const SizedBox(height: 5),
                              Text(
                                task.notes!.trim(),
                                style: const TextStyle(
                                  color: DuoColors.orbitTextSecondary,
                                  fontSize: 14,
                                  height: 1.38,
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 18),
                  _TaskAttributes(
                    assigneeName: _assigneeName,
                    assigneeAvatar:
                        _isShared &&
                            task.assigneeId != null &&
                            _assigneeName != null
                        ? _ResolvedMemberAvatar(
                            name: _assigneeName!,
                            photoUrl: controller.memberPhotoUrl(
                              task.assigneeId!,
                            ),
                          )
                        : null,
                    frequencyLabel: _frequencyLabel,
                    dateLabel: _dateLabel,
                    taskCategoryLabel: _taskCategoryLabel,
                    reminderLabel: _reminderLabel,
                  ),
                  const SizedBox(height: 14),
                  _FollowUpCard(
                    completedAt: task.completedAt,
                    completedName: _memberNameFor(task.completedByUserId),
                    completedPhotoUrl: task.completedByUserId == null
                        ? null
                        : controller.memberPhotoUrl(task.completedByUserId!),
                    remindedAt: task.lastRemindedAt,
                    remindedName: _memberNameFor(task.lastRemindedByUserId),
                    remindedPhotoUrl: task.lastRemindedByUserId == null
                        ? null
                        : controller.memberPhotoUrl(task.lastRemindedByUserId!),
                    canRemindPartner: canRemindPartner,
                    onRemind: onRemind,
                  ),
                  _ReopenHistory(
                    controller: controller,
                    task: task,
                    memberName: _memberNameFor,
                  ),
                  if (task.isPending && !task.isManuallyMarkedOverdue) ...[
                    const SizedBox(height: 12),
                    _OverdueAction(
                      onTap: () async => controller.markTaskOverdue(task.id),
                    ),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _DetailHeader extends StatelessWidget {
  final Future<void> Function()? onEdit;
  final Future<void> Function()? onCancel;
  final Future<void> Function()? onDelete;
  final Future<void> Function()? onReopen;

  const _DetailHeader({
    required this.onEdit,
    required this.onCancel,
    required this.onDelete,
    this.onReopen,
  });

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(8, 4, 8, 4),
    child: Row(
      children: [
        IconButton(
          tooltip: 'Voltar',
          onPressed: () => Navigator.pop(context),
          icon: const Icon(Icons.arrow_back_rounded, size: 22),
        ),
        const Spacer(),
        if (onEdit != null ||
            onCancel != null ||
            onDelete != null ||
            onReopen != null)
          RoutinesContextMenu(
            tooltip: 'Mais opções',
            onSelected: (value) async {
              if (value == 'edit' && onEdit != null) await onEdit!();
              if (value == 'cancel' && onCancel != null) {
                await onCancel!();
                if (context.mounted) Navigator.pop(context);
              }
              if (value == 'delete' && onDelete != null) await onDelete!();
              if (value == 'reopen' && onReopen != null && context.mounted) {
                final confirmed = await _confirmReopen(context);
                if (confirmed && context.mounted) {
                  await onReopen!();
                  if (context.mounted) Navigator.pop(context);
                }
              }
            },
            items: [
              if (onReopen != null)
                const PopupMenuItem(
                  value: 'reopen',
                  child: ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: Icon(Icons.replay_rounded),
                    title: Text('Reabrir tarefa'),
                  ),
                ),
              if (onEdit != null)
                const PopupMenuItem(
                  value: 'edit',
                  child: ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: Icon(Icons.edit_outlined),
                    title: Text('Editar tarefa'),
                  ),
                ),
              if (onCancel != null)
                const PopupMenuItem(
                  value: 'cancel',
                  child: ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: Icon(Icons.block_rounded),
                    title: Text('Cancelar tarefa'),
                  ),
                ),
              if (onDelete != null)
                const PopupMenuItem(
                  value: 'delete',
                  child: ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: Icon(
                      Icons.delete_outline_rounded,
                      color: DuoColors.error,
                    ),
                    title: Text(
                      'Excluir tarefa',
                      style: TextStyle(color: DuoColors.error),
                    ),
                  ),
                ),
            ],
          ),
      ],
    ),
  );
}

class _DeleteTaskDialog extends StatefulWidget {
  final HouseholdTask task;
  final HouseholdRoutinesController controller;
  final String currentUserId;

  const _DeleteTaskDialog({
    required this.task,
    required this.controller,
    required this.currentUserId,
  });

  @override
  State<_DeleteTaskDialog> createState() => _DeleteTaskDialogState();
}

class _DeleteTaskDialogState extends State<_DeleteTaskDialog> {
  bool _deleting = false;
  String? _error;

  Future<void> _confirm() async {
    if (_deleting) return;
    setState(() {
      _deleting = true;
      _error = null;
    });
    final deleted = await widget.controller.deleteTask(
      task: widget.task,
      currentUserId: widget.currentUserId,
    );
    if (!mounted) return;
    if (deleted) {
      Navigator.pop(context, true);
    } else {
      setState(() {
        _deleting = false;
        _error =
            widget.controller.errorMessage ??
            'Não foi possível remover a tarefa.';
      });
    }
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !_deleting,
    child: AlertDialog(
      backgroundColor: DuoColors.orbitSurface,
      title: const Text('Excluir tarefa?'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('“${widget.task.title}” será removida definitivamente.'),
          if (widget.task.scope == HouseholdTaskScope.shared) ...[
            const SizedBox(height: 12),
            const Text('A tarefa também será removida para os outros membros.'),
          ],
          if (_error != null) ...[
            const SizedBox(height: 12),
            Text(_error!, style: const TextStyle(color: DuoColors.error)),
          ],
        ],
      ),
      actions: [
        TextButton(
          onPressed: _deleting ? null : () => Navigator.pop(context, false),
          child: const Text('Cancelar'),
        ),
        FilledButton(
          onPressed: _deleting ? null : _confirm,
          style: FilledButton.styleFrom(backgroundColor: DuoColors.error),
          child: Text(_deleting ? 'Excluindo…' : 'Excluir'),
        ),
      ],
    ),
  );
}

class _TaskAttributes extends StatelessWidget {
  final String? assigneeName;
  final Widget? assigneeAvatar;
  final String? frequencyLabel;
  final String? dateLabel;
  final String taskCategoryLabel;
  final String reminderLabel;

  const _TaskAttributes({
    required this.assigneeName,
    required this.assigneeAvatar,
    required this.frequencyLabel,
    required this.dateLabel,
    required this.taskCategoryLabel,
    required this.reminderLabel,
  });

  @override
  Widget build(BuildContext context) {
    final rows = <Widget>[
      if (assigneeName != null)
        _DetailRow(
          icon: Icons.person_outline_rounded,
          label: 'Responsável',
          value: assigneeName!,
          valuePrefix: assigneeAvatar,
        ),
      _DetailRow(
        icon: Icons.repeat_rounded,
        label: 'Frequência',
        value: frequencyLabel ?? 'Uma vez',
      ),
      if (dateLabel != null)
        _DetailRow(
          icon: Icons.schedule_rounded,
          label: 'Horário',
          value: dateLabel!,
        ),
      _DetailRow(
        icon: Icons.home_outlined,
        label: 'Tarefa de',
        value: taskCategoryLabel,
      ),
      _DetailRow(
        icon: Icons.notifications_none_rounded,
        label: 'Lembretes',
        value: reminderLabel,
      ),
    ];

    if (rows.isEmpty) return const SizedBox.shrink();
    return _DetailsCard(children: rows);
  }
}

class _DetailsCard extends StatelessWidget {
  final List<Widget> children;

  const _DetailsCard({required this.children});

  @override
  Widget build(BuildContext context) => Container(
    decoration: BoxDecoration(
      color: DuoColors.orbitCardSurface,
      borderRadius: BorderRadius.circular(16),
      border: Border.all(color: DuoColors.orbitBorder.withValues(alpha: .52)),
    ),
    child: Column(
      children: [
        for (var index = 0; index < children.length; index++) ...[
          children[index],
          if (index < children.length - 1)
            Divider(
              height: 1,
              indent: 43,
              color: DuoColors.orbitBorder.withValues(alpha: .42),
            ),
        ],
      ],
    ),
  );
}

class _DetailRow extends StatelessWidget {
  final IconData icon;
  final String label;
  final String value;
  final Widget? valuePrefix;

  const _DetailRow({
    required this.icon,
    required this.label,
    required this.value,
    this.valuePrefix,
  });

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
    child: Row(
      children: [
        Icon(icon, color: DuoColors.orbitTextSecondary, size: 16),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            label,
            style: const TextStyle(
              color: DuoColors.orbitTextSecondary,
              fontSize: 13,
            ),
          ),
        ),
        Flexible(
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (valuePrefix != null) ...[
                valuePrefix!,
                const SizedBox(width: 7),
              ],
              Flexible(
                child: Text(
                  value,
                  textAlign: TextAlign.right,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: DuoColors.orbitTextPrimary,
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    ),
  );
}

class _ResolvedMemberAvatar extends StatelessWidget {
  final String name;
  final String? photoUrl;

  const _ResolvedMemberAvatar({required this.name, this.photoUrl});

  @override
  Widget build(BuildContext context) {
    final normalizedPhoto = photoUrl?.trim();
    return CircleAvatar(
      radius: 11,
      backgroundColor: DuoColors.orbitAccent.withValues(alpha: .18),
      backgroundImage: normalizedPhoto == null || normalizedPhoto.isEmpty
          ? null
          : NetworkImage(normalizedPhoto),
      child: normalizedPhoto == null || normalizedPhoto.isEmpty
          ? Text(
              name.isEmpty ? '?' : name.characters.first.toUpperCase(),
              style: const TextStyle(
                color: DuoColors.orbitAccent,
                fontSize: 8.5,
                fontWeight: FontWeight.w800,
              ),
            )
          : null,
    );
  }
}

class _FollowUpCard extends StatelessWidget {
  final DateTime? completedAt;
  final String? completedName;
  final String? completedPhotoUrl;
  final DateTime? remindedAt;
  final String? remindedName;
  final String? remindedPhotoUrl;
  final bool canRemindPartner;
  final Future<void> Function()? onRemind;

  const _FollowUpCard({
    required this.completedAt,
    required this.completedName,
    required this.completedPhotoUrl,
    required this.remindedAt,
    required this.remindedName,
    required this.remindedPhotoUrl,
    required this.canRemindPartner,
    required this.onRemind,
  });

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.all(16),
    decoration: BoxDecoration(
      color: DuoColors.orbitCardSurface,
      borderRadius: BorderRadius.circular(16),
      border: Border.all(color: DuoColors.orbitBorder.withValues(alpha: .52)),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text(
          'Acompanhamento',
          style: TextStyle(
            color: DuoColors.orbitTextPrimary,
            fontSize: 15,
            fontWeight: FontWeight.w800,
          ),
        ),
        const SizedBox(height: 11),
        if (completedAt != null || remindedAt != null)
          Row(
            children: [
              if (completedAt != null)
                Expanded(
                  child: _FollowUpEventCard(
                    label: 'Concluída por',
                    personName: completedName ?? 'Membro da casa',
                    photoUrl: completedPhotoUrl,
                    value: _shortEventDate(completedAt!),
                    icon: Icons.check_circle_outline_rounded,
                    color: DuoColors.success,
                  ),
                ),
              if (completedAt != null && remindedAt != null)
                const SizedBox(width: 7),
              if (remindedAt != null)
                Expanded(
                  child: _FollowUpEventCard(
                    label: 'Lembrada por',
                    personName: remindedName ?? 'Membro da casa',
                    photoUrl: remindedPhotoUrl,
                    value: _shortEventDate(remindedAt!),
                    icon: Icons.notifications_none_rounded,
                    color: DuoColors.orbitAccent,
                  ),
                ),
            ],
          )
        else
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 11),
            decoration: BoxDecoration(
              color: DuoColors.orbitBackground.withValues(alpha: .45),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(
                color: DuoColors.orbitBorder.withValues(alpha: .28),
              ),
            ),
            child: const Row(
              children: [
                Icon(
                  Icons.timelapse_rounded,
                  size: 16,
                  color: DuoColors.orbitTextSecondary,
                ),
                SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Nenhuma atualização por enquanto',
                    style: TextStyle(
                      color: DuoColors.orbitTextSecondary,
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ),
          ),
        if (canRemindPartner) ...[
          const SizedBox(height: 9),
          SizedBox(
            width: double.infinity,
            child: Material(
              color: Colors.transparent,
              child: InkWell(
                borderRadius: BorderRadius.circular(9),
                onTap: () async => onRemind!(),
                child: Container(
                  height: 50,
                  decoration: BoxDecoration(
                    color: DuoColors.orbitAccent.withValues(alpha: .22),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(
                      color: DuoColors.orbitAccent.withValues(alpha: .56),
                    ),
                  ),
                  alignment: Alignment.center,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(
                        Icons.notifications_none_rounded,
                        color: DuoColors.orbitTextPrimary,
                        size: 16,
                      ),
                      const SizedBox(width: 7),
                      const Text(
                        'Lembrar parceiro',
                        style: TextStyle(
                          color: DuoColors.orbitTextPrimary,
                          fontSize: 14,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ],
        if (remindedAt != null) ...[
          const SizedBox(height: 10),
          Center(
            child: Wrap(
              alignment: WrapAlignment.center,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                const Tooltip(
                  message: 'Horário do último lembrete enviado.',
                  child: Icon(
                    Icons.info_outline_rounded,
                    size: 13,
                    color: DuoColors.orbitTextSecondary,
                  ),
                ),
                const SizedBox(width: 5),
                Text(
                  'Último lembrete enviado às ${_timeLabel(remindedAt!)}',
                  style: const TextStyle(
                    color: DuoColors.orbitTextSecondary,
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
          ),
        ],
      ],
    ),
  );
}

class _FollowUpEventCard extends StatelessWidget {
  final String label;
  final String personName;
  final String? photoUrl;
  final String value;
  final IconData icon;
  final Color color;

  const _FollowUpEventCard({
    required this.label,
    required this.personName,
    required this.photoUrl,
    required this.value,
    required this.icon,
    required this.color,
  });

  @override
  Widget build(BuildContext context) => Container(
    constraints: const BoxConstraints(minHeight: 98),
    padding: const EdgeInsets.fromLTRB(8, 7, 8, 7),
    decoration: BoxDecoration(
      color: color.withValues(alpha: .1),
      borderRadius: BorderRadius.circular(10),
      border: Border.all(color: color.withValues(alpha: .18)),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(icon, color: color, size: 13),
            const SizedBox(width: 4),
            Expanded(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: color,
                  fontSize: 11,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 5),
        Row(
          children: [
            _ResolvedMemberAvatar(name: personName, photoUrl: photoUrl),
            const SizedBox(width: 6),
            Expanded(
              child: Text(
                personName,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  color: DuoColors.orbitTextPrimary,
                  fontSize: 12,
                  fontWeight: FontWeight.w800,
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        Text(value, style: TextStyle(color: color, fontSize: 11)),
      ],
    ),
  );
}

class _StatusPill extends StatelessWidget {
  final String label;
  final Color color;

  const _StatusPill({required this.label, required this.color});

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
    decoration: BoxDecoration(
      color: color.withValues(alpha: .14),
      borderRadius: BorderRadius.circular(20),
    ),
    child: Text(
      label,
      style: TextStyle(color: color, fontSize: 11, fontWeight: FontWeight.w700),
    ),
  );
}

String _timeLabel(DateTime date) {
  final hour = date.hour.toString().padLeft(2, '0');
  final minute = date.minute.toString().padLeft(2, '0');
  return '$hour:$minute';
}

String _shortEventDate(DateTime value) {
  final date = value.toLocal();
  final day = date.day.toString().padLeft(2, '0');
  final month = date.month.toString().padLeft(2, '0');
  final hour = date.hour.toString().padLeft(2, '0');
  final minute = date.minute.toString().padLeft(2, '0');
  return '$day/$month • $hour:$minute';
}

class _OverdueAction extends StatelessWidget {
  final Future<void> Function() onTap;

  const _OverdueAction({required this.onTap});

  @override
  Widget build(BuildContext context) => SizedBox(
    width: double.infinity,
    height: 48,
    child: OutlinedButton(
      onPressed: onTap,
      style: OutlinedButton.styleFrom(
        foregroundColor: DuoColors.error,
        backgroundColor: DuoColors.error.withValues(alpha: .08),
        side: BorderSide(color: DuoColors.error.withValues(alpha: .22)),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      ),
      child: const Text(
        'Marcar como atrasada',
        style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700),
      ),
    ),
  );
}

String _weekdayLabel(DateTime date) => const [
  'segunda-feira',
  'terça-feira',
  'quarta-feira',
  'quinta-feira',
  'sexta-feira',
  'sábado',
  'domingo',
][date.weekday - 1];

String _durationBeforeLabel(int minutes) {
  if (minutes % 60 == 0) {
    final hours = minutes ~/ 60;
    return '$hours h antes';
  }
  return '${minutes}min antes';
}

Future<bool> _confirmReopen(BuildContext context) async {
  final confirmed = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      title: const Text('Reabrir tarefa?'),
      content: const Text(
        'A tarefa volta para pendentes e a conclusão anterior fica registrada '
        'no histórico. Se a próxima etapa ainda não foi iniciada, ela será '
        'removida e criada de novo quando a tarefa for concluída.',
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context, false),
          child: const Text('Cancelar'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context, true),
          child: const Text('Reabrir'),
        ),
      ],
    ),
  );
  return confirmed == true;
}

/// Append-only reopen history: one line per reopen, oldest first.
class _ReopenHistory extends StatefulWidget {
  final HouseholdRoutinesController controller;
  final HouseholdTask task;
  final String? Function(String? id) memberName;

  const _ReopenHistory({
    required this.controller,
    required this.task,
    required this.memberName,
  });

  @override
  State<_ReopenHistory> createState() => _ReopenHistoryState();
}

class _ReopenHistoryState extends State<_ReopenHistory> {
  late final Future<List<HouseholdTaskEvent>> _events;

  @override
  void initState() {
    super.initState();
    _events = widget.task.reopenCount == 0
        ? Future.value(const [])
        : widget.controller.loadTaskHistory(widget.task);
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<List<HouseholdTaskEvent>>(
    future: _events,
    builder: (context, snapshot) {
      final events = snapshot.data ?? const [];
      if (events.isEmpty) return const SizedBox.shrink();
      return Container(
        margin: const EdgeInsets.only(top: 12),
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: DuoColors.orbitCardSurface,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(
            color: DuoColors.orbitBorder.withValues(alpha: .52),
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Histórico de reaberturas',
              style: TextStyle(
                color: DuoColors.orbitTextPrimary,
                fontSize: 15,
                fontWeight: FontWeight.w800,
              ),
            ),
            for (final event in events) ...[
              const SizedBox(height: 10),
              Text(
                _reopenLine(event),
                style: const TextStyle(
                  color: DuoColors.orbitTextSecondary,
                  fontSize: 12.5,
                ),
              ),
            ],
          ],
        ),
      );
    },
  );

  String _reopenLine(HouseholdTaskEvent event) {
    final actor = widget.memberName(event.actorUserId) ?? 'Membro da casa';
    final completedAt = event.previousCompletedAtValue;
    final completedBy = widget.memberName(event.previousCompletedByUserId);
    final previous = completedAt == null
        ? ''
        : ' · concluída antes em ${_shortEventDate(completedAt)}'
              '${completedBy == null ? '' : ' por $completedBy'}';
    return 'Reaberta por $actor em ${_shortEventDate(event.createdAt)}$previous';
  }
}
