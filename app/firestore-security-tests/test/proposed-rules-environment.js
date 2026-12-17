import assert from 'node:assert/strict';
import crypto from 'node:crypto';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { initializeTestEnvironment } from '@firebase/rules-unit-testing';

export const projectId = 'demo-orbit-security';
export const firestoreHost = '127.0.0.1';
export const firestorePort = 8088;

const here = path.dirname(fileURLToPath(import.meta.url));
export const appRoot = path.resolve(here, '..', '..');
export const candidateRulesPath = path.join(appRoot, 'firestore.rules.proposed');
const testRulesPath = path.join(appRoot, 'firestore.rules.test');
const securityConfigPath = path.join(appRoot, 'firebase.security.json');

function sha256(contents) {
  return crypto.createHash('sha256').update(contents).digest('hex');
}

export function assertCandidateRulesConfiguration() {
  const config = JSON.parse(fs.readFileSync(securityConfigPath, 'utf8'));
  assert.equal(
    config.firestore?.rules,
    'firestore.rules.proposed',
    'firebase.security.json must load firestore.rules.proposed explicitly',
  );
  assert.equal(config.emulators?.firestore?.host, firestoreHost);
  assert.equal(config.emulators?.firestore?.port, firestorePort);

  const candidate = fs.readFileSync(candidateRulesPath, 'utf8');
  const testOnly = fs.readFileSync(testRulesPath, 'utf8');
  assert.notEqual(
    sha256(candidate),
    sha256(testOnly),
    'candidate rules must not be replaced by firestore.rules.test',
  );
  assert.match(candidate, /Candidate policy:/);
  return candidate;
}

export async function createCandidateTestEnvironment() {
  assertCandidateRulesConfiguration();
  assert.equal(
    process.env.GCLOUD_PROJECT,
    projectId,
    `GCLOUD_PROJECT must be ${projectId}`,
  );
  assert.equal(
    process.env.FIRESTORE_EMULATOR_HOST,
    `${firestoreHost}:${firestorePort}`,
    'tests must run only through the isolated Firestore Emulator',
  );
  return initializeTestEnvironment({
    projectId,
    firestore: { host: firestoreHost, port: firestorePort },
  });
}
