import assert from 'node:assert/strict';
import fs from 'node:fs';
import net from 'node:net';
import path from 'node:path';
import { spawn } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import { assertCandidateRulesConfiguration, candidateRulesPath } from './test/proposed-rules-environment.js';

const here = path.dirname(fileURLToPath(import.meta.url));
const appRoot = path.resolve(here, '..');
const host = '127.0.0.1';
const port = 8088;
const projectId = 'demo-orbit-security';
const firebaseConfig = 'firebase.security.json';
const firebaseCliScript = path.join(
  here,
  'node_modules',
  'firebase-tools',
  'lib',
  'bin',
  'firebase.js',
);

async function assertPortIsFree() {
  await new Promise((resolve, reject) => {
    const server = net.createServer();
    server.unref();
    server.once('error', (error) => {
      if (error.code === 'EADDRINUSE') {
        reject(new Error(`Firestore Emulator port ${host}:${port} is already occupied; refusing to reuse it.`));
        return;
      }
      reject(error);
    });
    server.listen({host, port, exclusive: true}, () => server.close(resolve));
  });
}

function runControlledEmulator() {
  const args = [
    '--debug',
    'emulators:exec',
    '--only',
    'firestore',
    '--config',
    firebaseConfig,
    '--project',
    projectId,
    'npm --prefix firestore-security-tests run test:proposed:unit',
  ];
  const child = spawn(process.execPath, [firebaseCliScript, ...args], {
    cwd: appRoot,
    env: {
      ...process.env,
      FIREBASE_CLI_DISABLE_UPDATE_CHECK: 'true',
      XDG_CONFIG_HOME: path.join(appRoot, '.firebase-security-config'),
    },
    windowsHide: true,
  });
  let output = '';
  const forward = (stream, destination) => (chunk) => {
    const text = chunk.toString();
    output += text;
    destination.write(text);
  };
  child.stdout.on('data', forward(child.stdout, process.stdout));
  child.stderr.on('data', forward(child.stderr, process.stderr));
  return new Promise((resolve, reject) => {
    child.once('error', reject);
    child.once('close', (code) => resolve({code, output}));
  });
}

const expectedRules = assertCandidateRulesConfiguration();
assert.equal(fs.existsSync(firebaseCliScript), true, 'local Firebase CLI is required');
await assertPortIsFree();
const result = await runControlledEmulator();

assert.match(result.output, /--config firebase\.security\.json/);
assert.match(result.output, /Detected demo project ID "demo-orbit-security"/);
assert.match(result.output, /"address":"127\.0\.0\.1","family":"IPv4","port":8088/);
assert.match(result.output, /Running script:.*test:proposed:unit/);
const launches = [...result.output.matchAll(
  /^[^\r\n]*?Starting Firestore Emulator with command \{"binary":"[^"]+","args":(\[.*?\]),"optionalArgs":/gm,
)];
assert.equal(launches.length, 1, 'expected exactly one Firestore launch with auditable arguments');
const launchArgs = JSON.parse(launches[0][1]);
for (const [flag, expected] of [
  ['--rules', candidateRulesPath],
  ['--project_id', projectId],
  ['--host', host],
  ['--port', port],
]) {
  assert.equal(launchArgs.filter((arg) => arg === flag).length, 1, `missing or ambiguous ${flag}`);
  assert.equal(launchArgs[launchArgs.indexOf(flag) + 1], expected, `unexpected ${flag}`);
}
assert.equal(assertCandidateRulesConfiguration(), expectedRules, 'candidate rules changed during execution');
assert.equal(result.code, 0, 'candidate security suite failed');
console.log(`Verified Firestore launch: ${projectId} ${host}:${port} --rules ${candidateRulesPath}`);
