'use strict';
const assert = require('node:assert/strict');
const {spawnSync} = require('node:child_process');
assert.equal(process.env.GCLOUD_PROJECT, 'demo-orbit-security');
assert.equal(process.env.FIRESTORE_EMULATOR_HOST, '127.0.0.1:8080');
assert.equal(process.env.FIREBASE_AUTH_EMULATOR_HOST, '127.0.0.1:9099');
assert.equal(process.env.A01_FIXTURE_MODE, 'lost');
const adb = 'C:\\Users\\anune\\AppData\\Local\\Android\\sdk\\platform-tools\\adb.exe';
const flutter = 'C:\\Users\\anune\\flutter\\bin\\flutter.bat';
const device = 'emulator-5554';
const app = 'com.example.app.debug';
function run(command, args, options = {}) {
  const result = spawnSync(command, args, {stdio: 'inherit', ...options});
  if (result.error) throw result.error;
  assert.equal(result.status, 0, `${command} ${args.join(' ')}`);
  return result.stdout;
}
assert.equal(run(adb, ['-s', device, 'shell', 'getprop', 'ro.kernel.qemu'], {encoding: 'utf8', stdio: 'pipe'}).trim(), '1');
for (const phase of ['write', 'recover']) {
  if (phase === 'recover') {
    run(adb, ['-s', device, 'shell', 'am', 'force-stop', app]);
    const stopped = spawnSync(adb, ['-s', device, 'shell', 'pidof', app], {encoding: 'utf8'});
    assert.equal(stopped.status, 1);
    assert.equal(stopped.stdout.trim(), '');
    console.log(`A01 ADB: ${app} force-stopped, no PID before relaunch`);
  }
  run(flutter, ['test', '--no-pub', '--no-uninstall', '-d', device, `--dart-define=ORBIT_A01_PHASE=${phase}`,
    'integration_test/a01_process_restart_test.dart', '--reporter', 'expanded'], {shell: true});
}
