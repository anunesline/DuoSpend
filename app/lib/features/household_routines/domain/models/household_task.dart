import '../../../../core/app_version/client_build.dart';
import 'household_timestamp.dart';

enum HouseholdTaskStatus { pending, completed, cancelled }

enum HouseholdTaskScope { personal, shared }

class HouseholdTask {
  final String id;
  final String scopeId;
  final HouseholdTaskScope scope;
  final String title;
  final String? notes;
  final String? assigneeId;
  final HouseholdTaskStatus status;
  final DateTime? dueAt;
  final int? repeatEveryDays;
  final DateTime createdAt;
  final DateTime updatedAt;
  final DateTime? completedAt;
  final String? completedByUserId;
  final String? listId;
  final String? taskCategory;
  final int? reminderMinutesBefore;
  final DateTime? lastRemindedAt;
  final String? lastRemindedByUserId;
  final DateTime? markedOverdueAt;
  final String? routineId;
  final int? routineStepIndex;
  final String? previousTaskId;

  /// Number of times this task was reopened. Each reopen is recorded as an
  /// append-only `household_task_events` document (A02/1B).
  final int reopenCount;
  final DateTime? reopenedAt;
  final String? reopenedByUserId;

  const HouseholdTask({
    required this.id,
    required this.scopeId,
    required this.scope,
    required this.title,
    required this.status,
    required this.createdAt,
    required this.updatedAt,
    this.notes,
    this.assigneeId,
    this.dueAt,
    this.repeatEveryDays,
    this.completedAt,
    this.completedByUserId,
    this.listId,
    this.taskCategory,
    this.reminderMinutesBefore,
    this.lastRemindedAt,
    this.lastRemindedByUserId,
    this.markedOverdueAt,
    this.routineId,
    this.routineStepIndex,
    this.previousTaskId,
    this.reopenCount = 0,
    this.reopenedAt,
    this.reopenedByUserId,
  });

  bool get isPending => status == HouseholdTaskStatus.pending;
  bool get isCompleted => status == HouseholdTaskStatus.completed;
  bool get isCancelled => status == HouseholdTaskStatus.cancelled;
  bool get belongsToRoutine => routineId != null && routineStepIndex != null;
  bool get isRecurring => repeatEveryDays != null && repeatEveryDays! > 0;
  bool get isManuallyMarkedOverdue => isPending && markedOverdueAt != null;

  HouseholdTask complete(DateTime completedAt, {String? completedByUserId}) {
    if (!isPending) return this;
    return copyWith(
      status: HouseholdTaskStatus.completed,
      completedAt: completedAt,
      completedByUserId: completedByUserId,
      updatedAt: completedAt,
    );
  }

  /// Completed → pending. The previous completion is kept in the task's
  /// append-only history (`household_task_events`), not on the task itself.
  HouseholdTask reopen({required DateTime at, required String byUserId}) {
    if (!isCompleted) return this;
    return HouseholdTask(
      id: id,
      scopeId: scopeId,
      scope: scope,
      title: title,
      notes: notes,
      assigneeId: assigneeId,
      status: HouseholdTaskStatus.pending,
      dueAt: dueAt,
      repeatEveryDays: repeatEveryDays,
      createdAt: createdAt,
      updatedAt: at,
      listId: listId,
      taskCategory: taskCategory,
      reminderMinutesBefore: reminderMinutesBefore,
      lastRemindedAt: lastRemindedAt,
      lastRemindedByUserId: lastRemindedByUserId,
      markedOverdueAt: markedOverdueAt,
      routineId: routineId,
      routineStepIndex: routineStepIndex,
      previousTaskId: previousTaskId,
      reopenCount: reopenCount + 1,
      reopenedAt: at.toUtc(),
      reopenedByUserId: byUserId,
    );
  }

  HouseholdTask cancel(DateTime cancelledAt) {
    if (!isPending) return this;
    return copyWith(
      status: HouseholdTaskStatus.cancelled,
      updatedAt: cancelledAt,
    );
  }

  HouseholdTask copyWith({
    String? id,
    String? scopeId,
    HouseholdTaskScope? scope,
    String? title,
    String? notes,
    String? assigneeId,
    HouseholdTaskStatus? status,
    DateTime? dueAt,
    int? repeatEveryDays,
    DateTime? createdAt,
    DateTime? updatedAt,
    DateTime? completedAt,
    String? completedByUserId,
    String? listId,
    String? taskCategory,
    int? reminderMinutesBefore,
    DateTime? lastRemindedAt,
    String? lastRemindedByUserId,
    DateTime? markedOverdueAt,
    String? routineId,
    int? routineStepIndex,
    String? previousTaskId,
    int? reopenCount,
    DateTime? reopenedAt,
    String? reopenedByUserId,
  }) {
    return HouseholdTask(
      id: id ?? this.id,
      scopeId: scopeId ?? this.scopeId,
      scope: scope ?? this.scope,
      title: title ?? this.title,
      notes: notes ?? this.notes,
      assigneeId: assigneeId ?? this.assigneeId,
      status: status ?? this.status,
      dueAt: dueAt ?? this.dueAt,
      repeatEveryDays: repeatEveryDays ?? this.repeatEveryDays,
      createdAt: createdAt ?? this.createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
      completedAt: completedAt ?? this.completedAt,
      completedByUserId: completedByUserId ?? this.completedByUserId,
      listId: listId ?? this.listId,
      taskCategory: taskCategory ?? this.taskCategory,
      reminderMinutesBefore:
          reminderMinutesBefore ?? this.reminderMinutesBefore,
      lastRemindedAt: lastRemindedAt ?? this.lastRemindedAt,
      lastRemindedByUserId: lastRemindedByUserId ?? this.lastRemindedByUserId,
      markedOverdueAt: markedOverdueAt ?? this.markedOverdueAt,
      routineId: routineId ?? this.routineId,
      routineStepIndex: routineStepIndex ?? this.routineStepIndex,
      previousTaskId: previousTaskId ?? this.previousTaskId,
      reopenCount: reopenCount ?? this.reopenCount,
      reopenedAt: reopenedAt ?? this.reopenedAt,
      reopenedByUserId: reopenedByUserId ?? this.reopenedByUserId,
    );
  }

  Map<String, dynamic> toMap() => {
    'id': id,
    'scopeId': scopeId,
    'scope': scope.name,
    'title': title,
    'notes': notes,
    'assigneeId': assigneeId,
    'status': status.name,
    'dueAt': dueAt?.toIso8601String(),
    'repeatEveryDays': repeatEveryDays,
    'createdAt': HouseholdTimestamp.encodeCreatedAt(createdAt),
    'updatedAt': HouseholdTimestamp.encodeUpdatedAt(updatedAt),
    'completedAt': completedAt?.toIso8601String(),
    'completedByUserId': completedByUserId,
    'listId': listId,
    'taskCategory': taskCategory,
    'reminderMinutesBefore': reminderMinutesBefore,
    'lastRemindedAt': lastRemindedAt?.toIso8601String(),
    'lastRemindedByUserId': lastRemindedByUserId,
    'markedOverdueAt': markedOverdueAt?.toIso8601String(),
    'routineId': routineId,
    'routineStepIndex': routineStepIndex,
    'previousTaskId': previousTaskId,
    'reopenCount': reopenCount,
    'reopenedAt': reopenedAt == null
        ? null
        : HouseholdTimestamp.encodeUpdatedAt(reopenedAt!),
    'reopenedByUserId': reopenedByUserId,
    'clientBuild': kOrbitClientBuild,
  };

  factory HouseholdTask.fromMap(Map<String, dynamic> map) {
    final times = HouseholdTimestamp.readPair(
      map['createdAt'],
      map['updatedAt'],
    );
    return HouseholdTask(
      id: map['id']?.toString() ?? '',
      scopeId: map['scopeId']?.toString() ?? '',
      scope: _scopeFromValue(
        map['scope']?.toString(),
        map['scopeId']?.toString() ?? '',
      ),
      title: map['title']?.toString() ?? '',
      notes: map['notes']?.toString(),
      assigneeId: map['assigneeId']?.toString(),
      status: _statusFromValue(map['status']?.toString()),
      dueAt: _dateFromValue(map['dueAt']),
      repeatEveryDays: _intFromValue(map['repeatEveryDays']),
      createdAt: times.createdAt,
      updatedAt: times.updatedAt,
      completedAt: _dateFromValue(map['completedAt']),
      completedByUserId: map['completedByUserId']?.toString(),
      listId: map['listId']?.toString(),
      taskCategory: map['taskCategory']?.toString(),
      reminderMinutesBefore: _intFromValue(map['reminderMinutesBefore']),
      lastRemindedAt: _dateFromValue(map['lastRemindedAt']),
      lastRemindedByUserId: map['lastRemindedByUserId']?.toString(),
      markedOverdueAt: _dateFromValue(map['markedOverdueAt']),
      routineId: map['routineId']?.toString(),
      routineStepIndex: _intFromValue(map['routineStepIndex']),
      previousTaskId: map['previousTaskId']?.toString(),
      reopenCount: _intFromValue(map['reopenCount']) ?? 0,
      reopenedAt: _dateFromValue(map['reopenedAt']),
      reopenedByUserId: map['reopenedByUserId']?.toString(),
    );
  }

  /// Legacy documents without `scope` derive it from the scopeId prefix, so
  /// rewriting them keeps `scope` coherent with `scopeId`.
  static HouseholdTaskScope _scopeFromValue(String? value, String scopeId) =>
      HouseholdTaskScope.values.firstWhere(
        (item) => item.name == value,
        orElse: () => scopeId.trim().startsWith('user:') || scopeId.trim().isEmpty
            ? HouseholdTaskScope.personal
            : HouseholdTaskScope.shared,
      );

  static HouseholdTaskStatus _statusFromValue(String? value) =>
      HouseholdTaskStatus.values.firstWhere(
        (item) => item.name == value,
        orElse: () => HouseholdTaskStatus.pending,
      );

  static DateTime? _dateFromValue(dynamic value) =>
      HouseholdTimestamp.tryParse(value);

  static int? _intFromValue(dynamic value) {
    if (value is int) return value;
    return int.tryParse(value?.toString() ?? '');
  }
}
