import 'package:flutter/material.dart';

import '../../../../core/design_system/duo_colors.dart';
import '../widgets/routines_context_menu.dart';
import '../../domain/models/household_routine.dart';
import '../../domain/models/household_task.dart';
import '../../domain/services/household_scope_id.dart';
import '../controllers/household_routines_controller.dart';
import 'create_household_routine_page.dart';
import 'household_task_detail_page.dart';

enum _TaskRecurrence { once, daily, weekly, custom }

class HouseholdRoutinesPage extends StatefulWidget {
  final HouseholdRoutinesController controller;
  final String scopeId;
  final HouseholdTaskScope scope;
  final List<String> memberIds;
  final String currentUserId;
  final List<String>? loadScopeIds;
  final String? sharedScopeId;
  final String? visibleScopeId;
  final bool sharedUnavailable;
  final VoidCallback? onOpenLists;

  const HouseholdRoutinesPage({
    super.key,
    required this.controller,
    required this.scopeId,
    required this.scope,
    required this.memberIds,
    required this.currentUserId,
    this.loadScopeIds,
    this.sharedScopeId,
    this.visibleScopeId,
    this.sharedUnavailable = false,
    this.onOpenLists,
  });

  @override
  State<HouseholdRoutinesPage> createState() => HouseholdRoutinesPageState();
}

class HouseholdRoutinesPageState extends State<HouseholdRoutinesPage> {
  bool _isOpeningTaskEditor = false;
  late DateTime _selectedDay;

  List<String> _memberIdsForScope({
    required HouseholdTaskScope scope,
    required String scopeId,
    HouseholdTask? task,
  }) {
    final members = <String>{widget.currentUserId};
    if (scope == HouseholdTaskScope.shared) {
      members.addAll(HouseholdScopeId.members(scopeId));
      members.addAll(
        widget.memberIds.map((id) => id.trim()).where((id) => id.isNotEmpty),
      );
    }
    final assigneeId = task?.assigneeId?.trim();
    if (assigneeId != null && assigneeId.isNotEmpty) members.add(assigneeId);
    return List.unmodifiable(members);
  }

  @override
  void initState() {
    super.initState();
    final now = DateTime.now();
    _selectedDay = DateTime(now.year, now.month, now.day);
    _loadContent();
  }

  void _changeSelectedDay(int offset) {
    setState(() => _selectedDay = _selectedDay.add(Duration(days: offset)));
  }

  @override
  void didUpdateWidget(covariant HouseholdRoutinesPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!_sameScopes(
      oldWidget.loadScopeIds ?? [oldWidget.scopeId],
      widget.loadScopeIds ?? [widget.scopeId],
    )) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _loadContent();
      });
    }
  }

  Future<void> _loadContent() => widget.loadScopeIds == null
      ? widget.controller.load(widget.scopeId)
      : widget.controller.loadScopes(widget.loadScopeIds!);

  bool _sameScopes(List<String>? first, List<String>? second) {
    if (identical(first, second)) return true;
    if (first == null || second == null || first.length != second.length) {
      return false;
    }
    for (var index = 0; index < first.length; index++) {
      if (first[index] != second[index]) return false;
    }
    return true;
  }

  Future<DateTime?> _pickDateTime({DateTime? initialValue}) async {
    final now = DateTime.now();
    final initial = initialValue ?? now.add(const Duration(hours: 1));
    final date = await showDatePicker(
      context: context,
      initialDate: initial,
      firstDate: DateTime(now.year, now.month, now.day),
      lastDate: DateTime(now.year + 5),
    );
    if (date == null || !mounted) return null;
    final time = await showTimePicker(
      context: context,
      initialTime: TimeOfDay.fromDateTime(initial),
    );
    if (time == null) return null;
    return DateTime(date.year, date.month, date.day, time.hour, time.minute);
  }

  Future<void> createTask() async {
    if (_isOpeningTaskEditor) return;
    _isOpeningTaskEditor = true;
    try {
      await _openTaskEditor();
    } finally {
      _isOpeningTaskEditor = false;
    }
  }

  Future<void> _editTask(HouseholdTask task) => _openTaskEditor(task: task);

  Future<void> _openTaskEditor({HouseholdTask? task}) async {
    final isEditing = task != null;
    final titleController = TextEditingController(text: task?.title ?? '');
    final notesController = TextEditingController(text: task?.notes ?? '');
    final repeatController = TextEditingController(
      text:
          task?.repeatEveryDays != null &&
              task!.repeatEveryDays != 1 &&
              task.repeatEveryDays != 7
          ? task.repeatEveryDays.toString()
          : '',
    );
    var selectedScope = task?.scope ?? widget.scope;
    var selectedScopeId = task?.scopeId ?? widget.scopeId;
    String? assigneeId = task == null
        ? (selectedScope == HouseholdTaskScope.shared
              ? null
              : widget.currentUserId)
        : task.assigneeId;
    DateTime? dueAt = task?.dueAt;
    var recurrence = _recurrenceFromRepeatEveryDays(task?.repeatEveryDays);
    var selectedWeekday = dueAt?.weekday ?? DateTime.now().weekday;
    var taskCategory = task?.taskCategory;
    var isCustomCategory =
        taskCategory != null && !_taskCategoryOptions.contains(taskCategory);
    final categoryController = TextEditingController(
      text: isCustomCategory ? taskCategory : '',
    );
    int? reminderMinutesBefore = task?.reminderMinutesBefore;
    String? recurrenceError;

    final shouldSave = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setDialogState) {
          final memberIds = _memberIdsForScope(
            scope: selectedScope,
            scopeId: selectedScopeId,
            task: task,
          );
          void setWeeklyDueDate(int weekday) {
            final now = DateTime.now();
            final selectedTime = dueAt ?? now;
            var daysAhead = weekday - now.weekday;
            final isTodayAfterSelectedTime =
                daysAhead == 0 &&
                (selectedTime.hour < now.hour ||
                    (selectedTime.hour == now.hour &&
                        selectedTime.minute <= now.minute));
            if (daysAhead < 0 || isTodayAfterSelectedTime) daysAhead += 7;
            final targetDate = now.add(Duration(days: daysAhead));
            dueAt = DateTime(
              targetDate.year,
              targetDate.month,
              targetDate.day,
              selectedTime.hour,
              selectedTime.minute,
            );
          }

          Future<void> pickDueAt() async {
            final picked = await _pickDateTime(initialValue: dueAt);
            if (picked != null && dialogContext.mounted) {
              setDialogState(() {
                dueAt = picked;
                if (recurrence == _TaskRecurrence.weekly) {
                  setWeeklyDueDate(selectedWeekday);
                }
              });
            }
          }

          return Theme(
            data: _orbitFormTheme(context),
            child: Dialog(
              insetPadding: const EdgeInsets.symmetric(
                horizontal: 16,
                vertical: 24,
              ),
              backgroundColor: Colors.transparent,
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  maxHeight: MediaQuery.sizeOf(context).height * .82,
                ),
                child: Container(
                  decoration: BoxDecoration(
                    color: DuoColors.orbitCardSurface,
                    borderRadius: BorderRadius.circular(20),
                    border: Border.all(
                      color: DuoColors.orbitBorder.withValues(alpha: .52),
                    ),
                  ),
                  child: Column(
                    children: [
                      Padding(
                        padding: const EdgeInsets.fromLTRB(18, 14, 8, 12),
                        child: Row(
                          children: [
                            Container(
                              width: 38,
                              height: 38,
                              decoration: BoxDecoration(
                                color: DuoColors.orbitAccent.withValues(
                                  alpha: .14,
                                ),
                                borderRadius: BorderRadius.circular(12),
                              ),
                              child: const Icon(
                                Icons.checklist_rounded,
                                color: DuoColors.orbitAccent,
                              ),
                            ),
                            const SizedBox(width: 11),
                            Expanded(
                              child: Text(
                                isEditing ? 'Editar tarefa' : 'Nova tarefa',
                                style: const TextStyle(
                                  color: DuoColors.orbitTextPrimary,
                                  fontSize: 18,
                                  fontWeight: FontWeight.w800,
                                ),
                              ),
                            ),
                            IconButton(
                              tooltip: 'Fechar',
                              onPressed: () =>
                                  Navigator.pop(dialogContext, false),
                              icon: const Icon(Icons.close_rounded),
                            ),
                          ],
                        ),
                      ),
                      Divider(
                        height: 1,
                        color: DuoColors.orbitBorder.withValues(alpha: .48),
                      ),
                      Expanded(
                        child: SingleChildScrollView(
                          padding: const EdgeInsets.all(16),
                          child: Column(
                            children: [
                              TextField(
                                controller: titleController,
                                autofocus: !isEditing,
                                textCapitalization:
                                    TextCapitalization.sentences,
                                decoration: const InputDecoration(
                                  labelText: 'Tarefa',
                                  hintText: 'Ex.: Tirar o lixo',
                                ),
                              ),
                              const SizedBox(height: 12),
                              TextField(
                                controller: notesController,
                                maxLines: 2,
                                textCapitalization:
                                    TextCapitalization.sentences,
                                decoration: const InputDecoration(
                                  labelText: 'Descrição ou nota',
                                  hintText: 'Opcional',
                                ),
                              ),
                              const SizedBox(height: 16),
                              _EditorSettingsGroup(
                                children: [
                                  // The Firestore rules keep scopeId immutable:
                                  // a saved task cannot move between Pessoal
                                  // and Compartilhada.
                                  if (widget.sharedScopeId != null && isEditing)
                                    _EditorSettingRow(
                                      icon: Icons.group_outlined,
                                      label: 'Contexto',
                                      value:
                                          '${selectedScope == HouseholdTaskScope.shared ? 'Compartilhada' : 'Pessoal'} · definido na criação',
                                    ),
                                  if (widget.sharedScopeId != null && !isEditing)
                                    _EditorSettingRow(
                                      icon: Icons.group_outlined,
                                      label: 'Contexto',
                                      child:
                                          SegmentedButton<HouseholdTaskScope>(
                                            showSelectedIcon: false,
                                            style: const ButtonStyle(
                                              visualDensity:
                                                  VisualDensity.compact,
                                            ),
                                            segments: const [
                                              ButtonSegment(
                                                value:
                                                    HouseholdTaskScope.personal,
                                                label: Text('Pessoal'),
                                              ),
                                              ButtonSegment(
                                                value:
                                                    HouseholdTaskScope.shared,
                                                label: Text('Compartilhada'),
                                              ),
                                            ],
                                            selected: {selectedScope},
                                            onSelectionChanged: (selection) {
                                              final scope = selection.first;
                                              setDialogState(() {
                                                selectedScope = scope;
                                                selectedScopeId =
                                                    scope ==
                                                        HouseholdTaskScope
                                                            .shared
                                                    ? widget.sharedScopeId!
                                                    : HouseholdScopeId.personal(
                                                        widget.currentUserId,
                                                      );
                                                assigneeId =
                                                    widget.currentUserId;
                                                if (scope ==
                                                    HouseholdTaskScope.shared) {
                                                  assigneeId = null;
                                                }
                                              });
                                            },
                                          ),
                                    ),
                                  _EditorSettingRow(
                                    icon: Icons.schedule_rounded,
                                    label: 'Data e horário',
                                    value: dueAt == null
                                        ? 'Não definido'
                                        : _formatDueAt(dueAt!),
                                    onTap: pickDueAt,
                                    trailing: dueAt == null
                                        ? const Icon(
                                            Icons.chevron_right_rounded,
                                          )
                                        : IconButton(
                                            tooltip: 'Remover horário',
                                            onPressed: () => setDialogState(
                                              () => dueAt = null,
                                            ),
                                            icon: const Icon(
                                              Icons.close_rounded,
                                            ),
                                          ),
                                  ),
                                  _EditorSettingRow(
                                    icon: Icons.repeat_rounded,
                                    label: 'Frequência',
                                    child: DropdownButtonHideUnderline(
                                      child: DropdownButton<_TaskRecurrence>(
                                        value: recurrence,
                                        isDense: true,
                                        isExpanded: true,
                                        dropdownColor: DuoColors.orbitSurface,
                                        items: const [
                                          DropdownMenuItem(
                                            value: _TaskRecurrence.once,
                                            child: Text('Uma vez'),
                                          ),
                                          DropdownMenuItem(
                                            value: _TaskRecurrence.daily,
                                            child: Text('Todos os dias'),
                                          ),
                                          DropdownMenuItem(
                                            value: _TaskRecurrence.weekly,
                                            child: Text('Toda semana'),
                                          ),
                                          DropdownMenuItem(
                                            value: _TaskRecurrence.custom,
                                            child: Text('A cada X dias'),
                                          ),
                                        ],
                                        onChanged: (value) {
                                          if (value == null) return;
                                          setDialogState(() {
                                            recurrence = value;
                                            if (value ==
                                                _TaskRecurrence.weekly) {
                                              setWeeklyDueDate(selectedWeekday);
                                            }
                                          });
                                        },
                                      ),
                                    ),
                                  ),
                                  if (recurrence == _TaskRecurrence.weekly)
                                    _EditorSettingRow(
                                      icon: Icons.calendar_today_outlined,
                                      label: 'Dia da semana',
                                      child: DropdownButtonHideUnderline(
                                        child: DropdownButton<int>(
                                          value: selectedWeekday,
                                          isDense: true,
                                          isExpanded: true,
                                          dropdownColor: DuoColors.orbitSurface,
                                          items: List.generate(
                                            7,
                                            (index) => DropdownMenuItem(
                                              value: index + 1,
                                              child: Text(
                                                _weekdayLabel(index + 1),
                                              ),
                                            ),
                                          ),
                                          onChanged: (value) {
                                            if (value == null) return;
                                            setDialogState(() {
                                              selectedWeekday = value;
                                              setWeeklyDueDate(value);
                                            });
                                          },
                                        ),
                                      ),
                                    ),
                                  if (recurrence == _TaskRecurrence.custom)
                                    _EditorSettingRow(
                                      icon: Icons.repeat_rounded,
                                      label: 'Repetir a cada',
                                      child: TextField(
                                        controller: repeatController,
                                        keyboardType: TextInputType.number,
                                        textAlign: TextAlign.right,
                                        onChanged: (_) {
                                          if (recurrenceError != null) {
                                            setDialogState(
                                              () => recurrenceError = null,
                                            );
                                          }
                                        },
                                        decoration: InputDecoration(
                                          hintText: 'dias',
                                          isDense: true,
                                          suffixText: 'dias',
                                          errorText: recurrenceError,
                                          border: InputBorder.none,
                                          enabledBorder: InputBorder.none,
                                          focusedBorder: InputBorder.none,
                                          filled: false,
                                        ),
                                      ),
                                    ),
                                  _EditorSettingRow(
                                    icon: Icons.home_outlined,
                                    label: 'Tarefa de',
                                    child: DropdownButtonHideUnderline(
                                      child: DropdownButton<String?>(
                                        value: isCustomCategory
                                            ? '__custom__'
                                            : taskCategory,
                                        isDense: true,
                                        isExpanded: true,
                                        dropdownColor: DuoColors.orbitSurface,
                                        items: [
                                          const DropdownMenuItem<String?>(
                                            value: null,
                                            child: Text('Não definido'),
                                          ),
                                          ..._taskCategoryOptions.map(
                                            (category) =>
                                                DropdownMenuItem<String?>(
                                                  value: category,
                                                  child: Text(category),
                                                ),
                                          ),
                                          const DropdownMenuItem<String?>(
                                            value: '__custom__',
                                            child: Text('Adicionar opção…'),
                                          ),
                                        ],
                                        onChanged: (value) =>
                                            setDialogState(() {
                                              isCustomCategory =
                                                  value == '__custom__';
                                              taskCategory = isCustomCategory
                                                  ? null
                                                  : value;
                                            }),
                                      ),
                                    ),
                                  ),
                                  if (isCustomCategory)
                                    Padding(
                                      padding: const EdgeInsets.only(top: 8),
                                      child: TextField(
                                        controller: categoryController,
                                        textCapitalization:
                                            TextCapitalization.sentences,
                                        decoration: const InputDecoration(
                                          labelText: 'Nova classificação',
                                          hintText: 'Ex.: Estudos',
                                        ),
                                      ),
                                    ),
                                  _EditorSettingRow(
                                    icon: Icons.notifications_none_rounded,
                                    label: 'Lembrete',
                                    child: DropdownButtonHideUnderline(
                                      child: DropdownButton<int?>(
                                        value: reminderMinutesBefore,
                                        isDense: true,
                                        isExpanded: true,
                                        dropdownColor: DuoColors.orbitSurface,
                                        items: const [
                                          DropdownMenuItem<int?>(
                                            value: null,
                                            child: Text('Sem lembrete'),
                                          ),
                                          DropdownMenuItem<int?>(
                                            value: 15,
                                            child: Text('15 min antes'),
                                          ),
                                          DropdownMenuItem<int?>(
                                            value: 30,
                                            child: Text('30 min antes'),
                                          ),
                                          DropdownMenuItem<int?>(
                                            value: 60,
                                            child: Text('1 h antes'),
                                          ),
                                        ],
                                        onChanged: (value) => setDialogState(
                                          () => reminderMinutesBefore = value,
                                        ),
                                      ),
                                    ),
                                  ),
                                  if (memberIds.isNotEmpty)
                                    _EditorSettingRow(
                                      icon: Icons.person_outline_rounded,
                                      label: 'Responsável',
                                      child: DropdownButtonHideUnderline(
                                        child: DropdownButton<String?>(
                                          value: memberIds.contains(assigneeId)
                                              ? assigneeId
                                              : null,
                                          isDense: true,
                                          isExpanded: true,
                                          dropdownColor: DuoColors.orbitSurface,
                                          items: [
                                            if (selectedScope ==
                                                HouseholdTaskScope.shared)
                                              const DropdownMenuItem<String?>(
                                                value: null,
                                                child: Text('Nós'),
                                              ),
                                            ...memberIds.map(
                                              (
                                                memberId,
                                              ) => DropdownMenuItem<String?>(
                                                value: memberId,
                                                child: Text(
                                                  widget.controller.memberName(
                                                    memberId,
                                                    currentUserId:
                                                        widget.currentUserId,
                                                  ),
                                                ),
                                              ),
                                            ),
                                          ],
                                          onChanged: (value) => setDialogState(
                                            () => assigneeId = value,
                                          ),
                                        ),
                                      ),
                                    ),
                                ],
                              ),
                            ],
                          ),
                        ),
                      ),
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 10, 16, 16),
                        child: OverflowBar(
                          alignment: MainAxisAlignment.end,
                          spacing: 12,
                          overflowSpacing: 8,
                          children: [
                            TextButton(
                              onPressed: () =>
                                  Navigator.pop(dialogContext, false),
                              child: const Text('Cancelar'),
                            ),
                            FilledButton.icon(
                              onPressed: () {
                                if (recurrence == _TaskRecurrence.custom) {
                                  final days = int.tryParse(
                                    repeatController.text.trim(),
                                  );
                                  if (days == null || days < 2) {
                                    setDialogState(() {
                                      recurrenceError =
                                          'Informe um número inteiro de 2 dias ou mais.';
                                    });
                                    return;
                                  }
                                }
                                Navigator.pop(dialogContext, true);
                              },
                              style: FilledButton.styleFrom(
                                backgroundColor: DuoColors.orbitAccent,
                                foregroundColor: DuoColors.orbitBackground,
                              ),
                              icon: const Icon(Icons.check_rounded, size: 18),
                              label: Text(
                                isEditing ? 'Salvar' : 'Criar tarefa',
                              ),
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
        },
      ),
    );

    if (shouldSave == true) {
      final repeatText = repeatController.text.trim();
      final repeatEveryDays = switch (recurrence) {
        _TaskRecurrence.once => null,
        _TaskRecurrence.daily => 1,
        _TaskRecurrence.weekly => 7,
        _TaskRecurrence.custom => int.tryParse(repeatText),
      };
      final savedCategory = isCustomCategory
          ? categoryController.text.trim()
          : taskCategory;
      if (task == null) {
        await widget.controller.createTask(
          scopeId: selectedScopeId,
          scope: selectedScope,
          title: titleController.text,
          notes: notesController.text,
          assigneeId: assigneeId,
          dueAt: dueAt,
          repeatEveryDays: repeatEveryDays,
          listId: task?.listId,
          taskCategory: savedCategory,
          reminderMinutesBefore: reminderMinutesBefore,
        );
      } else {
        await widget.controller.updateTask(
          task: task,
          scopeId: selectedScopeId,
          scope: selectedScope,
          title: titleController.text,
          notes: notesController.text,
          assigneeId: assigneeId,
          dueAt: dueAt,
          repeatEveryDays: repeatEveryDays,
          listId: task.listId,
          taskCategory: savedCategory,
          reminderMinutesBefore: reminderMinutesBefore,
        );
      }
    }

    // showDialog conclui quando o pop é solicitado, antes de a animação da rota
    // terminar. Descartar os controllers imediatamente fazia o TextField ainda
    // montado acessar um controller já disposed ao cancelar a tarefa.
    await Future<void>.delayed(const Duration(milliseconds: 320));
    titleController.dispose();
    notesController.dispose();
    repeatController.dispose();
    categoryController.dispose();
  }

  Future<void> _remindTask(HouseholdTask task) async {
    final assigned = task.assigneeId?.trim();
    final partnerId =
        assigned != null &&
            assigned.isNotEmpty &&
            assigned != widget.currentUserId.trim()
        ? assigned
        : HouseholdScopeId.members(task.scopeId).firstWhere(
            (member) => member != widget.currentUserId.trim(),
            orElse: () => '',
          );
    final isPartnerTask =
        task.scope == HouseholdTaskScope.shared && partnerId.isNotEmpty;
    DateTime? remindAt;
    if (!isPartnerTask) {
      remindAt = await _pickDateTime(initialValue: task.dueAt);
      if (remindAt == null) return;
    }
    await widget.controller.remindTask(
      task: task,
      currentUserId: widget.currentUserId,
      remindAt: remindAt,
    );
  }

  Future<void> createRoutine() => _openRoutineEditor();
  Future<void> _editRoutine(HouseholdRoutine routine) =>
      _openRoutineEditor(routine: routine);

  Future<void> _openRoutineEditor({HouseholdRoutine? routine}) async {
    final scopeId = routine?.scopeId ?? widget.scopeId;
    final scope = scopeId == HouseholdScopeId.personal(widget.currentUserId)
        ? HouseholdTaskScope.personal
        : HouseholdTaskScope.shared;
    final saved = await Navigator.push<bool>(
      context,
      MaterialPageRoute(
        builder: (_) => CreateHouseholdRoutinePage(
          controller: widget.controller,
          scopeId: scopeId,
          scope: scope,
          memberIds: _memberIdsForScope(scope: scope, scopeId: scopeId),
          currentUserId: widget.currentUserId,
          routine: routine,
        ),
      ),
    );
    if (saved == true) {
      await _loadContent();
    }
  }

  @override
  Widget build(BuildContext context) => _buildContent();

  Future<void> _deleteTask(HouseholdTask task) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Excluir tarefa?'),
        content: Text('“${task.title}” será removida definitivamente.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancelar'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: DuoColors.error),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Excluir'),
          ),
        ],
      ),
    );
    if (confirmed == true && mounted) {
      await widget.controller.deleteTask(
        task: task,
        currentUserId: widget.currentUserId,
      );
    }
  }

  Future<void> _deleteRoutine(HouseholdRoutine routine) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Excluir rotina?'),
        content: Text(
          '“${routine.name}” será excluída. As etapas pendentes e seus lembretes neste aparelho serão cancelados. O histórico de etapas concluídas será preservado.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancelar'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: DuoColors.error),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Excluir'),
          ),
        ],
      ),
    );
    if (confirmed == true && mounted) {
      await widget.controller.deleteRoutine(
        routine: routine,
        currentUserId: widget.currentUserId,
      );
    }
  }

  Widget _buildContent() {
    return ListenableBuilder(
      listenable: widget.controller,
      builder: (context, _) {
        if (widget.controller.isLoading) {
          return const Center(
            child: CircularProgressIndicator(color: DuoColors.orbitAccent),
          );
        }
        if (widget.sharedUnavailable) {
          return const Padding(
            padding: EdgeInsets.all(16),
            child: _CompactEmptyState(
              icon: Icons.people_outline_rounded,
              message:
                  'Conecte seu parceiro para organizar tarefas e rotinas compartilhadas.',
            ),
          );
        }
        bool inScope(String scopeId) =>
            widget.visibleScopeId == null || scopeId == widget.visibleScopeId;
        final tasks = widget.controller.tasks
            .where((task) => inScope(task.scopeId))
            .toList();
        final pending = widget.controller.pendingTasks
            .where((task) => inScope(task.scopeId))
            .toList();
        final completed = widget.controller.completedTasks
            .where((task) => inScope(task.scopeId))
            .toList();
        final routines = widget.controller.routines
            .where((routine) => inScope(routine.scopeId))
            .toList();
        final now = DateTime.now();
        final todayStart = DateTime(now.year, now.month, now.day);
        final tomorrowStart = todayStart.add(const Duration(days: 1));
        final selectedDayStart = DateTime(
          _selectedDay.year,
          _selectedDay.month,
          _selectedDay.day,
        );
        final selectedDayEnd = selectedDayStart.add(const Duration(days: 1));
        final weekStart = todayStart.subtract(
          Duration(days: todayStart.weekday - DateTime.monday),
        );
        final todayTasks = tasks
            .where(
              (task) =>
                  task.dueAt != null &&
                  !task.dueAt!.isBefore(todayStart) &&
                  task.dueAt!.isBefore(tomorrowStart),
            )
            .toList();
        final selectedDayTasks = tasks
            .where(
              (task) =>
                  task.dueAt != null &&
                  !task.dueAt!.isBefore(selectedDayStart) &&
                  task.dueAt!.isBefore(selectedDayEnd),
            )
            .toList();
        final overdue = pending
            .where(
              (task) =>
                  task.isManuallyMarkedOverdue ||
                  (task.dueAt != null && task.dueAt!.isBefore(todayStart)),
            )
            .toList();
        final upcoming = pending
            .where(
              (task) => !todayTasks.contains(task) && !overdue.contains(task),
            )
            .toList();
        final recentCompleted = completed
            .where((task) => !todayTasks.contains(task))
            .take(5)
            .toList();
        final completedThisWeek = completed
            .where(
              (task) =>
                  task.completedAt != null &&
                  !task.completedAt!.isBefore(weekStart),
            )
            .length;

        Widget taskTile(HouseholdTask task) {
          final assigned = task.assigneeId?.trim();
          final partnerId =
              assigned != null &&
                  assigned.isNotEmpty &&
                  assigned != widget.currentUserId.trim()
              ? assigned
              : HouseholdScopeId.members(task.scopeId).firstWhere(
                  (member) => member != widget.currentUserId.trim(),
                  orElse: () => '',
                );
          final isPartnerTask =
              task.scope == HouseholdTaskScope.shared && partnerId.isNotEmpty;
          return _TaskTile(
            task: task,
            controller: widget.controller,
            currentUserId: widget.currentUserId,
            onOpen: () => Navigator.push<void>(
              context,
              MaterialPageRoute(
                builder: (_) => HouseholdTaskDetailPage(
                  task: task,
                  controller: widget.controller,
                  currentUserId: widget.currentUserId,
                  onEdit: task.isPending ? () => _editTask(task) : null,
                  onCancel: task.isPending
                      ? () => widget.controller.cancelTask(task.id)
                      : null,
                  onRemind: isPartnerTask ? () => _remindTask(task) : null,
                  onReopen:
                      widget.controller.canReopenTask(
                        task: task,
                        currentUserId: widget.currentUserId,
                      )
                      ? () async {
                          await widget.controller.reopenTask(
                            task: task,
                            currentUserId: widget.currentUserId,
                          );
                        }
                      : null,
                ),
              ),
            ),
            onComplete: task.isPending
                ? () => widget.controller.completeTask(
                    task.id,
                    completedByUserId: widget.currentUserId,
                  )
                : null,
            onEdit: task.isPending ? () => _editTask(task) : null,
            onCancel: task.isPending
                ? () => widget.controller.cancelTask(task.id)
                : null,
            onDelete:
                widget.controller.canDeleteTask(
                  task: task,
                  currentUserId: widget.currentUserId,
                )
                ? () => _deleteTask(task)
                : null,
            // Partner reminders belong to the shared task detail experience;
            // keep the task menu limited to administrative actions.
            reminderLabel: isPartnerTask ? null : 'Agendar lembrete',
            onRemind: isPartnerTask || !task.isPending
                ? null
                : () => _remindTask(task),
          );
        }

        return RefreshIndicator(
          color: DuoColors.orbitAccent,
          onRefresh: _loadContent,
          child: ListView(
            physics: const AlwaysScrollableScrollPhysics(),
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
            children: [
              _RoutineCreationActions(
                onCreateTask: createTask,
                onCreateRoutine: createRoutine,
                onOpenLists: widget.onOpenLists,
              ),
              const SizedBox(height: 14),
              _RoutineSummary(
                today: todayTasks.where((task) => task.isPending).length,
                overdue: overdue.length,
                completed: completedThisWeek,
              ),
              const SizedBox(height: 14),
              if (widget.controller.errorMessage != null)
                _MessageBanner(
                  message: widget.controller.errorMessage!,
                  color: DuoColors.error,
                ),
              if (widget.controller.successMessage != null)
                _MessageBanner(
                  message: widget.controller.successMessage!,
                  color: DuoColors.success,
                ),
              _DaySectionTitle(
                day: selectedDayStart,
                onPrevious: () => _changeSelectedDay(-1),
                onNext: () => _changeSelectedDay(1),
              ),
              const SizedBox(height: 8),
              if (tasks.isEmpty && routines.isEmpty)
                _EmptyRoutines(
                  onCreateTask: createTask,
                  onCreateRoutine: createRoutine,
                )
              else if (selectedDayTasks.isNotEmpty)
                _OrbitListCard(
                  children: selectedDayTasks.map(taskTile).toList(),
                )
              else
                const _CompactEmptyState(
                  icon: Icons.wb_sunny_outlined,
                  message: 'Nenhuma tarefa com horário neste dia.',
                ),
              if (overdue.isNotEmpty) ...[
                const SizedBox(height: 16),
                _SectionTitle(
                  'Atrasadas (${overdue.length})',
                  color: DuoColors.error,
                ),
                const SizedBox(height: 8),
                _OrbitListCard(children: overdue.map(taskTile).toList()),
              ],
              if (upcoming.isNotEmpty) ...[
                const SizedBox(height: 16),
                _SectionTitle('Próximas e sem horário (${upcoming.length})'),
                const SizedBox(height: 8),
                _OrbitListCard(children: upcoming.map(taskTile).toList()),
              ],
              if (routines.isNotEmpty) ...[
                const SizedBox(height: 18),
                const _SectionTitle('Sequências', color: DuoColors.orbitAccent),
                const SizedBox(height: 8),
                for (final routine in routines)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: _OrbitListCard(
                      children: [
                        _RoutineTile(
                          routine: routine,
                          tasks: tasks
                              .where((task) => task.routineId == routine.id)
                              .toList(),
                          onEdit: () => _editRoutine(routine),
                          onStart: () => widget.controller.startRoutine(
                            routine: routine,
                            scope:
                                routine.scopeId ==
                                    HouseholdScopeId.personal(
                                      widget.currentUserId,
                                    )
                                ? HouseholdTaskScope.personal
                                : HouseholdTaskScope.shared,
                          ),
                          onDelete:
                              widget.controller.canDeleteRoutine(
                                routine: routine,
                                currentUserId: widget.currentUserId,
                              )
                              ? () => _deleteRoutine(routine)
                              : null,
                        ),
                      ],
                    ),
                  ),
              ],
              if (recentCompleted.isNotEmpty) ...[
                const SizedBox(height: 16),
                _SectionTitle(
                  'Concluídas recentemente',
                  color: DuoColors.success,
                ),
                const SizedBox(height: 8),
                _OrbitListCard(
                  children: recentCompleted.map(taskTile).toList(),
                ),
              ],
            ],
          ),
        );
      },
    );
  }
}

String _formatDueAt(DateTime date) {
  final day = date.day.toString().padLeft(2, '0');
  final month = date.month.toString().padLeft(2, '0');
  final hour = date.hour.toString().padLeft(2, '0');
  final minute = date.minute.toString().padLeft(2, '0');
  return '$day/$month/${date.year} às $hour:$minute';
}

String _shortDate(DateTime date) {
  const weekdays = [
    'segunda',
    'terça',
    'quarta',
    'quinta',
    'sexta',
    'sábado',
    'domingo',
  ];
  return '${weekdays[date.weekday - 1]}, ${date.day}/${date.month}';
}

ThemeData _orbitFormTheme(BuildContext context) {
  final theme = Theme.of(context);
  return theme.copyWith(
    colorScheme: theme.colorScheme.copyWith(
      primary: DuoColors.orbitAccent,
      surface: DuoColors.orbitCardSurface,
      onSurface: DuoColors.orbitTextPrimary,
    ),
    inputDecorationTheme: InputDecorationTheme(
      labelStyle: const TextStyle(color: DuoColors.orbitTextSecondary),
      hintStyle: TextStyle(
        color: DuoColors.orbitTextSecondary.withValues(alpha: .72),
      ),
      filled: true,
      fillColor: DuoColors.orbitBackground.withValues(alpha: .52),
      contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(13),
        borderSide: BorderSide(
          color: DuoColors.orbitBorder.withValues(alpha: .7),
        ),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(13),
        borderSide: BorderSide(
          color: DuoColors.orbitBorder.withValues(alpha: .7),
        ),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(13),
        borderSide: const BorderSide(color: DuoColors.orbitAccent),
      ),
    ),
  );
}

class _EditorSettingsGroup extends StatelessWidget {
  final List<Widget> children;

  const _EditorSettingsGroup({required this.children});

  @override
  Widget build(BuildContext context) => Container(
    decoration: BoxDecoration(
      color: DuoColors.orbitSurface.withValues(alpha: .72),
      borderRadius: BorderRadius.circular(14),
      border: Border.all(color: DuoColors.orbitBorder.withValues(alpha: .42)),
    ),
    child: Column(
      children: [
        for (var index = 0; index < children.length; index++) ...[
          children[index],
          if (index != children.length - 1)
            Divider(
              height: 1,
              indent: 46,
              color: DuoColors.orbitBorder.withValues(alpha: .42),
            ),
        ],
      ],
    ),
  );
}

class _EditorSettingRow extends StatelessWidget {
  final IconData icon;
  final String label;
  final String? value;
  final Widget? child;
  final Widget? trailing;
  final VoidCallback? onTap;

  const _EditorSettingRow({
    required this.icon,
    required this.label,
    this.value,
    this.child,
    this.trailing,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) => InkWell(
    onTap: onTap,
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
      child: Row(
        children: [
          Icon(icon, color: DuoColors.orbitTextSecondary, size: 18),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              label,
              style: const TextStyle(
                color: DuoColors.orbitTextSecondary,
                fontSize: 12,
              ),
            ),
          ),
          Flexible(
            child:
                child ??
                Text(
                  value ?? '',
                  textAlign: TextAlign.right,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: DuoColors.orbitTextPrimary,
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                  ),
                ),
          ),
          if (trailing != null) ...[const SizedBox(width: 4), trailing!],
        ],
      ),
    ),
  );
}

class _RoutineCreationActions extends StatelessWidget {
  final VoidCallback onCreateTask;
  final VoidCallback onCreateRoutine;
  final VoidCallback? onOpenLists;

  const _RoutineCreationActions({
    required this.onCreateTask,
    required this.onCreateRoutine,
    required this.onOpenLists,
  });

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final cardWidth = (constraints.maxWidth - 8) / 2;
      return Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: DuoColors.orbitSurface,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: DuoColors.orbitBorder.withValues(alpha: .7)),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Padding(
              padding: EdgeInsets.only(left: 2, bottom: 10),
              child: Text(
                'Criar e organizar',
                style: TextStyle(
                  color: DuoColors.orbitTextPrimary,
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                _RoutineCreationCard(
                  width: cardWidth,
                  label: 'Nova tarefa',
                  icon: Icons.add_task_rounded,
                  onPressed: onCreateTask,
                ),
                _RoutineCreationCard(
                  width: cardWidth,
                  label: 'Listas',
                  icon: Icons.shopping_cart_outlined,
                  onPressed: onOpenLists,
                ),
                _RoutineCreationCard(
                  width: cardWidth,
                  label: 'Criar rotina',
                  icon: Icons.repeat_rounded,
                  onPressed: onCreateRoutine,
                ),
              ],
            ),
          ],
        ),
      );
    },
  );
}

class _RoutineCreationCard extends StatelessWidget {
  final double width;
  final String label;
  final IconData icon;
  final VoidCallback? onPressed;

  const _RoutineCreationCard({
    required this.width,
    required this.label,
    required this.icon,
    required this.onPressed,
  });

  @override
  Widget build(BuildContext context) => SizedBox(
    width: width,
    child: Material(
      color: DuoColors.orbitCardSurface,
      borderRadius: BorderRadius.circular(14),
      child: InkWell(
        onTap: onPressed,
        borderRadius: BorderRadius.circular(14),
        child: Container(
          constraints: const BoxConstraints(minHeight: 68),
          padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 10),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: DuoColors.orbitBorder.withValues(alpha: .65),
            ),
          ),
          child: Row(
            children: [
              Container(
                width: 36,
                height: 36,
                decoration: BoxDecoration(
                  color: DuoColors.orbitAccent.withValues(alpha: .13),
                  borderRadius: BorderRadius.circular(11),
                ),
                child: Icon(
                  icon,
                  size: 19,
                  color: DuoColors.orbitAccent,
                ),
              ),
              const SizedBox(width: 9),
              Expanded(
                child: Text(
                  label,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: DuoColors.orbitTextPrimary,
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}

class _RoutineSummary extends StatelessWidget {
  final int today;
  final int overdue;
  final int completed;

  const _RoutineSummary({
    required this.today,
    required this.overdue,
    required this.completed,
  });

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Expanded(
          child: _SummaryCard(
            label: 'Hoje',
            value: '$today',
            caption: 'pendentes',
            color: DuoColors.orbitAccent,
            icon: Icons.check_circle_outline_rounded,
          ),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: _SummaryCard(
            label: 'Atrasadas',
            value: '$overdue',
            caption: 'pendentes',
            color: DuoColors.error,
            icon: Icons.schedule_rounded,
          ),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: _SummaryCard(
            label: 'Concluídas',
            value: '$completed',
            caption: 'esta semana',
            color: DuoColors.success,
            icon: Icons.check_circle_rounded,
          ),
        ),
      ],
    );
  }
}

class _SummaryCard extends StatelessWidget {
  final String label;
  final String value;
  final String caption;
  final Color color;
  final IconData icon;

  const _SummaryCard({
    required this.label,
    required this.value,
    required this.caption,
    required this.color,
    required this.icon,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      constraints: BoxConstraints(
        minHeight: 94 + (MediaQuery.textScalerOf(context).scale(12) - 12) * 3,
      ),
      padding: const EdgeInsets.fromLTRB(12, 13, 10, 12),
      decoration: BoxDecoration(
        color: DuoColors.orbitCardSurface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: DuoColors.orbitBorder.withValues(alpha: .42)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: color,
              fontSize: 11,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 8),
          Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      value,
                      style: const TextStyle(
                        color: DuoColors.orbitTextPrimary,
                        fontSize: 26,
                        height: 1,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      caption,
                      style: const TextStyle(
                        color: DuoColors.orbitTextSecondary,
                        fontSize: 9.5,
                      ),
                    ),
                  ],
                ),
              ),
              Icon(icon, color: color, size: 22),
            ],
          ),
        ],
      ),
    );
  }
}

class _OrbitListCard extends StatelessWidget {
  final List<Widget> children;

  const _OrbitListCard({required this.children});

  @override
  Widget build(BuildContext context) {
    return Material(
      color: DuoColors.orbitCardSurface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(color: DuoColors.orbitBorder.withValues(alpha: .52)),
      ),
      child: Column(
        children: [
          for (var index = 0; index < children.length; index++) ...[
            children[index],
            if (index != children.length - 1)
              Divider(
                height: 1,
                indent: 72,
                color: DuoColors.orbitBorder.withValues(alpha: .5),
              ),
          ],
        ],
      ),
    );
  }
}

class _MessageBanner extends StatelessWidget {
  final String message;
  final Color color;

  const _MessageBanner({required this.message, required this.color});

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
      decoration: BoxDecoration(
        color: color.withValues(alpha: .1),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: color.withValues(alpha: .25)),
      ),
      child: Text(message, style: TextStyle(color: color, fontSize: 11)),
    );
  }
}

class _CompactEmptyState extends StatelessWidget {
  final IconData icon;
  final String message;

  const _CompactEmptyState({required this.icon, required this.message});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 10),
      decoration: BoxDecoration(
        color: DuoColors.orbitCardSurface,
        borderRadius: BorderRadius.circular(13),
        border: Border.all(color: DuoColors.orbitBorder.withValues(alpha: .38)),
      ),
      child: Row(
        children: [
          Icon(icon, size: 18, color: DuoColors.orbitTextSecondary),
          const SizedBox(width: 9),
          Expanded(
            child: Text(
              message,
              style: const TextStyle(
                color: DuoColors.orbitTextSecondary,
                fontSize: 10.5,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _EmptyRoutines extends StatelessWidget {
  final VoidCallback onCreateTask;
  final VoidCallback onCreateRoutine;

  const _EmptyRoutines({
    required this.onCreateTask,
    required this.onCreateRoutine,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: DuoColors.orbitCardSurface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: DuoColors.orbitBorder.withValues(alpha: .5)),
      ),
      child: Column(
        children: [
          const Icon(
            Icons.checklist_rounded,
            color: DuoColors.orbitAccent,
            size: 30,
          ),
          const SizedBox(height: 8),
          const Text(
            'Sua rotina começa aqui',
            style: TextStyle(
              color: DuoColors.orbitTextPrimary,
              fontSize: 14,
              fontWeight: FontWeight.w800,
            ),
          ),
          const SizedBox(height: 4),
          const Text(
            'Crie uma tarefa ou monte uma sequência encadeada.',
            textAlign: TextAlign.center,
            style: TextStyle(
              color: DuoColors.orbitTextSecondary,
              fontSize: 10.5,
            ),
          ),
          const SizedBox(height: 14),
          Row(
            children: [
              Expanded(
                child: FilledButton.icon(
                  onPressed: onCreateTask,
                  icon: const Icon(Icons.add_task_rounded, size: 17),
                  label: const Text('Tarefa'),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: onCreateRoutine,
                  icon: const Icon(Icons.account_tree_rounded, size: 17),
                  label: const Text('Sequência'),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _SectionTitle extends StatelessWidget {
  final String title;
  final Color? color;

  const _SectionTitle(this.title, {this.color});

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Expanded(
          child: Text(
            title,
            style: TextStyle(
              color: color ?? DuoColors.orbitTextPrimary,
              fontSize: 14,
              fontWeight: FontWeight.w800,
            ),
          ),
        ),
      ],
    );
  }
}

class _DaySectionTitle extends StatelessWidget {
  final DateTime day;
  final VoidCallback onPrevious;
  final VoidCallback onNext;

  const _DaySectionTitle({
    required this.day,
    required this.onPrevious,
    required this.onNext,
  });

  @override
  Widget build(BuildContext context) {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final difference = day.difference(today).inDays;
    final prefix = switch (difference) {
      0 => 'Hoje',
      1 => 'Amanhã',
      -1 => 'Ontem',
      _ => null,
    };
    final heading = prefix == null
        ? _shortDate(day)
        : '$prefix • ${_shortDate(day)}';
    return Row(
      children: [
        _DayNavigationButton(
          icon: Icons.chevron_left_rounded,
          tooltip: 'Dia anterior',
          onTap: onPrevious,
        ),
        Expanded(
          child: Text(
            heading,
            textAlign: TextAlign.center,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              color: DuoColors.orbitTextPrimary,
              fontSize: 14,
              fontWeight: FontWeight.w500,
            ),
          ),
        ),
        _DayNavigationButton(
          icon: Icons.chevron_right_rounded,
          tooltip: 'Próximo dia',
          onTap: onNext,
        ),
      ],
    );
  }
}

class _DayNavigationButton extends StatelessWidget {
  final IconData icon;
  final String tooltip;
  final VoidCallback onTap;

  const _DayNavigationButton({
    required this.icon,
    required this.tooltip,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) => InkResponse(
    onTap: onTap,
    radius: 20,
    child: Tooltip(
      message: tooltip,
      child: SizedBox(
        width: 44,
        height: 44,
        child: Icon(icon, color: DuoColors.orbitTextSecondary, size: 22),
      ),
    ),
  );
}

class _RoutineTile extends StatelessWidget {
  final HouseholdRoutine routine;
  final List<HouseholdTask> tasks;
  final VoidCallback onEdit;
  final VoidCallback onStart;
  final VoidCallback? onDelete;
  const _RoutineTile({
    required this.routine,
    required this.tasks,
    required this.onEdit,
    required this.onStart,
    this.onDelete,
  });

  @override
  Widget build(BuildContext context) {
    final pending = tasks.where((task) => task.isPending).firstOrNull;
    final repeat = routine.repeatEveryDays;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ListTile(
          onTap: onEdit,
          contentPadding: const EdgeInsets.only(left: 12, top: 4, bottom: 4),
          leading: const Icon(Icons.link_rounded, color: DuoColors.orbitAccent),
          title: Text(
            routine.name,
            style: const TextStyle(
              color: DuoColors.orbitTextPrimary,
              fontSize: 14,
              fontWeight: FontWeight.w600,
            ),
          ),
          subtitle: Text(
            '${routine.steps.length} etapas${repeat == null
                ? ''
                : repeat == 1
                ? ' · Diária'
                : ' · A cada $repeat dias'}',
            style: const TextStyle(
              color: DuoColors.orbitTextSecondary,
              fontSize: 12,
            ),
          ),
          trailing: RoutinesContextMenu(
            tooltip: 'Opções da rotina ${routine.name}',
            items: [
              const PopupMenuItem(value: 'edit', child: Text('Editar rotina')),
              const PopupMenuItem(
                value: 'start',
                child: Text('Iniciar rotina'),
              ),
              if (onDelete != null)
                const PopupMenuItem(
                  value: 'delete',
                  child: Text(
                    'Excluir rotina',
                    style: TextStyle(color: DuoColors.error),
                  ),
                ),
            ],
            onSelected: (value) {
              if (value == 'edit') onEdit();
              if (value == 'start') onStart();
              if (value == 'delete') onDelete?.call();
            },
          ),
        ),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
          child: Row(
            children: [
              for (var i = 0; i < routine.steps.length; i++) ...[
                if (i > 0)
                  const Padding(
                    padding: EdgeInsets.symmetric(horizontal: 6),
                    child: Icon(
                      Icons.arrow_forward_rounded,
                      size: 16,
                      color: DuoColors.orbitTextSecondary,
                    ),
                  ),
                Container(
                  constraints: const BoxConstraints(maxWidth: 160),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 8,
                  ),
                  decoration: BoxDecoration(
                    color: pending?.routineStepIndex == i
                        ? DuoColors.orbitAccent.withValues(alpha: .12)
                        : Colors.transparent,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(
                      color: pending?.routineStepIndex == i
                          ? DuoColors.orbitAccent.withValues(alpha: .4)
                          : DuoColors.orbitBorder,
                    ),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '${i + 1}. ${routine.steps[i].title}',
                        style: const TextStyle(
                          fontSize: 12,
                          color: DuoColors.orbitTextPrimary,
                        ),
                      ),
                      if (pending?.routineStepIndex == i) ...[
                        const SizedBox(height: 3),
                        const Text(
                          'Em andamento',
                          style: TextStyle(
                            fontSize: 11,
                            color: DuoColors.orbitAccent,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }
}

class _TaskTile extends StatelessWidget {
  final HouseholdTask task;
  final HouseholdRoutinesController controller;
  final String currentUserId;
  final VoidCallback onOpen;
  final VoidCallback? onComplete;
  final VoidCallback? onEdit;
  final VoidCallback? onCancel;
  final VoidCallback? onDelete;
  final VoidCallback? onRemind;
  final String? reminderLabel;

  const _TaskTile({
    required this.task,
    required this.controller,
    required this.currentUserId,
    required this.onOpen,
    this.onComplete,
    this.onEdit,
    this.onCancel,
    this.onDelete,
    this.onRemind,
    this.reminderLabel,
  });

  List<PopupMenuEntry<String>> _menuItems() {
    final items = <PopupMenuEntry<String>>[];
    if (onEdit != null) {
      items.add(
        const PopupMenuItem(
          value: 'edit',
          height: 48,
          child: Text('Editar tarefa', style: TextStyle(fontSize: 15)),
        ),
      );
    }
    if (onRemind != null) {
      items.add(
        PopupMenuItem(
          value: 'remind',
          child: Text(reminderLabel ?? 'Agendar lembrete'),
        ),
      );
    }
    if (onCancel != null) {
      items.add(
        const PopupMenuItem(value: 'cancel', child: Text('Cancelar tarefa')),
      );
    }
    if (onDelete != null) {
      items.add(
        const PopupMenuItem(value: 'delete', child: Text('Excluir tarefa')),
      );
    }
    return items;
  }

  @override
  Widget build(BuildContext context) {
    final subtitleParts = <String>[];
    final assigneeId = task.assigneeId;
    if (task.scope == HouseholdTaskScope.shared && assigneeId != null) {
      subtitleParts.add(
        controller.memberName(assigneeId, currentUserId: currentUserId),
      );
    }
    final category = task.taskCategory?.trim();
    if (category != null && category.isNotEmpty) subtitleParts.add(category);
    if (task.dueAt != null) subtitleParts.add(_taskTime(task.dueAt!));
    if (subtitleParts.isEmpty) subtitleParts.add('Sem horário');
    if (task.isRecurring) {
      subtitleParts.add(
        task.repeatEveryDays == 1
            ? 'repete diariamente'
            : 'repete a cada ${task.repeatEveryDays} dias',
      );
    }
    if (task.belongsToRoutine) {
      subtitleParts.add('Etapa ${(task.routineStepIndex ?? 0) + 1}');
    }

    final accent = task.isCompleted
        ? DuoColors.success
        : task.isManuallyMarkedOverdue ||
              (task.isPending &&
                  task.dueAt != null &&
                  task.dueAt!.isBefore(DateTime.now()))
        ? DuoColors.error
        : DuoColors.orbitAccent;
    return InkWell(
      onTap: onOpen,
      borderRadius: BorderRadius.circular(14),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(13, 12, 5, 12),
        child: Row(
          children: [
            Container(
              width: 46,
              height: 46,
              decoration: BoxDecoration(
                color: accent.withValues(alpha: .13),
                borderRadius: BorderRadius.circular(14),
              ),
              child: Icon(
                task.belongsToRoutine
                    ? Icons.account_tree_rounded
                    : task.isRecurring
                    ? Icons.event_repeat_rounded
                    : task.listId != null
                    ? Icons.list_alt_rounded
                    : Icons.check_circle_outline_rounded,
                color: accent,
                size: 22,
              ),
            ),
            const SizedBox(width: 11),
            Expanded(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    task.title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: task.isCompleted
                          ? DuoColors.orbitTextSecondary
                          : DuoColors.orbitTextPrimary,
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                      decoration: task.isCompleted
                          ? TextDecoration.lineThrough
                          : null,
                    ),
                  ),
                  if (subtitleParts.isNotEmpty) ...[
                    const SizedBox(height: 4),
                    Text(
                      subtitleParts.join(' • '),
                      // Keep all task metadata readable even on narrow screens.
                      // The card grows vertically instead of truncating details.
                      style: TextStyle(
                        color:
                            task.dueAt != null &&
                                task.dueAt!.isBefore(DateTime.now()) &&
                                task.isPending
                            ? DuoColors.error
                            : DuoColors.orbitTextSecondary,
                        fontSize: 11.5,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ],
                ],
              ),
            ),
            if (task.scope == HouseholdTaskScope.shared &&
                assigneeId != null) ...[
              const SizedBox(width: 7),
              _MemberAvatar(
                name: controller.memberName(
                  assigneeId,
                  currentUserId: currentUserId,
                ),
                photoUrl: controller.memberPhotoUrl(assigneeId),
              ),
            ],
            if (task.isPending)
              IconButton(
                onPressed: onComplete,
                visualDensity: VisualDensity.compact,
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints.tightFor(
                  width: 44,
                  height: 48,
                ),
                tooltip: 'Concluir',
                icon: Icon(
                  Icons.radio_button_unchecked_rounded,
                  color: accent,
                  size: 22,
                ),
              ),
            if (!task.isPending)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8),
                child: Icon(
                  task.isCompleted
                      ? Icons.check_circle_rounded
                      : Icons.cancel_outlined,
                  color: task.isCompleted
                      ? DuoColors.success
                      : DuoColors.orbitTextSecondary,
                  size: 22,
                ),
              ),
            if (_menuItems().isNotEmpty)
              RoutinesContextMenu(
                tooltip: 'Opções da tarefa ${task.title}',
                items: _menuItems(),
                onSelected: (value) {
                  if (value == 'edit') onEdit?.call();
                  if (value == 'remind') onRemind?.call();
                  if (value == 'cancel') onCancel?.call();
                  if (value == 'delete') onDelete?.call();
                },
              ),
          ],
        ),
      ),
    );
  }
}

class _MemberAvatar extends StatelessWidget {
  final String name;
  final String? photoUrl;

  const _MemberAvatar({required this.name, this.photoUrl});

  @override
  Widget build(BuildContext context) {
    final normalizedPhoto = photoUrl?.trim();
    return CircleAvatar(
      radius: 14,
      backgroundColor: DuoColors.orbitAccent.withValues(alpha: .18),
      backgroundImage: normalizedPhoto == null || normalizedPhoto.isEmpty
          ? null
          : NetworkImage(normalizedPhoto),
      child: normalizedPhoto == null || normalizedPhoto.isEmpty
          ? Text(
              name.isEmpty ? '?' : name.characters.first.toUpperCase(),
              style: const TextStyle(
                color: DuoColors.orbitAccent,
                fontSize: 10,
                fontWeight: FontWeight.w800,
              ),
            )
          : null,
    );
  }
}

String _taskTime(DateTime date) {
  final hour = date.hour.toString().padLeft(2, '0');
  final minute = date.minute.toString().padLeft(2, '0');
  return '$hour:$minute';
}

const _taskCategoryOptions = ['Casa', 'Trabalho', 'Pessoal'];

_TaskRecurrence _recurrenceFromRepeatEveryDays(int? days) {
  if (days == null || days <= 0) return _TaskRecurrence.once;
  if (days == 1) return _TaskRecurrence.daily;
  if (days == 7) return _TaskRecurrence.weekly;
  return _TaskRecurrence.custom;
}

String _weekdayLabel(int weekday) => const [
  'Segunda-feira',
  'Terça-feira',
  'Quarta-feira',
  'Quinta-feira',
  'Sexta-feira',
  'Sábado',
  'Domingo',
][weekday - 1];
