import 'dart:io';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:http/http.dart' as http;

const emulatorProjectId = 'demo-orbit-security';
const emulatorHost = '127.0.0.1';
const emulatorAuthPort = 9099;
const emulatorFirestorePort = 8080;
const emulatorFunctionsPort = 5001;

Future<void> _requireEmulator(String name, Uri uri) async {
  try {
    final response = await http.get(uri).timeout(const Duration(seconds: 3));
    if (response.statusCode >= 500) {
      throw StateError('$name Emulator returned HTTP ${response.statusCode}.');
    }
  } catch (error) {
    throw StateError(
      '$name Emulator is unavailable at $uri. Refusing to run against a fallback: $error',
    );
  }
}

Future<void> initializeOrbitEmulators() async {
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
    options: const FirebaseOptions(
      apiKey: 'demo-orbit-security-key',
      appId: 'demo-orbit-security-flutter-test',
      messagingSenderId: 'demo-orbit-security-sender',
      projectId: emulatorProjectId,
    ),
  );
  if (app.options.projectId != emulatorProjectId) {
    throw StateError(
      'Refusing non-emulator Firebase project: ${app.options.projectId}',
    );
  }

  FirebaseAuth.instance.useAuthEmulator(emulatorHost, emulatorAuthPort);
  FirebaseFirestore.instance.useFirestoreEmulator(
    emulatorHost,
    emulatorFirestorePort,
  );
  FirebaseFunctions.instanceFor(
    region: 'us-central1',
  ).useFunctionsEmulator(emulatorHost, emulatorFunctionsPort);
}
