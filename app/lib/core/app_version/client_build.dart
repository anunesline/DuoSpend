/// Build number of this client for the minimum-version gate (A02/1B).
///
/// Every write to the household collections carries it as `clientBuild`, and
/// the Firestore rules refuse writes below `appConfig/minimumVersion.minBuild`.
/// Increase it in every release that must be able to block older builds; see
/// app/docs/min_version_gate.md for the operating procedure.
const int kOrbitClientBuild = 2;

/// Location of the server-side minimum version (read-only for clients).
class MinimumVersionConfig {
  const MinimumVersionConfig._();

  static const collection = 'appConfig';
  static const document = 'minimumVersion';
  static const field = 'minBuild';

  /// True when [minBuild] requires a newer build than [clientBuild]. A
  /// missing or malformed value never blocks (the rules behave the same way).
  static bool blocks(Object? minBuild, {int clientBuild = kOrbitClientBuild}) =>
      minBuild is int && clientBuild < minBuild;
}
