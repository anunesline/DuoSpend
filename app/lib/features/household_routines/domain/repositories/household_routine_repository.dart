import '../models/household_routine.dart';
import '../models/household_task.dart';

abstract class HouseholdRoutineRepository {
  Future<void> saveRoutine(HouseholdRoutine routine);

  Future<void> deleteRoutine(String routineId);

  Future<HouseholdRoutine?> getRoutineById(String routineId);

  Future<List<HouseholdRoutine>> getRoutinesByScope(String scopeId);
}

/// Optional capability of a routine store that saves a new routine together
/// with its first occurrence in one atomic write.
abstract class HouseholdRoutineCreationStore {
  Future<void> createRoutineWithFirstTask({
    required HouseholdRoutine routine,
    required HouseholdTask firstTask,
  });
}
