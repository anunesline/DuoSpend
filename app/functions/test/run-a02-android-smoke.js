'use strict';
const assert = require('node:assert/strict');
const {execFileSync} = require('node:child_process');
assert.equal(process.env.GCLOUD_PROJECT, 'demo-orbit-security');
assert.equal(process.env.FIRESTORE_EMULATOR_HOST, '127.0.0.1:8080');
assert.equal(process.env.FIREBASE_AUTH_EMULATOR_HOST, '127.0.0.1:9099');
const sdk = 'C:/Users/anune/AppData/Local/Android/sdk';
// A02_DEVICE_SERIAL selects the device (default: the AVD "Galaxy"). A
// physical device needs the APK built with
// --dart-define=ORBIT_EMULATOR_HOST=127.0.0.1; this runner then forwards the
// demo emulator ports over USB with `adb reverse`.
const serial = (process.env.A02_DEVICE_SERIAL || 'emulator-5554').trim();
const adb = (...args) => execFileSync(`${sdk}/platform-tools/adb.exe`, ['-s', serial, ...args], {encoding: 'utf8'});
const apk = 'build/app/outputs/flutter-apk/app-debug.apk';
const applicationId = 'com.example.app.debug';
async function main() {
  const isVirtual = adb('shell', 'getprop', 'ro.kernel.qemu').trim() === '1';
  if (serial.startsWith('emulator-')) {
    assert.ok(isVirtual, `${serial} is not a virtual device.`);
    assert.equal(adb('shell', 'getprop', 'ro.boot.qemu.avd_name').trim(), 'Galaxy');
  } else {
    assert.ok(!isVirtual, `${serial} reports ro.kernel.qemu=1; refusing to label it physical.`);
  }
  const host = isVirtual ? '10.0.2.2' : '127.0.0.1';
  console.log(`A02 device ${serial} ${isVirtual ? 'VIRTUAL (AVD)' : 'PHYSICAL'} model=${
    adb('shell', 'getprop', 'ro.product.model').trim()}`);
  if (!isVirtual) {
    for (const port of [9099, 8080, 5001]) adb('reverse', `tcp:${port}`, `tcp:${port}`);
  }
  const manifest = execFileSync(`${sdk}/build-tools/37.0.0/aapt.exe`,
    ['dump', 'xmltree', apk, 'AndroidManifest.xml'], {encoding: 'utf8'});
  assert.doesNotMatch(manifest, /com\.google\.firebase\.provider\.FirebaseInitProvider/);
  assert.match(manifest, /firebase_messaging_auto_init_enabled[^\n]*\n[^\n]*0x0/);
  console.log('A02 APK manifest verified before installation: no FirebaseInitProvider');
  console.log(adb('install', '-r', '-t', apk).trim());
  // Android can take a few seconds to reach the freshly started Auth emulator.
  // Probe the same local address as Dart before launching; never fall back.
  const authProbe = `printf 'GET / HTTP/1.0\\r\\nHost: ${host}\\r\\n\\r\\n' | ` +
    `toybox nc -w 4 ${host} 9099 | head -n 1`;
  let authReady = false;
  for (let attempt = 0; attempt < 5 && !authReady; attempt++) {
    authReady = /^HTTP\/1\.[01] 200\b/.test(adb('shell', authProbe).trim());
    if (!authReady) await new Promise(resolve => setTimeout(resolve, 1000));
  }
  assert.ok(authReady, `Android cannot reach demo Auth at ${host}:9099.`);
  adb('shell', 'am', 'force-stop', applicationId);
  console.log(adb('shell', 'am', 'start', '-W', '-n', `${applicationId}/com.example.app.MainActivity`).trim());
  let pid = '';
  for (let attempt = 0; attempt < 20 && !pid; attempt++) {
    try {
      pid = adb('shell', 'pidof', applicationId).trim();
    } catch (error) {
      if (error.status !== 1) throw error;
      await new Promise(resolve => setTimeout(resolve, 1000));
    }
  }
  assert.match(pid, /^\d+$/);
  console.log('A02 Android pid', pid);
  try {
    // The full smoke takes ~5 min on a loaded host; poll for up to 20 min (slow AVDs).
    for (let attempt = 0; attempt < 600; attempt++) {
      const report = adb('logcat', '-d', `--pid=${pid}`, '-s', 'flutter');
      if (/Some tests failed|EXCEPTION CAUGHT BY FLUTTER TEST FRAMEWORK/.test(report)) {
        const firestore = adb('logcat', '-d', `--pid=${pid}`, '-s', 'Firestore:W');
        throw new Error(`${report.slice(-9000)}\n${firestore.slice(-5000)}`);
      }
      const navigation = report.split('\n').find(line =>
        line.includes('A02_ANDROID_NAVIGATION_VALIDATED home=true solo=true shared=true finances=true'));
      const smoke = report.split('\n').find(line =>
        /A02_ANDROID_VALIDATED .*cards=true invoices=true invites=true settlements=true/.test(line));
      if (navigation && smoke && /All tests passed!/.test(report)) {
        console.log(navigation);
        console.log(smoke);
        return;
      }
      await new Promise(resolve => setTimeout(resolve, 2000));
    }
    throw new Error('Android integration smoke did not report a result.');
  } finally {
    adb('shell', 'am', 'force-stop', applicationId);
  }
}
main().catch(error => {console.error(error); process.exitCode = 1;});
