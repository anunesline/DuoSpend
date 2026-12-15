import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

import 'firebase_emulator_bootstrap.dart';

void main() {
  testWidgets('Flutter emulator preflight uses only demo-orbit-security', (
    tester,
  ) async {
    await initializeOrbitEmulators();
    expect(emulatorProjectId, 'demo-orbit-security');
  });

  test('Android AVD reaches host emulators without changing project', () {
    expect(emulatorHostFor(TargetPlatform.android), '10.0.2.2');
    expect(emulatorProjectId, 'demo-orbit-security');
  });
}
