import 'package:cloud_firestore/cloud_firestore.dart' show Timestamp;

/// Audit-time contract for household tasks, routines, lists and items (A02/1B).
///
/// * `updatedAt` is always written as an ISO-8601 UTC string ending in `Z`
///   and must change on every update (enforced by the Firestore rules).
/// * `createdAt` of new documents is UTC. Existing values are immutable, so
///   they are written back exactly as read (legacy local strings included).
/// * Readers accept legacy local strings, UTC strings, [DateTime] and
///   [Timestamp]. Business dates such as `dueAt` keep their current format.
class HouseholdTimestamp {
  const HouseholdTimestamp._();

  /// Creation instant for new household documents.
  static DateTime now() => DateTime.now().toUtc();

  /// Wire format of `updatedAt`: always UTC with a trailing `Z`.
  static String encodeUpdatedAt(DateTime value) =>
      value.toUtc().toIso8601String();

  /// Wire format of `createdAt`: preserves the stored zone so that an
  /// unchanged legacy value round-trips byte for byte.
  static String encodeCreatedAt(DateTime value) => value.toIso8601String();

  static DateTime? tryParse(Object? value) {
    if (value == null) return null;
    if (value is DateTime) return value;
    if (value is Timestamp) return value.toDate();
    return DateTime.tryParse(value.toString());
  }

  /// Reads the creation/update pair without silently inventing "now" when
  /// only one of them is present.
  static ({DateTime createdAt, DateTime updatedAt}) readPair(
    Object? createdAt,
    Object? updatedAt,
  ) {
    final created = tryParse(createdAt);
    final updated = tryParse(updatedAt);
    final fallback = created ?? updated ?? DateTime.now();
    return (createdAt: created ?? fallback, updatedAt: updated ?? fallback);
  }
}
