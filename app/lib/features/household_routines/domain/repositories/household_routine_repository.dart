import '../models/household_routine.dart';

abstract class HouseholdRoutineRepository {
  Future<void> saveRoutine(HouseholdRoutine routine);

  Future<void> deleteRoutine(String routineId);

  Future<HouseholdRoutine?> getRoutineById(String routineId);

  Future<List<HouseholdRoutine>> getRoutinesByScope(String scopeId);
}
