import 'package:cloud_firestore/cloud_firestore.dart';

import '../../domain/models/household_task.dart';
import '../../domain/models/household_task_event.dart';
import '../../domain/repositories/household_task_repository.dart';

class FirestoreHouseholdTaskRepository
    implements
        HouseholdTaskRepository,
        HouseholdTaskCompletionStore,
        HouseholdTaskHistoryStore {
  final FirebaseFirestore firestore;

  FirestoreHouseholdTaskRepository({FirebaseFirestore? firestore})
    : firestore = firestore ?? FirebaseFirestore.instance;

  CollectionReference<Map<String, dynamic>> get _collection =>
      firestore.collection('household_tasks');

  @override
  Future<void> saveTask(HouseholdTask task) async {
    await _collection.doc(task.id).set(task.toMap());
  }

  @override
  Future<HouseholdTaskCompletionCommit> commitCompletion({
    required String taskId,
    required HouseholdTask Function(HouseholdTask current) complete,
    HouseholdTask? next,
  }) => firestore.runTransaction((transaction) async {
    final taskReference = _collection.doc(taskId);
    final nextReference = next == null ? null : _collection.doc(next.id);
    // Every read happens before the first write of the transaction.
    final snapshot = await transaction.get(taskReference);
    final nextSnapshot = nextReference == null
        ? null
        : await transaction.get(nextReference);
    final data = snapshot.data();
    if (!snapshot.exists || data == null) {
      throw StateError('Household task not found: $taskId');
    }
    final current = HouseholdTask.fromMap(data);
    if (!current.isPending) {
      return const HouseholdTaskCompletionCommit(completed: false);
    }
    transaction.set(taskReference, complete(current).toMap());
    if (next == null) {
      return const HouseholdTaskCompletionCommit(completed: true);
    }
    final storedNext = nextSnapshot?.data();
    if (nextSnapshot != null && nextSnapshot.exists && storedNext != null) {
      return HouseholdTaskCompletionCommit(
        completed: true,
        next: HouseholdTask.fromMap(storedNext),
      );
    }
    transaction.set(nextReference!, next.toMap());
    return HouseholdTaskCompletionCommit(completed: true, next: next);
  });

  CollectionReference<Map<String, dynamic>> get _events =>
      firestore.collection('household_task_events');

  @override
  Future<HouseholdTaskReopenCommit> commitReopen({
    required String taskId,
    required Iterable<String> followUpCandidateIds,
    required String actorUserId,
    required DateTime at,
  }) => firestore.runTransaction((transaction) async {
    final taskReference = _collection.doc(taskId);
    final candidateReferences = {
      for (final id in followUpCandidateIds)
        if (id != taskId) id: _collection.doc(id),
    };
    // Every read happens before the first write of the transaction.
    final snapshot = await transaction.get(taskReference);
    final candidates = <DocumentSnapshot<Map<String, dynamic>>>[
      for (final reference in candidateReferences.values)
        await transaction.get(reference),
    ];
    final data = snapshot.data();
    if (!snapshot.exists || data == null) {
      throw StateError('Household task not found: $taskId');
    }
    final current = HouseholdTask.fromMap(data);
    if (!current.isCompleted) {
      return const HouseholdTaskReopenCommit.refused(
        HouseholdTaskReopenRefusal.notCompleted,
      );
    }
    final followUps = [
      for (final candidate in candidates)
        if (candidate.exists && candidate.data() != null)
          HouseholdTask.fromMap(candidate.data()!),
    ].where((task) => task.previousTaskId == taskId).toList();
    if (followUps.any((task) => !task.isPending)) {
      return const HouseholdTaskReopenCommit.refused(
        HouseholdTaskReopenRefusal.followUpAdvanced,
      );
    }
    final reopened = current.reopen(at: at, byUserId: actorUserId);
    final event = HouseholdTaskEvent.reopened(
      completed: current,
      reopened: reopened,
    );
    for (final followUp in followUps) {
      transaction.delete(_collection.doc(followUp.id));
    }
    transaction.set(taskReference, reopened.toMap());
    transaction.set(_events.doc(event.id), event.toMap());
    return HouseholdTaskReopenCommit.reopened(
      task: reopened,
      event: event,
      removedFollowUpIds: [for (final task in followUps) task.id],
    );
  });

  @override
  Future<List<HouseholdTaskEvent>> getTaskEvents({
    required String taskId,
    required String scopeId,
  }) async {
    final snapshot = await _events
        .where('scopeId', isEqualTo: scopeId)
        .where('taskId', isEqualTo: taskId)
        .get();
    return snapshot.docs
        .map((doc) => HouseholdTaskEvent.fromMap(doc.data()))
        .toList()
      ..sort((a, b) => a.sequence.compareTo(b.sequence));
  }

  @override
  Future<void> deleteTask(String taskId) => _collection.doc(taskId).delete();

  @override
  Future<HouseholdTask?> getTaskById(String taskId) async {
    final snapshot = await _collection.doc(taskId).get();
    final data = snapshot.data();

    if (!snapshot.exists || data == null) {
      return null;
    }

    return HouseholdTask.fromMap(data);
  }

  @override
  Future<List<HouseholdTask>> getTasksByScope(String scopeId) async {
    final snapshot = await _collection
        .where('scopeId', isEqualTo: scopeId)
        .get();
    final tasks = snapshot.docs
        .map((doc) => HouseholdTask.fromMap(doc.data()))
        .toList();

    tasks.sort((a, b) {
      final aDate = a.dueAt ?? a.createdAt;
      final bDate = b.dueAt ?? b.createdAt;
      return aDate.compareTo(bDate);
    });

    return tasks;
  }

  @override
  Future<List<HouseholdTask>> getPendingTasksByScope(String scopeId) async {
    final tasks = await getTasksByScope(scopeId);
    return tasks.where((task) => task.isPending).toList();
  }

  @override
  Future<HouseholdTask?> findPendingRoutineStep({
    required String routineId,
    required int stepIndex,
    required String scopeId,
  }) async {
    final tasks = await getTasksByScope(scopeId);

    for (final task in tasks) {
      if (task.routineId == routineId &&
          task.routineStepIndex == stepIndex &&
          task.isPending) {
        return task;
      }
    }

    return null;
  }
}
