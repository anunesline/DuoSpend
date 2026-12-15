import '../models/household_task.dart';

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
