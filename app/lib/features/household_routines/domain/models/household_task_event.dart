import '../../../../core/app_version/client_build.dart';
import 'household_task.dart';
import 'household_timestamp.dart';

/// Append-only history entry of a household task (A02/1B). Today the only
/// type is `reopened`: one entry per reopen, never overwritten, recording the
/// completion that was undone, who reopened the task and when.
class HouseholdTaskEvent {
  static const reopenedType = 'reopened';

  final String id;
  final String taskId;
  final String scopeId;
  final String type;
  final int sequence;
  final String? previousCompletedAt;
  final String? previousCompletedByUserId;
  final String actorUserId;
  final DateTime createdAt;

  const HouseholdTaskEvent({
    required this.id,
    required this.taskId,
    required this.scopeId,
    required this.type,
    required this.sequence,
    required this.actorUserId,
    required this.createdAt,
    this.previousCompletedAt,
    this.previousCompletedByUserId,
  });

  /// Deterministic id: a task's Nth reopen has exactly one history entry.
  static String reopenIdFor(String taskId, int sequence) =>
      'reopen_${taskId}_$sequence';

  /// History entry for reopening [completed] into [reopened].
  factory HouseholdTaskEvent.reopened({
    required HouseholdTask completed,
    required HouseholdTask reopened,
  }) => HouseholdTaskEvent(
    id: reopenIdFor(completed.id, reopened.reopenCount),
    taskId: completed.id,
    scopeId: completed.scopeId,
    type: reopenedType,
    sequence: reopened.reopenCount,
    // Same wire format as the task's completedAt, so it matches byte for byte.
    previousCompletedAt: completed.toMap()['completedAt'] as String?,
    previousCompletedByUserId: completed.completedByUserId,
    actorUserId: reopened.reopenedByUserId!,
    createdAt: reopened.reopenedAt!,
  );

  DateTime? get previousCompletedAtValue =>
      HouseholdTimestamp.tryParse(previousCompletedAt);

  Map<String, dynamic> toMap() => {
    'id': id,
    'taskId': taskId,
    'scopeId': scopeId,
    'type': type,
    'sequence': sequence,
    'previousCompletedAt': previousCompletedAt,
    'previousCompletedByUserId': previousCompletedByUserId,
    'actorUserId': actorUserId,
    'createdAt': HouseholdTimestamp.encodeUpdatedAt(createdAt),
    'clientBuild': kOrbitClientBuild,
  };

  factory HouseholdTaskEvent.fromMap(Map<String, dynamic> map) =>
      HouseholdTaskEvent(
        id: map['id']?.toString() ?? '',
        taskId: map['taskId']?.toString() ?? '',
        scopeId: map['scopeId']?.toString() ?? '',
        type: map['type']?.toString() ?? '',
        sequence: map['sequence'] is int
            ? map['sequence'] as int
            : int.tryParse(map['sequence']?.toString() ?? '') ?? 0,
        previousCompletedAt: map['previousCompletedAt']?.toString(),
        previousCompletedByUserId: map['previousCompletedByUserId']?.toString(),
        actorUserId: map['actorUserId']?.toString() ?? '',
        createdAt:
            HouseholdTimestamp.tryParse(map['createdAt']) ?? DateTime.now(),
      );
}
