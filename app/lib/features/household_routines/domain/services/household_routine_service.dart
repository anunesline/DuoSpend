import 'package:uuid/uuid.dart';

import '../models/household_routine.dart';
import '../models/household_task.dart';
import '../repositories/household_routine_repository.dart';
import '../repositories/household_task_repository.dart';

class HouseholdRoutineService {
  final HouseholdTaskRepository taskRepository;
  final HouseholdRoutineRepository routineRepository;
  final Uuid uuid;

  const HouseholdRoutineService({
    required this.taskRepository,
    required this.routineRepository,
    this.uuid = const Uuid(),
  });

  /// Stable id of the task that follows [previousTaskId] (next routine step,
  /// next routine cycle or next recurrence). Two devices completing the same
  /// task therefore converge on one follow-up instead of creating duplicates.
  String followUpTaskId(String previousTaskId) => uuid.v5(
    Namespace.url.value,
    'orbit:household_task:follow_up:$previousTaskId',
  );

  Future<HouseholdTask> startRoutine({
    required HouseholdRoutine routine,
    required HouseholdTaskScope scope,
    required DateTime startsAt,
  }) async {
    final existing = await taskRepository.findPendingRoutineStep(
      routineId: routine.id,
      stepIndex: 0,
      scopeId: routine.scopeId,
    );
    if (existing != null) return existing;

    final task = firstTaskFor(
      routine: routine,
      scope: scope,
      startsAt: startsAt,
    );
    await taskRepository.saveTask(task);
    return task;
  }

  /// First occurrence of a routine, without persisting it.
  HouseholdTask firstTaskFor({
    required HouseholdRoutine routine,
    required HouseholdTaskScope scope,
    required DateTime startsAt,
  }) => _buildTask(
    id: uuid.v4(),
    routine: routine,
    step: routine.stepAt(0)!,
    stepIndex: 0,
    scope: scope,
    dueAt: startsAt,
    createdAt: startsAt,
  );

  /// Saves a new routine and its first occurrence together when the store
  /// supports it, so a routine is never left without its first step.
  Future<HouseholdTask> createRoutine({
    required HouseholdRoutine routine,
    required HouseholdTaskScope scope,
    required DateTime startsAt,
  }) async {
    final store = routineRepository;
    if (store is HouseholdRoutineCreationStore) {
      final firstTask = firstTaskFor(
        routine: routine,
        scope: scope,
        startsAt: startsAt,
      );
      await (store as HouseholdRoutineCreationStore).createRoutineWithFirstTask(
        routine: routine,
        firstTask: firstTask,
      );
      return firstTask;
    }
    await routineRepository.saveRoutine(routine);
    return startRoutine(routine: routine, scope: scope, startsAt: startsAt);
  }

  Future<HouseholdTask?> completeTask({
    required String taskId,
    required DateTime completedAt,
    String? completedByUserId,
  }) async {
    final task = await taskRepository.getTaskById(taskId);
    if (task == null) throw StateError('Household task not found: $taskId');
    if (!task.isPending) return null;

    final plan = await _planFollowUp(task: task, completedAt: completedAt);
    HouseholdTask complete(HouseholdTask current) =>
        current.complete(completedAt, completedByUserId: completedByUserId);

    final store = taskRepository;
    if (store is HouseholdTaskCompletionStore) {
      final commit = await (store as HouseholdTaskCompletionStore)
          .commitCompletion(
            taskId: task.id,
            complete: complete,
            next: plan.create,
          );
      if (!commit.completed) return null;
      return commit.next ?? plan.existing;
    }

    await taskRepository.saveTask(complete(task));
    final next = plan.create;
    if (next != null) {
      final stored = await taskRepository.getTaskById(next.id);
      if (stored != null) return stored;
      await taskRepository.saveTask(next);
    }
    return next ?? plan.existing;
  }

  /// Decides what follows [task]: an already pending occurrence to reuse
  /// ([existing]) or a new task to create atomically with the completion.
  Future<({HouseholdTask? existing, HouseholdTask? create})> _planFollowUp({
    required HouseholdTask task,
    required DateTime completedAt,
  }) async {
    const none = (existing: null, create: null);
    if (!task.belongsToRoutine) {
      if (!task.isRecurring) return none;
      final nextDueAt = completedAt.add(Duration(days: task.repeatEveryDays!));
      return (
        existing: null,
        create: HouseholdTask(
          id: followUpTaskId(task.id),
          scopeId: task.scopeId,
          scope: task.scope,
          title: task.title,
          notes: task.notes,
          assigneeId: task.assigneeId,
          status: HouseholdTaskStatus.pending,
          dueAt: nextDueAt,
          repeatEveryDays: task.repeatEveryDays,
          listId: task.listId,
          taskCategory: task.taskCategory,
          reminderMinutesBefore: task.reminderMinutesBefore,
          createdAt: completedAt.toUtc(),
          updatedAt: completedAt,
          previousTaskId: task.id,
        ),
      );
    }

    final routine = await routineRepository.getRoutineById(task.routineId!);
    if (routine == null) return none;

    final currentStepIndex = task.routineStepIndex!;
    final nextStep = routine.nextStepAfter(currentStepIndex);
    if (nextStep != null) {
      final existing = await taskRepository.findPendingRoutineStep(
        routineId: routine.id,
        stepIndex: currentStepIndex + 1,
        scopeId: task.scopeId,
      );
      if (existing != null && existing.id != task.id) {
        return (existing: existing, create: null);
      }
      return (
        existing: null,
        create: _buildTask(
          id: followUpTaskId(task.id),
          routine: routine,
          step: nextStep,
          stepIndex: currentStepIndex + 1,
          scope: task.scope,
          dueAt: completedAt.add(nextStep.delayAfterPrevious),
          createdAt: completedAt,
          previousTaskId: task.id,
        ),
      );
    }

    if (!routine.isRecurring) return none;

    final existingFirst = await taskRepository.findPendingRoutineStep(
      routineId: routine.id,
      stepIndex: 0,
      scopeId: task.scopeId,
    );
    // The task being completed is still pending at planning time; it is
    // never its own follow-up (single-step recurring routines).
    if (existingFirst != null && existingFirst.id != task.id) {
      return (existing: existingFirst, create: null);
    }

    return (
      existing: null,
      create: _buildTask(
        id: followUpTaskId(task.id),
        routine: routine,
        step: routine.stepAt(0)!,
        stepIndex: 0,
        scope: task.scope,
        dueAt: completedAt.add(Duration(days: routine.repeatEveryDays!)),
        createdAt: completedAt,
        previousTaskId: task.id,
      ),
    );
  }

  HouseholdTask _buildTask({
    required String id,
    required HouseholdRoutine routine,
    required HouseholdRoutineStep step,
    required int stepIndex,
    required HouseholdTaskScope scope,
    required DateTime dueAt,
    required DateTime createdAt,
    String? previousTaskId,
  }) {
    return HouseholdTask(
      id: id,
      scopeId: routine.scopeId,
      scope: scope,
      title: step.title,
      notes: step.notes,
      assigneeId: step.assigneeId,
      status: HouseholdTaskStatus.pending,
      dueAt: dueAt,
      createdAt: createdAt.toUtc(),
      updatedAt: createdAt,
      routineId: routine.id,
      routineStepIndex: stepIndex,
      previousTaskId: previousTaskId,
    );
  }

  /// Reopens a completed task (A02/1B). The follow-up created by its
  /// completion is removed if still pending; the reopen is refused if it
  /// already advanced. Each reopen appends one history entry.
  Future<HouseholdTaskReopenCommit> reopenTask({
    required String taskId,
    required String actorUserId,
    required DateTime at,
  }) async {
    final store = taskRepository;
    if (store is! HouseholdTaskHistoryStore) {
      throw UnsupportedError('Task store cannot record reopen history.');
    }
    final task = await taskRepository.getTaskById(taskId);
    if (task == null) throw StateError('Household task not found: $taskId');
    // Deterministic follow-up plus any older follow-up linked by
    // previousTaskId (tasks completed before follow-up ids were stable).
    final candidates = {
      followUpTaskId(taskId),
      for (final other in await taskRepository.getTasksByScope(task.scopeId))
        if (other.previousTaskId == taskId) other.id,
    };
    return (store as HouseholdTaskHistoryStore).commitReopen(
      taskId: taskId,
      followUpCandidateIds: candidates,
      actorUserId: actorUserId,
      at: at,
    );
  }

  Future<void> cancelTask({
    required String taskId,
    required DateTime cancelledAt,
  }) async {
    final task = await taskRepository.getTaskById(taskId);
    if (task == null) throw StateError('Household task not found: $taskId');
    if (!task.isPending) return;
    await taskRepository.saveTask(task.cancel(cancelledAt));
  }
}
