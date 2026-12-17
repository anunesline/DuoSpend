#!/usr/bin/env node
'use strict';
// Orbit — validação das 4 funções de membros (acceptPartnerInvite,
// ensureHouseholdDocument, leaveSharedWallet, removeSharedMember).
//
// Alvos aceitos:
//   - emulador local: projectId "demo-*";
//   - projeto de teste "orbit-staging-a02";
//   - PRODUÇÃO "saturnduospend": só com --target=production E
//     --i-understand-production (as duas). Sem elas, a produção é recusada.
//   - "demo-*" com as duas flags simula o modo produção no emulador (mesmas
//     travas), para testar o script sem tocar na nuvem.
// Qualquer outro projectId é recusado.
//
// Uso:
//   node validate.cjs --project demo-orbit-security            (emulador)
//   node validate.cjs --project orbit-staging-a02 --api-key <chave web>
//   node validate.cjs --project saturnduospend --target=production --i-understand-production --api-key <chave web>
//   node validate.cjs --project ... [mesmas flags] --cleanup-only   (só limpeza)
// Ou por variáveis: ORBIT_VALIDATION_PROJECT, ORBIT_VALIDATION_API_KEY.
// Fora do emulador, ORBIT_VALIDATION_ADMIN_TOKEN (saída de
// `gcloud auth print-access-token`, da conta da Aline) é usado só para:
//   (1) marcar o e-mail dos usuários de teste como verificado;
//   (2) apagar os documentos households/* dos usuários de teste na limpeza;
//   (3) no modo produção, LER (sem alterar) qual conjunto de regras está ativo.
// Todo o resto usa os tokens dos próprios usuários de teste, passando pelas
// regras do Firestore.
//
// Dados reais: o script só lê, altera e apaga documentos cujo id ele mesmo
// gerou (prefixo staging-a02-test-<rodada>-) ou que as funções criaram para os
// usuários de teste (households/household:<uids de teste>). A única consulta
// é "metas com memberIds contendo o uid de um usuário de teste"; o resultado é
// filtrado pelo prefixo. Não há leitura de coleções inteiras nem delete por
// coleção.

const crypto = require('node:crypto');
const fs = require('node:fs');
const path = require('node:path');

const STAGING_PROJECT = 'orbit-staging-a02';
const PRODUCTION_PROJECT = 'saturnduospend';
const PREFIX = 'staging-a02-test-';
const EXPECTED_RULES_SHA256 = '35b01e946d5d12d8dd46c8a8835353a596d7b4d587c498cab45f61727fb3c218'; // firestore.rules.interim-v3
const CREDENTIALS_FILE = path.join(__dirname, '.staging-credentials.local.json'); // manifesto local (git ignora)
const RUN_LEDGER_FILE = path.join(__dirname, '.production-runs.local.json'); // rodadas do modo produção (git ignora)
const LOCAL_V3_RULES = path.join(__dirname, '..', '..', 'firestore.rules.interim-v3');
const REPORT_DIR = path.join(__dirname, 'results');
// uid -> papel, para que relatórios e saída nunca mostrem uids, e-mails ou senhas.
const uidRoles = new Map();
function sanitize(text) {
  let out = String(text || '');
  for (const [uid, role] of uidRoles) out = out.split(uid).join(`<${role}>`);
  return out.replace(/[A-Za-z0-9._%+-]+@example\.test/g, '<email>');
}

// ---------------------------------------------------------------- arguments
function argument(name) {
  const inline = process.argv.find((arg) => arg.startsWith(`--${name}=`));
  if (inline) return inline.slice(name.length + 3);
  const index = process.argv.indexOf(`--${name}`);
  return index > 0 ? process.argv[index + 1] : undefined;
}
const projectId = String(argument('project') || process.env.ORBIT_VALIDATION_PROJECT || '').trim();
const apiKey = String(argument('api-key') || process.env.ORBIT_VALIDATION_API_KEY || '').trim();
const adminToken = String(process.env.ORBIT_VALIDATION_ADMIN_TOKEN || '').trim();
const cleanupOnly = process.argv.includes('--cleanup-only');
const target = String(argument('target') || '').trim();
const understood = process.argv.includes('--i-understand-production');

function refuse(message) {
  console.error(`RECUSADO: ${message}`);
  process.exit(2);
}
if (!projectId) refuse('informe --project (demo-*, orbit-staging-a02 ou, com as flags de produção, saturnduospend).');
if (target && target !== 'production') refuse(`--target só aceita "production"; recebido "${target}".`);
const productionMode = target === 'production';
if (productionMode !== understood) {
  refuse('o modo produção exige as DUAS flags: --target=production e --i-understand-production.');
}
const isProductionId = projectId.toLowerCase() === PRODUCTION_PROJECT;
if (isProductionId && projectId !== PRODUCTION_PROJECT) refuse(`escreva o id exatamente "${PRODUCTION_PROJECT}".`);
if (isProductionId && !productionMode) refuse(`o projeto "${projectId}" é a produção: só com --target=production e --i-understand-production.`);
const emulator = /^demo-[a-z0-9-]+$/.test(projectId);
if (productionMode && !emulator && !isProductionId) refuse(`no modo produção só "${PRODUCTION_PROJECT}" (ou demo-* para simular no emulador); recebido "${projectId}".`);
if (!emulator && !isProductionId && projectId !== STAGING_PROJECT) refuse(`só "${STAGING_PROJECT}", "demo-*" ou, com as flags, "${PRODUCTION_PROJECT}"; recebido "${projectId}".`);
if (emulator) {
  for (const variable of ['FIRESTORE_EMULATOR_HOST', 'FIREBASE_AUTH_EMULATOR_HOST']) {
    const host = process.env[variable];
    if (!host || !/^(127\.0\.0\.1|localhost|\[::1\]):\d+$/.test(host)) refuse(`modo emulador exige ${variable} local (127.0.0.1:porta).`);
  }
} else {
  for (const variable of ['FIRESTORE_EMULATOR_HOST', 'FIREBASE_AUTH_EMULATOR_HOST', 'FUNCTIONS_EMULATOR_HOST']) {
    if (process.env[variable]) refuse(`${variable} está definido; fora do emulador não pode haver emulador configurado.`);
  }
  if (!apiKey) refuse(`informe --api-key (chave do app Web do projeto ${projectId}).`);
  if (!adminToken) refuse('defina ORBIT_VALIDATION_ADMIN_TOKEN com `gcloud auth print-access-token`.');
}
if (productionMode && emulator && !process.env.ORBIT_VALIDATION_SIMULATED_RULES_FILE) {
  refuse('simulação do modo produção no emulador exige ORBIT_VALIDATION_SIMULATED_RULES_FILE (arquivo de regras carregado no emulador).');
}

// ---------------------------------------------------------------- endpoints
const authBase = emulator
  ? `http://${process.env.FIREBASE_AUTH_EMULATOR_HOST}/identitytoolkit.googleapis.com/v1`
  : 'https://identitytoolkit.googleapis.com/v1';
const firestoreBase = emulator
  ? `http://${process.env.FIRESTORE_EMULATOR_HOST}/v1/projects/${projectId}/databases/(default)/documents`
  : `https://firestore.googleapis.com/v1/projects/${projectId}/databases/(default)/documents`;
const functionsHost = process.env.FUNCTIONS_EMULATOR_HOST || '127.0.0.1:5001';
const functionUrl = (name) => emulator
  ? `http://${functionsHost}/${projectId}/us-central1/${name}`
  : `https://us-central1-${projectId}.cloudfunctions.net/${name}`;
const key = emulator ? 'demo-key' : apiKey;
const adminHeaders = () => emulator
  ? {authorization: 'Bearer owner'}
  : {authorization: `Bearer ${adminToken}`, 'x-goog-user-project': projectId};

// ---------------------------------------------------------------- helpers
// Uma nova tentativa só quando a conexão cai ANTES de qualquer resposta
// (erro de rede ou 30 s sem resposta). Respostas HTTP nunca são repetidas.
async function http(url, {method = 'GET', headers = {}, body} = {}) {
  let response;
  for (let attempt = 1; ; attempt += 1) {
    try {
      response = await fetch(url, {
        method,
        headers: {'content-type': 'application/json', connection: 'close', ...headers},
        body: body === undefined ? undefined : JSON.stringify(body),
        signal: AbortSignal.timeout(30000),
      });
      break;
    } catch (error) {
      if (attempt >= 3) throw new Error(sanitize(`rede: ${method} ${url.split('?')[0]} falhou 3 vezes (${error.cause?.code || error.name})`));
      console.log(sanitize(`   (rede: nova tentativa ${attempt + 1} de ${method} ${decodeURIComponent(url.split('?')[0].split('/').slice(-2).join('/'))})`));
      await new Promise((resolve) => setTimeout(resolve, 1000 * attempt));
    }
  }
  const text = await response.text();
  let json = null;
  try { json = text ? JSON.parse(text) : null; } catch (_) { json = {raw: text}; }
  return {status: response.status, body: json};
}

function encode(value) {
  if (value === null || value === undefined) return {nullValue: null};
  if (Array.isArray(value)) return {arrayValue: {values: value.map(encode)}};
  if (typeof value === 'boolean') return {booleanValue: value};
  if (typeof value === 'number') return Number.isInteger(value) ? {integerValue: String(value)} : {doubleValue: value};
  if (typeof value === 'object') return {mapValue: {fields: Object.fromEntries(Object.entries(value).map(([k, v]) => [k, encode(v)]))}};
  return {stringValue: String(value)};
}
function decode(value) {
  if (!value) return undefined;
  if ('nullValue' in value) return null;
  if ('stringValue' in value) return value.stringValue;
  if ('booleanValue' in value) return value.booleanValue;
  if ('integerValue' in value) return Number(value.integerValue);
  if ('doubleValue' in value) return value.doubleValue;
  if ('timestampValue' in value) return value.timestampValue;
  if ('arrayValue' in value) return (value.arrayValue.values || []).map(decode);
  if ('mapValue' in value) return Object.fromEntries(Object.entries(value.mapValue.fields || {}).map(([k, v]) => [k, decode(v)]));
  return undefined;
}
const fields = (doc) => Object.fromEntries(Object.entries(doc.fields || {}).map(([k, v]) => [k, decode(v)]));

// Cada parte do caminho é codificada: ids de casa têm '|'.
const docUrl = (docPath) => `${firestoreBase}/${docPath.split('/').map(encodeURIComponent).join('/')}`;
const asUser = (user) => ({authorization: `Bearer ${user.idToken}`});
let manifestHook = null;
async function createDoc(user, collectionPath, id, data) {
  assertTestPath(`${collectionPath}/${id}`);
  if (!String(id).startsWith(PREFIX) && !String(collectionPath).includes(PREFIX)) throw new Error(`id fora do prefixo de teste: ${collectionPath}/${id}`);
  if (manifestHook) manifestHook(`${collectionPath}/${id}`, user.role); // antes de gravar: nada criado fica fora do manifesto
  const result = await http(`${docUrl(collectionPath)}?documentId=${encodeURIComponent(id)}`, {
    method: 'POST', headers: asUser(user), body: {fields: encode(data).mapValue.fields},
  });
  if (result.status !== 200) throw new Error(`create ${collectionPath}/${id} as ${user.role}: HTTP ${result.status} ${JSON.stringify(result.body)}`);
}
// Trava de dados reais: só caminhos com o prefixo da rodada de teste ou a casa
// (households/household:...) formada SÓ por uids dos usuários de teste.
function assertTestPath(docPath) {
  const parts = String(docPath).split('/');
  if (parts.some((part) => part.startsWith(PREFIX))) return;
  if (parts.length === 2 && parts[0] === 'households' && parts[1].startsWith('household:')) {
    const uids = parts[1].slice('household:'.length).split('|');
    if (uids.length > 0 && uids.every((uid) => uidRoles.has(uid))) return;
  }
  throw new Error(sanitize(`caminho fora dos dados de teste recusado: ${docPath}`));
}
async function getDoc(user, docPath) {
  assertTestPath(docPath);
  const result = await http(docUrl(docPath), {headers: asUser(user)});
  return {status: result.status, data: result.status === 200 ? fields(result.body) : null};
}
async function deleteDoc(headers, docPath) {
  assertTestPath(docPath);
  const result = await http(docUrl(docPath), {method: 'DELETE', headers});
  return result.status;
}
async function goalsListedFor(user) {
  const result = await http(`${firestoreBase}:runQuery`, {
    method: 'POST', headers: asUser(user),
    body: {structuredQuery: {from: [{collectionId: 'savingsGoals'}],
      where: {fieldFilter: {field: {fieldPath: 'memberIds'}, op: 'ARRAY_CONTAINS', value: {stringValue: user.uid}}}}},
  });
  if (result.status !== 200) return {status: result.status, ids: null};
  return {status: 200, ids: (result.body || []).filter((row) => row.document)
    .map((row) => row.document.name.split('/').pop()).filter((id) => id.startsWith(PREFIX)).sort()};
}
async function callFunction(name, user, data) {
  const result = await http(functionUrl(name), {method: 'POST', headers: user ? asUser(user) : {}, body: {data}});
  return {http: result.status, result: result.body?.result, error: result.body?.error};
}

// ---------------------------------------------------------------- users
const run = crypto.randomBytes(4).toString('hex');
const id = (label) => `${PREFIX}${run}-${label}`;

function loadCredentials() {
  try { return JSON.parse(fs.readFileSync(CREDENTIALS_FILE, 'utf8')); } catch (_) { return null; }
}
function saveCredentials(state) {
  fs.writeFileSync(CREDENTIALS_FILE, JSON.stringify(state, null, 2), {mode: 0o600});
}
async function signIn(user) {
  const result = await http(`${authBase}/accounts:signInWithPassword?key=${key}`, {
    method: 'POST', body: {email: user.email, password: user.password, returnSecureToken: true},
  });
  if (result.status !== 200) throw new Error(`sign-in ${user.role}: HTTP ${result.status} ${result.body?.error?.message || ''}`);
  user.idToken = result.body.idToken;
  user.uid = result.body.localId;
  return user;
}
async function createUser(state, role, {verified = true} = {}) {
  const user = {role, email: `${PREFIX}${run}-${role}@example.test`, password: crypto.randomBytes(18).toString('base64url')};
  const signUp = await http(`${authBase}/accounts:signUp?key=${key}`, {
    method: 'POST', body: {email: user.email, password: user.password, returnSecureToken: true},
  });
  if (signUp.status !== 200) throw new Error(`sign-up ${role}: HTTP ${signUp.status} ${signUp.body?.error?.message || ''}`);
  user.uid = signUp.body.localId;
  uidRoles.set(user.uid, role);
  state.users.push({role, email: user.email, password: user.password, uid: user.uid});
  saveCredentials(state);
  if (verified) {
    const update = await http(`${authBase}/projects/${projectId}/accounts:update`, {
      method: 'POST', headers: adminHeaders(), body: {localId: user.uid, emailVerified: true},
    });
    if (update.status !== 200) throw new Error(`verify e-mail ${role}: HTTP ${update.status} ${JSON.stringify(update.body)}`);
  }
  return signIn(user);
}

// ---------------------------------------------------------------- scenarios
const results = [];
async function scenario(code, title, body) {
  const checks = [];
  const expect = (label, ok, detail = '') => checks.push({label, ok: Boolean(ok), detail: sanitize(detail)});
  try {
    await body(expect);
  } catch (error) {
    checks.push({label: 'execução sem erro inesperado', ok: false, detail: sanitize(error.message || error)});
  }
  const passed = checks.length > 0 && checks.every((check) => check.ok);
  results.push({code, title, passed, checks});
  console.log(`${passed ? 'APROVADO' : 'REPROVADO'} ${code} ${title}`);
  for (const check of checks) console.log(`   ${check.ok ? 'ok ' : 'FALHOU'} ${check.label}${check.detail ? ` — ${check.detail}` : ''}`);
}
const denied = (call, reason) => call.http === 403 && call.error?.status === 'PERMISSION_DENIED'
  && (!reason || call.error?.message === reason);
const show = (call) => `HTTP ${call.http} ${call.error ? `${call.error.status}/${call.error.message}` : JSON.stringify(call.result)}`;

// ---------------------------------------------------------------- produção
const sha256 = (text) => crypto.createHash('sha256').update(text).digest('hex');
const lf = (text) => String(text).replace(/\r\n/g, '\n');
// Lê (sem alterar) o conjunto de regras ativo e exige a v3. No emulador, a
// simulação compara o arquivo que foi carregado nele.
async function assertActiveRulesAreV3() {
  const local = fs.readFileSync(LOCAL_V3_RULES, 'utf8');
  if (sha256(local) !== EXPECTED_RULES_SHA256) refuse('a cópia local de firestore.rules.interim-v3 não tem o SHA esperado.');
  let source;
  let rulesetName;
  if (emulator) {
    rulesetName = `(simulado) ${path.basename(process.env.ORBIT_VALIDATION_SIMULATED_RULES_FILE)}`;
    source = fs.readFileSync(process.env.ORBIT_VALIDATION_SIMULATED_RULES_FILE, 'utf8');
  } else {
    const rulesBase = 'https://firebaserules.googleapis.com/v1';
    const release = await http(`${rulesBase}/projects/${projectId}/releases/cloud.firestore`, {headers: adminHeaders()});
    if (release.status !== 200 || !release.body?.rulesetName) refuse(`não consegui ler a release cloud.firestore (HTTP ${release.status}).`);
    rulesetName = release.body.rulesetName;
    const ruleset = await http(`${rulesBase}/${rulesetName}`, {headers: adminHeaders()});
    if (ruleset.status !== 200) refuse(`não consegui ler o ruleset ativo (HTTP ${ruleset.status}).`);
    const files = ruleset.body?.source?.files || [];
    if (files.length !== 1) refuse(`o ruleset ativo tem ${files.length} arquivos; esperado 1.`);
    source = files[0].content;
  }
  const same = sha256(source) === EXPECTED_RULES_SHA256 || sha256(lf(source)) === sha256(lf(local));
  if (!same) refuse(`as regras ativas (${rulesetName}, SHA ${sha256(source).slice(0, 12)}…) não são a v3. Publique a v3 antes.`);
  console.log(`Regras ativas conferidas: v3 (${rulesetName}).`);
}
function loadLedger() {
  try { return JSON.parse(fs.readFileSync(RUN_LEDGER_FILE, 'utf8')); } catch (_) { return {runs: []}; }
}
function saveLedger(ledger) { fs.writeFileSync(RUN_LEDGER_FILE, JSON.stringify(ledger, null, 2)); }
function markLedger(runId, status) {
  if (!productionMode) return;
  const ledger = loadLedger();
  const entry = ledger.runs.find((item) => item.run === runId);
  if (entry) { entry.status = status; entry.updatedAt = new Date().toISOString(); }
  else ledger.runs.push({run: runId, projectId, status, startedAt: new Date().toISOString()});
  saveLedger(ledger);
}

async function main() {
  const state = loadCredentials();
  if (cleanupOnly) {
    if (!state) refuse(`nada para limpar: ${path.basename(CREDENTIALS_FILE)} não existe.`);
    await cleanup(state);
    return;
  }
  if (state && (state.users?.length || state.docs?.length)) refuse(`já existe ${path.basename(CREDENTIALS_FILE)} de uma rodada anterior; rode --cleanup-only antes.`);
  if (productionMode) {
    const pending = loadLedger().runs.filter((item) => item.status !== 'clean');
    if (pending.length) refuse(`há rodada(s) de produção sem limpeza confirmada: ${pending.map((item) => item.run).join(', ')}. Rode --cleanup-only.`);
    await assertActiveRulesAreV3();
    markLedger(run, 'started');
  }
  const fresh = {projectId, run, startedAt: new Date().toISOString(), users: [], docs: [], households: []};
  saveCredentials(fresh);
  const track = (docPath, ownerRole) => {
    const existing = fresh.docs.find((doc) => doc.path === docPath);
    if (existing) existing.role = ownerRole; else fresh.docs.push({path: docPath, role: ownerRole});
    saveCredentials(fresh);
  };
  manifestHook = track;

  console.log(`Projeto: ${projectId} (${emulator ? 'emulador local' : 'staging'}) — rodada ${run}`);
  const owner = await createUser(fresh, 'owner');
  const member = await createUser(fresh, 'member');
  const third = await createUser(fresh, 'third');
  const unverified = await createUser(fresh, 'unverified', {verified: false});
  const users = {owner, member, third, unverified};

  const W1 = id('wallet-1');
  const W2 = id('wallet-2');
  const scope = (a, b) => `household:${[a.uid, b.uid].sort().join('|')}`;
  // As casas que as funções podem criar entram no manifesto ANTES das chamadas.
  for (const householdId of [scope(owner, member), `household:${owner.uid}`, `household:${member.uid}`]) {
    if (!fresh.households.includes(householdId)) fresh.households.push(householdId);
  }
  saveCredentials(fresh);
  const now = new Date().toISOString();
  const future = new Date(Date.now() + 7 * 86400000).toISOString();
  const past = new Date(Date.now() - 86400000).toISOString();
  const wallet = (walletId) => ({id: walletId, name: 'Carteira de teste', type: 'shared', ownerId: owner.uid, memberIds: [owner.uid], createdAt: now, updatedAt: now});
  const invite = (inviteId, walletId, email, extra = {}) => ({id: inviteId, walletId, inviterUserId: owner.uid, invitedEmail: email,
    invitedUserId: '', status: 'pending', createdAt: now, updatedAt: now, expiresAt: future, ...extra});

  await createDoc(owner, 'wallets', W1, wallet(W1)); track(`wallets/${W1}`, 'owner');
  await createDoc(owner, 'wallets', W2, wallet(W2)); track(`wallets/${W2}`, 'owner');

  await scenario('S01', 'convite inválido: destinatário errado, convite inexistente, e-mail não verificado', async (expect) => {
    const I = id('invite-wrong');
    await createDoc(owner, 'partnerInvites', I, invite(I, W1, member.email)); track(`partnerInvites/${I}`, 'owner');
    const wrong = await callFunction('acceptPartnerInvite', third, {inviteId: I});
    expect('terceiro não aceita convite de outro e-mail', denied(wrong, 'invite_recipient_mismatch'), show(wrong));
    const missing = await callFunction('acceptPartnerInvite', member, {inviteId: id('nao-existe')});
    expect('convite inexistente é recusado', denied(missing, 'invite_not_found'), show(missing));
    const U = id('invite-unverified');
    await createDoc(owner, 'partnerInvites', U, invite(U, W1, unverified.email)); track(`partnerInvites/${U}`, 'owner');
    const notVerified = await callFunction('acceptPartnerInvite', unverified, {inviteId: U});
    expect('e-mail não verificado é recusado', denied(notVerified, 'verified_email_required'), show(notVerified));
    const anonymous = await callFunction('acceptPartnerInvite', null, {inviteId: I});
    expect('chamada sem login é recusada', anonymous.http === 401 || anonymous.http === 403, show(anonymous));
    const w = await getDoc(owner, `wallets/${W1}`);
    expect('carteira continua só com a dona', JSON.stringify(w.data?.memberIds) === JSON.stringify([owner.uid]), JSON.stringify(w.data?.memberIds));
  });

  await scenario('S02', 'convite expirado', async (expect) => {
    const E = id('invite-expired');
    await createDoc(owner, 'partnerInvites', E, invite(E, W1, member.email, {expiresAt: past})); track(`partnerInvites/${E}`, 'owner');
    const expired = await callFunction('acceptPartnerInvite', member, {inviteId: E});
    expect('convite vencido é recusado', denied(expired, 'invite_expired'), show(expired));
    const doc = await getDoc(owner, `partnerInvites/${E}`);
    expect('convite vencido continua pendente', doc.data?.status === 'pending', doc.data?.status);
  });

  const I1 = id('invite-valid');
  await scenario('S03', 'convite válido aceito', async (expect) => {
    await createDoc(owner, 'partnerInvites', I1, invite(I1, W1, member.email)); track(`partnerInvites/${I1}`, 'owner');
    const accepted = await callFunction('acceptPartnerInvite', member, {inviteId: I1});
    expect('HTTP 200 e status accepted, não idempotente', accepted.http === 200 && accepted.result?.status === 'accepted' && accepted.result?.idempotent === false, show(accepted));
    const w = await getDoc(member, `wallets/${W1}`);
    expect('membro lê a carteira, com os 2 membros', w.status === 200 && JSON.stringify(w.data.memberIds) === JSON.stringify([owner.uid, member.uid].sort()), JSON.stringify(w.data?.memberIds));
    const h = await getDoc(member, `households/${scope(owner, member)}`);
    expect('casa ativa criada e legível pelo membro', h.status === 200 && h.data.status === 'active' && h.data.walletId === W1, `HTTP ${h.status} ${h.data?.status}`);
    fresh.households.push(scope(owner, member)); saveCredentials(fresh);
    const inv = await getDoc(owner, `partnerInvites/${I1}`);
    expect('convite marcado como aceito pelo membro', inv.data?.status === 'accepted' && inv.data?.invitedUserId === member.uid, inv.data?.status);
  });

  await scenario('S04', 'convite reusado', async (expect) => {
    const again = await callFunction('acceptPartnerInvite', member, {inviteId: I1});
    expect('mesmo membro: idempotente, sem mudança', again.http === 200 && again.result?.idempotent === true, show(again));
    const other = await callFunction('acceptPartnerInvite', third, {inviteId: I1});
    expect('outra pessoa: convite indisponível', denied(other, 'invite_unavailable'), show(other));
    const w = await getDoc(owner, `wallets/${W1}`);
    expect('carteira continua com 2 membros', w.data?.memberIds?.length === 2, JSON.stringify(w.data?.memberIds));
  });

  await scenario('S05', 'ensureHouseholdDocument', async (expect) => {
    const ensured = await callFunction('ensureHouseholdDocument', member, {walletId: W1});
    expect('membro: retorna a casa, idempotente (já criada pelo convite)', ensured.http === 200 && ensured.result?.householdId === scope(owner, member) && ensured.result?.idempotent === true, show(ensured));
    const byOwner = await callFunction('ensureHouseholdDocument', owner, {walletId: W1});
    expect('dona: mesmo resultado', byOwner.http === 200 && byOwner.result?.householdId === scope(owner, member), show(byOwner));
    const outsider = await callFunction('ensureHouseholdDocument', third, {walletId: W1});
    expect('terceiro é recusado', denied(outsider, 'active_shared_wallet_required'), show(outsider));
    // Comportamento mantido por decisão da Aline (2026-12-17): numa carteira só
    // com a dona, a função aceita e cria households/household:<dona>. É
    // válido (só a própria dona é membro).
    const soloWallet = await callFunction('ensureHouseholdDocument', owner, {walletId: W2});
    expect('carteira só com a dona: aceita e cria casa de 1 membro (válido, decisão da Aline)', soloWallet.http === 200 && soloWallet.result?.householdId === `household:${owner.uid}`, show(soloWallet));
    fresh.households.push(`household:${owner.uid}`); saveCredentials(fresh);
    const missing = await callFunction('ensureHouseholdDocument', owner, {walletId: ''});
    expect('sem walletId é recusado', denied(missing, 'household_wallet_required'), show(missing));
  });

  // Dados da casa, criados pelo membro e pela dona com os próprios tokens.
  const G_MEMBER = id('goal-by-member');
  const G_OWNER = id('goal-by-owner');
  const G_SOLO = id('goal-solo-member');
  const R1 = id('routine');
  const L1 = id('list');
  const IT1 = id('item');
  const S = () => scope(owner, member);
  const goal = (goalId, walletId, memberIds, createdBy, saved) => ({id: goalId, walletId, memberIds, createdByUserId: createdBy,
    name: goalId, targetAmount: 1000, savedAmount: saved, category: 'others', deadline: null, status: 'active', createdAt: now, updatedAt: now});

  await scenario('S06', 'preparar dados da casa (metas, aportes, rotina, lista, item, meta Solo)', async (expect) => {
    await createDoc(member, 'savingsGoals', G_MEMBER, goal(G_MEMBER, W1, [owner.uid, member.uid].sort(), member.uid, 70)); track(`savingsGoals/${G_MEMBER}`, 'owner');
    await createDoc(member, `savingsGoals/${G_MEMBER}/movements`, 'm1', {id: 'm1', goalId: G_MEMBER, type: 'contribution', amount: 70, createdByUserId: member.uid, createdAt: now});
    track(`savingsGoals/${G_MEMBER}/movements/m1`, 'owner');
    await createDoc(owner, 'savingsGoals', G_OWNER, goal(G_OWNER, W1, [owner.uid, member.uid].sort(), owner.uid, 30)); track(`savingsGoals/${G_OWNER}`, 'owner');
    await createDoc(member, 'savingsGoals', G_SOLO, goal(G_SOLO, 'principal', [member.uid], member.uid, 9)); track(`savingsGoals/${G_SOLO}`, 'member');
    await createDoc(member, 'household_routines', R1, {id: R1, scopeId: S(), name: 'Rotina de teste', steps: [], repeatEveryDays: null, createdAt: now, updatedAt: now}); track(`household_routines/${R1}`, 'owner');
    await createDoc(owner, 'household_lists', L1, {id: L1, scopeId: S(), name: 'Lista de teste', isActive: true, createdAt: now, updatedAt: now}); track(`household_lists/${L1}`, 'owner');
    await createDoc(member, 'household_list_items', IT1, {id: IT1, listId: L1, scopeId: S(), displayName: 'Item de teste', status: 'pending', quantity: 1, createdAt: now, createdBy: member.uid, updatedAt: now}); track(`household_list_items/${IT1}`, 'owner');
    for (const docPath of [`savingsGoals/${G_MEMBER}`, `savingsGoals/${G_OWNER}`, `household_routines/${R1}`, `household_list_items/${IT1}`]) {
      const read = await getDoc(member, docPath);
      expect(`membro lê ${docPath.split('/')[0]} antes da remoção`, read.status === 200, `HTTP ${read.status}`);
    }
    const listed = await goalsListedFor(member);
    expect('membro lista 3 metas (2 da casa e 1 Solo)', listed.ids?.length === 3, JSON.stringify(listed.ids));
  });

  await scenario('S07', 'remoção por quem não é dono é recusada', async (expect) => {
    const byMember = await callFunction('removeSharedMember', member, {walletId: W1, memberId: owner.uid});
    expect('membro não remove a dona', denied(byMember, 'owner_cannot_be_removed'), show(byMember));
    const byThird = await callFunction('removeSharedMember', third, {walletId: W1, memberId: member.uid});
    expect('terceiro não remove o membro', denied(byThird, 'shared_membership_required'), show(byThird));
    const w = await getDoc(owner, `wallets/${W1}`);
    expect('carteira continua com 2 membros', w.data?.memberIds?.length === 2, JSON.stringify(w.data?.memberIds));
  });

  await scenario('S08', 'remoção pela dona, com desvínculo e transferência das metas', async (expect) => {
    const removed = await callFunction('removeSharedMember', owner, {walletId: W1, memberId: member.uid});
    expect('HTTP 200, não idempotente, 2 metas ajustadas', removed.http === 200 && removed.result?.idempotent === false && removed.result?.goalsDetached === 2, show(removed));
    const w = await getDoc(owner, `wallets/${W1}`);
    expect('carteira só com a dona', JSON.stringify(w.data?.memberIds) === JSON.stringify([owner.uid]), JSON.stringify(w.data?.memberIds));
    const byMember = (await getDoc(owner, `savingsGoals/${G_MEMBER}`)).data || {};
    expect('meta criada pelo membro: responsável passa a ser a dona', byMember.createdByUserId === owner.uid);
    expect('meta criada pelo membro: autor original registrado', byMember.originalCreatedByUserId === member.uid);
    expect('meta criada pelo membro: campos de auditoria', byMember.responsibilityTransferredFrom === member.uid
      && byMember.responsibilityTransferredTo === owner.uid && byMember.responsibilityTransferReason === 'member_removed'
      && typeof byMember.responsibilityTransferredAt === 'string', JSON.stringify({from: byMember.responsibilityTransferredFrom, to: byMember.responsibilityTransferredTo, reason: byMember.responsibilityTransferReason}));
    expect('meta criada pelo membro: membro fora de memberIds', JSON.stringify(byMember.memberIds) === JSON.stringify([owner.uid]), JSON.stringify(byMember.memberIds));
    expect('meta criada pelo membro: valor e nome preservados', byMember.savedAmount === 70 && byMember.targetAmount === 1000 && byMember.name === G_MEMBER && byMember.status === 'active');
    const movement = (await getDoc(owner, `savingsGoals/${G_MEMBER}/movements/m1`)).data || {};
    expect('aporte preservado, com o autor original', movement.amount === 70 && movement.createdByUserId === member.uid, JSON.stringify(movement));
    const byOwner = (await getDoc(owner, `savingsGoals/${G_OWNER}`)).data || {};
    expect('meta da dona: só tira o membro, sem transferência', JSON.stringify(byOwner.memberIds) === JSON.stringify([owner.uid])
      && byOwner.createdByUserId === owner.uid && byOwner.originalCreatedByUserId === undefined && byOwner.savedAmount === 30);
    const solo = (await getDoc(member, `savingsGoals/${G_SOLO}`)).data || {};
    expect('meta Solo do membro intacta', JSON.stringify(solo.memberIds) === JSON.stringify([member.uid]) && solo.createdByUserId === member.uid && solo.updatedAt === now);
    const closed = await getDoc(owner, `households/${S()}`);
    expect('casa antiga marcada como fechada', closed.status === 200 && closed.data.status === 'closed', `HTTP ${closed.status} ${closed.data?.status}`);
    fresh.households.push(`household:${owner.uid}`); saveCredentials(fresh);
  });

  await scenario('S09', 'idempotência da remoção', async (expect) => {
    const again = await callFunction('removeSharedMember', owner, {walletId: W1, memberId: member.uid});
    expect('repetir: idempotente, 0 metas ajustadas', again.http === 200 && again.result?.idempotent === true && again.result?.goalsDetached === 0, show(again));
    const g = (await getDoc(owner, `savingsGoals/${G_MEMBER}`)).data || {};
    expect('meta não muda na repetição', g.createdByUserId === owner.uid && g.originalCreatedByUserId === member.uid && g.savedAmount === 70);
  });

  await scenario('S10', 'ex-membro perde o acesso (depende das regras v3 no projeto)', async (expect) => {
    for (const docPath of [`savingsGoals/${G_MEMBER}`, `savingsGoals/${G_OWNER}`, `household_routines/${R1}`, `household_list_items/${IT1}`, `wallets/${W1}`]) {
      const read = await getDoc(member, docPath);
      expect(`ex-membro NÃO lê ${docPath.split('/')[0]}`, read.status === 403, `HTTP ${read.status}`);
    }
    const listed = await goalsListedFor(member);
    expect('ex-membro lista só a meta Solo', JSON.stringify(listed.ids) === JSON.stringify([G_SOLO]), JSON.stringify(listed.ids));
    const solo = await getDoc(member, `savingsGoals/${G_SOLO}`);
    expect('ex-membro continua lendo a meta Solo', solo.status === 200, `HTTP ${solo.status}`);
    for (const docPath of [`savingsGoals/${G_MEMBER}`, `household_routines/${R1}`, `household_list_items/${IT1}`]) {
      const read = await getDoc(owner, docPath);
      expect(`dona continua lendo ${docPath.split('/')[0]}`, read.status === 200, `HTTP ${read.status}`);
    }
    const edit = await http(`${docUrl(`savingsGoals/${G_OWNER}`)}?updateMask.fieldPaths=name`, {method: 'PATCH', headers: asUser(member), body: {fields: {name: encode('alterado')}}});
    expect('ex-membro NÃO altera meta da casa', edit.status === 403, `HTTP ${edit.status}`);
    const remove = await deleteDoc(asUser(member), `savingsGoals/${G_OWNER}`);
    expect('ex-membro NÃO exclui meta da casa', remove === 403, `HTTP ${remove}`);
  });

  await scenario('S11', 'saída voluntária do membro (leaveSharedWallet)', async (expect) => {
    const I2 = id('invite-wallet-2');
    await createDoc(owner, 'partnerInvites', I2, invite(I2, W2, member.email)); track(`partnerInvites/${I2}`, 'owner');
    const accepted = await callFunction('acceptPartnerInvite', member, {inviteId: I2});
    expect('membro entra na carteira 2', accepted.http === 200 && accepted.result?.status === 'accepted', show(accepted));
    const G2 = id('goal-wallet-2-by-member');
    await createDoc(member, 'savingsGoals', G2, goal(G2, W2, [owner.uid, member.uid].sort(), member.uid, 15)); track(`savingsGoals/${G2}`, 'owner');
    const ownerLeaves = await callFunction('leaveSharedWallet', owner, {walletId: W2});
    expect('a dona não pode "sair" da própria carteira', denied(ownerLeaves, 'owner_cannot_be_removed'), show(ownerLeaves));
    const left = await callFunction('leaveSharedWallet', member, {walletId: W2});
    expect('membro sai: HTTP 200, 1 meta ajustada', left.http === 200 && left.result?.idempotent === false && left.result?.goalsDetached === 1, show(left));
    const g = (await getDoc(owner, `savingsGoals/${G2}`)).data || {};
    expect('meta passa para a dona com motivo member_left', g.createdByUserId === owner.uid && g.originalCreatedByUserId === member.uid && g.responsibilityTransferReason === 'member_left' && g.savedAmount === 15);
    const again = await callFunction('leaveSharedWallet', member, {walletId: W2});
    expect('repetir a saída é recusado sem mudar nada', denied(again, 'shared_membership_required'), show(again));
    const w = await getDoc(owner, `wallets/${W2}`);
    expect('carteira 2 só com a dona', JSON.stringify(w.data?.memberIds) === JSON.stringify([owner.uid]), JSON.stringify(w.data?.memberIds));
  });

  saveCredentials(fresh);
  await cleanup(fresh, users);
  writeReport();
  const failed = results.filter((r) => !r.passed);
  console.log(`\nRESUMO cenários=${results.length} aprovados=${results.length - failed.length} reprovados=${failed.length}`);
  process.exitCode = failed.length ? 1 : 0;
}

async function cleanup(state, signedUsers = null) {
  const checks = [];
  const users = signedUsers || {};
  if (!signedUsers) {
    for (const stored of state.users) {
      uidRoles.set(stored.uid, stored.role);
      try { users[stored.role] = await signIn({...stored}); } catch (error) { checks.push({label: `login ${stored.role} para limpeza`, ok: false, detail: error.message}); }
    }
  }
  // Subcoleções e documentos: do mais novo para o mais antigo.
  for (const doc of [...state.docs].reverse()) {
    const actor = users[doc.role] || users.owner;
    let status = actor ? await deleteDoc(asUser(actor), doc.path) : 0;
    if (status !== 200) status = await deleteDoc(adminHeaders(), doc.path);
    checks.push({label: `apagar ${doc.path.split('/')[0]}`, ok: status === 200, detail: `HTTP ${status}`});
  }
  for (const householdId of [...new Set(state.households || [])]) {
    const status = await deleteDoc(adminHeaders(), `households/${householdId}`);
    checks.push({label: 'apagar households (admin)', ok: status === 200, detail: `HTTP ${status}`});
  }
  for (const stored of state.users) {
    const user = users[stored.role];
    const result = user ? await http(`${authBase}/accounts:delete?key=${key}`, {method: 'POST', body: {idToken: user.idToken}}) : {status: 0};
    checks.push({label: `apagar usuário ${stored.role}`, ok: result.status === 200, detail: `HTTP ${result.status}`});
  }
  const passed = checks.every((check) => check.ok);
  results.push({code: 'S12', title: 'limpeza (dados e usuários de teste)', passed, checks});
  console.log(`${passed ? 'APROVADO' : 'REPROVADO'} S12 limpeza (dados e usuários de teste)`);
  for (const check of checks.filter((c) => !c.ok)) console.log(`   FALHOU ${check.label} — ${check.detail}`);
  if (passed) { fs.rmSync(CREDENTIALS_FILE, {force: true}); markLedger(state.run, 'clean'); }
  else console.log(`Algo ficou: ${path.basename(CREDENTIALS_FILE)} foi mantido para rodar --cleanup-only de novo.`);
}

function writeReport() {
  fs.mkdirSync(REPORT_DIR, {recursive: true});
  const file = path.join(REPORT_DIR, `validation-${projectId}-${new Date().toISOString().replace(/[:.]/g, '')}.json`);
  // Sem e-mails, senhas, tokens nem uids: só cenários e verificações.
  fs.writeFileSync(file, JSON.stringify({projectId, run, mode: productionMode ? (emulator ? 'production-simulated' : 'production') : (emulator ? 'emulator' : 'staging'), finishedAt: new Date().toISOString(),
    node: process.version, results}, null, 2));
  console.log(`Relatório: ${path.relative(process.cwd(), file)}`);
}

main().catch((error) => {
  console.error(`ERRO: ${sanitize(error.message)}`);
  console.error(`Rode "node validate.cjs --project ${projectId} --cleanup-only" para apagar o que foi criado.`);
  process.exit(1);
});
