import '../models/household_task.dart';
import '../models/household_task_event.dart';

abstract class HouseholdTaskRepository {
  Future<void> saveTask(HouseholdTask task);
  Future<void> deleteTask(String taskId) => throw UnimplementedError();

  Future<HouseholdTask?> getTaskById(String taskId);

  Future<List<HouseholdTask>> getTasksByScope(String scopeId);

  Future<List<HouseholdTask>> getPendingTasksByScope(String scopeId);

  Future<HouseholdTask?> findPendingRoutineStep({
    required String routineId,
    required int stepIndex,
    required String scopeId,
  });
}

/// Result of an atomic completion: [completed] is false when the task was no
/// longer pending (for example, the other member completed it first).
class HouseholdTaskCompletionCommit {
  final bool completed;
  final HouseholdTask? next;

  const HouseholdTaskCompletionCommit({required this.completed, this.next});
}

/// Optional capability of a task store that can complete a task and create
/// its follow-up (next routine step or recurrence) in one atomic write.
abstract class HouseholdTaskCompletionStore {
  /// Re-reads the task inside the write, applies [complete] only if it is
  /// still pending, and creates [next] unless a document with its id exists
  /// (in which case the stored follow-up is returned).
  Future<HouseholdTaskCompletionCommit> commitCompletion({
    required String taskId,
    required HouseholdTask Function(HouseholdTask current) complete,
    HouseholdTask? next,
  });
}

/// Why a reopen did not happen.
enum HouseholdTaskReopenRefusal { notCompleted, followUpAdvanced }

class HouseholdTaskReopenCommit {
  final HouseholdTask? task;
  final HouseholdTaskEvent? event;
  final List<String> removedFollowUpIds;
  final HouseholdTaskReopenRefusal? refusal;

  const HouseholdTaskReopenCommit.reopened({
    required HouseholdTask this.task,
    required HouseholdTaskEvent this.event,
    this.removedFollowUpIds = const [],
  }) : refusal = null;

  const HouseholdTaskReopenCommit.refused(HouseholdTaskReopenRefusal this.refusal)
    : task = null,
      event = null,
      removedFollowUpIds = const [];

  bool get reopened => refusal == null;
}

/// Optional capability: reopens a completed task and appends its history
/// entry in one atomic write, removing a follow-up (next step/occurrence)
/// that is still pending. Refuses when a follow-up already advanced.
abstract class HouseholdTaskHistoryStore {
  Future<HouseholdTaskReopenCommit> commitReopen({
    required String taskId,
    required Iterable<String> followUpCandidateIds,
    required String actorUserId,
    required DateTime at,
  });

  /// Append-only history of [taskId], oldest first.
  Future<List<HouseholdTaskEvent>> getTaskEvents({
    required String taskId,
    required String scopeId,
  });
}
