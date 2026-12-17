#!/usr/bin/env node
'use strict';
// SOMENTE LEITURA. Mostra qual ruleset está ativo no Firestore do projeto e
// compara o SHA-256 do conteúdo com as versões conhecidas. Só faz GET; não
// publica, não altera release, não grava nada no projeto.
// Usa o login já existente do Firebase CLI (firebase login). Sem login, para.
//
// Uso: node check_active_rules.cjs [--project saturnduospend]
const crypto = require('node:crypto');
const path = require('node:path');
const FT = process.env.FIREBASE_TOOLS_LIB
  || path.resolve(__dirname, '../../../firestore-security-tests/node_modules/firebase-tools/lib');
const {requireAuth} = require(path.join(FT, 'requireAuth.js'));
const {getAccessToken} = require(path.join(FT, 'auth.js'));
const {configstore} = require(path.join(FT, 'configstore.js'));

const index = process.argv.indexOf('--project');
const project = index > 0 ? process.argv[index + 1] : 'saturnduospend';
const KNOWN = {
  '35b01e946d5d12d8dd46c8a8835353a596d7b4d587c498cab45f61727fb3c218': 'v3 (firestore.rules.interim-v3)',
  '7c8c745f543ced4d0e3bd0bc7efd379356bac5959035131601aa21c044f282c1': 'v2 (firestore.rules.interim-v2)',
  '0ab5eeda3a3cb77d443b9a4ca377b738978854d483a5f9a7848e6148bd992b3f': 'publicada antes da v2 (71cf27eb, backup de 2026-07-30)',
};

async function main() {
  await requireAuth({}, true);
  const tokens = configstore.get('tokens');
  if (!tokens?.refresh_token) throw new Error('sem login do Firebase CLI; rode "firebase login" (eu não faço login).');
  const {access_token: token} = await getAccessToken(tokens.refresh_token, []);
  const get = async (url) => {
    const response = await fetch(url, {method: 'GET', headers: {authorization: `Bearer ${token}`}});
    if (response.status !== 200) throw new Error(`GET ${url} -> HTTP ${response.status}`);
    return response.json();
  };
  const base = 'https://firebaserules.googleapis.com/v1';
  const release = await get(`${base}/projects/${project}/releases/cloud.firestore`);
  const ruleset = await get(`${base}/${release.rulesetName}`);
  const files = ruleset.source?.files || [];
  console.log(`projeto: ${project}`);
  console.log(`release cloud.firestore -> ${release.rulesetName}`);
  console.log(`release atualizada em: ${release.updateTime}; ruleset criado em: ${ruleset.createTime}`);
  for (const file of files) {
    const sha = crypto.createHash('sha256').update(file.content).digest('hex');
    const lf = crypto.createHash('sha256').update(file.content.replace(/\r\n/g, '\n')).digest('hex');
    console.log(`arquivo: ${file.name}  SHA-256 ${sha}  => ${KNOWN[sha] || KNOWN[lf] || 'DESCONHECIDO'}`);
  }
}
main().catch((error) => { console.error(`ERRO: ${error.message}`); process.exit(1); });
