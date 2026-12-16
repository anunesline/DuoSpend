import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

const emulatorProjectId = 'demo-orbit-security';
const emulatorTestSenderId = '000000000000';
const emulatorTestAppId = '1:000000000000:android:0000000000000a02';
const emulatorLoopbackHost = '127.0.0.1';
const androidEmulatorHost = '10.0.2.2';
const emulatorAuthPort = 9099;
const emulatorFirestorePort = 8080;
const emulatorFunctionsPort = 5001;

/// Optional override for a physical Android device (A02 physical run), e.g.
/// `--dart-define=ORBIT_EMULATOR_HOST=127.0.0.1` together with
/// `adb reverse tcp:9099 tcp:9099` (and 8080, 5001). Empty keeps the AVD
/// default (10.0.2.2). The Firebase project stays `demo-orbit-security`, so
/// the override can never point the test at production.
const emulatorHostOverride = String.fromEnvironment('ORBIT_EMULATOR_HOST');

String emulatorHostFor(
  TargetPlatform platform, {
  String override = emulatorHostOverride,
}) {
  final host = override.trim();
  if (host.isNotEmpty) return host;
  return platform == TargetPlatform.android
      ? androidEmulatorHost
      : emulatorLoopbackHost;
}

String get emulatorHost => emulatorHostFor(defaultTargetPlatform);

Future<void> _requireEmulator(String name, Uri uri) async {
  try {
    final response = await http.get(uri).timeout(const Duration(seconds: 12));
    if (response.statusCode >= 500) {
      throw StateError('$name Emulator returned HTTP ${response.statusCode}.');
    }
  } catch (error) {
    throw StateError(
      '$name Emulator is unavailable at $uri. Refusing to run against a fallback: $error',
    );
  }
}

Future<FirebaseApp> initializeOrbitEmulators({String? name, bool configureFunctions = true}) async {
  await _requireEmulator(
    'Authentication',
    Uri.parse('http://$emulatorHost:$emulatorAuthPort/'),
  );
  await _requireEmulator(
    'Firestore',
    Uri.parse('http://$emulatorHost:$emulatorFirestorePort/'),
  );
  await _requireEmulator(
    'Functions',
    Uri.parse('http://$emulatorHost:$emulatorFunctionsPort/'),
  );

  final app = await Firebase.initializeApp(
    name: name,
    // Test-only identity of the demo project. The App ID uses the format the
    // native Android SDK validates ("1:<number>:android:<hex>"), so the native
    // Cloud Functions transport also starts and reaches the Functions emulator.
    // It is not the production app (saturnduospend is never used here).
    options: const FirebaseOptions(
      apiKey: 'demo-orbit-security-key',
      appId: emulatorTestAppId,
      messagingSenderId: emulatorTestSenderId,
      projectId: emulatorProjectId,
    ),
  );
  if (app.options.projectId != emulatorProjectId) {
    throw StateError(
      'Refusing non-emulator Firebase project: ${app.options.projectId}',
    );
  }

  await FirebaseAuth.instanceFor(app: app).useAuthEmulator(emulatorHost, emulatorAuthPort);
  FirebaseFirestore.instanceFor(app: app).useFirestoreEmulator(
    emulatorHost,
    emulatorFirestorePort,
  );
  if (configureFunctions) {
    FirebaseFunctions.instanceFor(
      app: app,
      region: 'us-central1',
    ).useFunctionsEmulator(emulatorHost, emulatorFunctionsPort);
  }
  return app;
}
