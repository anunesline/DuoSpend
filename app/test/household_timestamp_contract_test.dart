import 'package:cloud_firestore/cloud_firestore.dart' show Timestamp;
import 'package:flutter_test/flutter_test.dart';

import 'package:app/features/household_routines/domain/models/household_list.dart';
import 'package:app/features/household_routines/domain/models/household_list_item.dart';
import 'package:app/features/household_routines/domain/models/household_routine.dart';
import 'package:app/features/household_routines/domain/models/household_task.dart';
import 'package:app/features/household_routines/domain/models/household_timestamp.dart';

final _utcIso = RegExp(
  r'^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(\.\d{1,6})?Z$',
);

Map<String, dynamic> _task(Map<String, dynamic> times) => {
  'id': 't1',
  'scopeId': 'user:aline',
  'scope': 'personal',
  'title': 'Lavar louça',
  'status': 'pending',
  ...times,
};

void main() {
  group('HouseholdTimestamp.tryParse', () {
    test('accepts legacy local strings, UTC strings, DateTime and Timestamp', () {
      final local = HouseholdTimestamp.tryParse('2026-12-15T12:53:00.000')!;
      expect(local.isUtc, isFalse);
      expect(local.hour, 12);

      final utc = HouseholdTimestamp.tryParse('2026-12-15T15:53:00.000Z')!;
      expect(utc.isUtc, isTrue);
      expect(utc.hour, 15);

      final dateTime = DateTime.utc(2026, 12, 15, 10);
      expect(HouseholdTimestamp.tryParse(dateTime), dateTime);

      final timestamp = Timestamp.fromDate(DateTime.utc(2026, 12, 15, 9));
      expect(
        HouseholdTimestamp.tryParse(timestamp)!.toUtc(),
        DateTime.utc(2026, 12, 15, 9),
      );

      expect(HouseholdTimestamp.tryParse(null), isNull);
      expect(HouseholdTimestamp.tryParse('not a date'), isNull);
    });

    test('readPair does not invent "now" when only one value exists', () {
      final onlyCreated = HouseholdTimestamp.readPair(
        '2026-12-01T08:00:00.000Z',
        null,
      );
      expect(onlyCreated.updatedAt, onlyCreated.createdAt);

      final onlyUpdated = HouseholdTimestamp.readPair(
        null,
        '2026-12-02T08:00:00.000Z',
      );
      expect(onlyUpdated.createdAt, onlyUpdated.updatedAt);
    });
  });

  group('household models write updatedAt as UTC with Z', () {
    test('task, routine, list and item', () {
      final local = DateTime(2026, 12, 15, 12, 53);
      final task = HouseholdTask(
        id: 't1',
        scopeId: 'user:aline',
        scope: HouseholdTaskScope.personal,
        title: 'Lavar louça',
        status: HouseholdTaskStatus.pending,
        createdAt: local,
        updatedAt: local,
      );
      final routine = HouseholdRoutine(
        id: 'r1',
        scopeId: 'user:aline',
        name: 'Manhã',
        steps: const [HouseholdRoutineStep(title: 'Café')],
        createdAt: local,
        updatedAt: local,
      );
      final list = HouseholdList(
        id: 'l1',
        scopeId: 'user:aline',
        name: 'Mercado',
        type: HouseholdListType.shopping,
        status: HouseholdListStatus.active,
        createdAt: local,
        updatedAt: local,
      );
      final item = HouseholdListItem(
        id: 'i1',
        listId: 'l1',
        scopeId: 'user:aline',
        displayName: 'Arroz',
        identityKey: 'arroz',
        status: HouseholdListItemStatus.pending,
        createdAt: local,
        updatedAt: local,
      );
      for (final map in [
        task.toMap(),
        routine.toMap(),
        list.toMap(),
        item.toMap(),
      ]) {
        expect(map['updatedAt'], matches(_utcIso));
        expect(DateTime.parse(map['updatedAt'] as String), local.toUtc());
      }
    });
  });

  group('createdAt is immutable on the wire', () {
    test('a legacy local createdAt round-trips byte for byte', () {
      const legacy = '2026-11-20T21:05:13.512';
      final task = HouseholdTask.fromMap(
        _task({'createdAt': legacy, 'updatedAt': legacy}),
      );
      final rewritten = task
          .copyWith(title: 'Editada', updatedAt: DateTime.now())
          .toMap();
      expect(rewritten['createdAt'], legacy);
      expect(rewritten['updatedAt'], matches(_utcIso));
      expect(rewritten['updatedAt'], isNot(legacy));
    });

    test('a UTC createdAt (with microseconds) round-trips byte for byte', () {
      const utc = '2026-12-15T15:53:00.123456Z';
      final task = HouseholdTask.fromMap(
        _task({'createdAt': utc, 'updatedAt': utc}),
      );
      expect(task.toMap()['createdAt'], utc);
    });

    test('new documents get a UTC createdAt', () {
      final created = HouseholdTimestamp.now();
      expect(created.isUtc, isTrue);
      expect(
        HouseholdTimestamp.encodeCreatedAt(created),
        matches(_utcIso),
      );
    });
  });
}
