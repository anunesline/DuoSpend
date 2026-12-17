# Análise do npm audit do pacote functions-release-membership (2026-12-17)

Pedido da Aline em 2026-12-17 03:26: análise detalhada **antes** de qualquer
correção. **Nenhuma dependência foi atualizada.** `package.json`,
`package-lock.json` e `node_modules` do pacote estão iguais ao que foi para o
backup `c07c0d86`.

Como foi feito:
- `npm audit --json` e `npm ls` rodaram com Node 22.24.0 numa cópia do pacote
  fora do repositório. O lock da cópia é byte a byte o do pacote.
- O lock do pacote é o mesmo do `app/functions/` em `006f8aa0`. Os avisos vêm
  dele, não do Node 22.

## 1. As 15 entradas do audit

O npm conta pacote por pacote. Várias entradas moderadas existem só porque
dependem de outra vulnerável, marcadas abaixo como "herdada".

| # | Pacote | Versão instalada | Severidade | Direta? | Cadeia (`npm ls`) | Avisos (GHSA) | Faixa vulnerável | Corrigido em | A correção exige subir direta? |
|---|---|---|---|---|---|---|---|---|---|
| 1 | websocket-driver | 0.7.5 | **crítica** | não | firebase-admin 12.7.0 → @firebase/database-compat 1.0.8 → @firebase/database 1.0.8 → faye-websocket 0.11.4 → websocket-driver | 8: GHSA-v36f-rjg3-3v46 (crítica), c4gv-fww2-jp3r, 9g4r-f5gq-qjrr, 7487-9gcw-9w8w, v674-7268-hvqh, j7r2-xppq-m353, mxfr-rg9v-vp3c, pgmr-8h6h-x8vv (altas) | <0.8.3 | 0.8.3 | **Não.** faye-websocket aceita `>=0.5.1`; basta o lock |
| 2 | body-parser | 1.20.8 | **alta** | não | firebase-functions 5.1.1 → express 4.22.3 → body-parser | GHSA-27r3-jxmh-p828 (DoS com bytes depois de um corpo comprimido) | <1.20.9 | 1.20.9 | **Não.** express pede `~1.20.5`; basta o lock |
| 3 | node-forge | 1.4.0 | **alta** | não | firebase-admin 12.7.0 → node-forge | 24 avisos. Os altos: 7wch-p9px-956x (ReDoS no PEM), jc66-7q78-782g (PKCS#12), 8hrf-8g6f-7xwp e hqq3-7jhf-c5jx (TLS), 5x38-2vff-x55p (X.509), 6qrw-m8cv-hcxf e 2g46-22mc-6gwp (assinatura RSA forjada), rhr8-3pm8-cq29 (ASN.1). Mais 8 moderados e 8 baixos | <=1.4.3 | 1.4.5 | **Não.** admin pede `^1.3.1`; basta o lock |
| 4 | fast-xml-parser | 5.11.2 | moderada | não | firebase-admin → @google-cloud/storage 7.22.0 → fast-xml-parser | GHSA-7cfw-w2rf-f3jc, 474x-hrwr-fgx4 (lentidão e DoS no XML) | <=5.12.0 | 5.12.1 | Não |
| 5 | qs | 6.16.0 | moderada | não | firebase-functions → express → qs (e body-parser → qs) | GHSA-6pq8-jhm2-2vcw (`stringify` com `arrayFormat:'comma'`) | 6.7.0–6.16.0 | 6.16.3 | Não |
| 6 | semver | 7.8.5 | moderada | não | firebase-admin → jsonwebtoken 9.0.3 → semver | GHSA-rfgr-cjwv-66j6 (ReDoS ao ler uma faixa de versão) | 7.0.0–7.8.5 | 7.8.6 | Não |
| 7 | uuid | 9.0.1 e 10.0.0 | moderada | não | firebase-admin → uuid 10; firestore → google-gax → uuid 9; storage → gaxios e teeny-request → uuid 9 | GHSA-w5hq-g745-h8pq (falta checar limites em v3, v5 e v6 **quando se passa um buffer**) | <11.1.1 | 11.1.1 | **Sim:** firebase-admin 14 |
| 8 | gaxios | 6.7.1 | moderada (herdada de uuid) | não | storage e google-auth-library → gaxios | — | 6.4.0–6.7.1 | lock | Não |
| 9 | google-gax | 4.6.1 | moderada (herdada de uuid e retry-request) | não | firestore 7.11.6 → google-gax | — | até 4.6.1 | — | Sim: admin 14 |
| 10 | retry-request | 7.0.2 | moderada (herdada de teeny-request) | não | google-gax e storage → retry-request | — | 7.0.0–7.0.2 | — | Sim: admin 14 |
| 11 | teeny-request | 9.0.0 | moderada (herdada de uuid) | não | storage → teeny-request | — | 3.9.1–9.0.0 | — | Sim: admin 14 |
| 12 | @google-cloud/firestore | 7.11.6 | moderada (herdada de google-gax) | não | firebase-admin → firestore | — | 7.6.0–7.11.6 | 9.x (com admin 14) | Sim: admin 14 |
| 13 | @google-cloud/storage | 7.22.0 | moderada (herdada) | não | firebase-admin → storage | — | 5.19.0–8.0.0 | 8.4+ (com admin 14) | Sim: admin 14 |
| 14 | firebase-admin | 12.7.0 | moderada (herdada) | **sim** | direta | — | 10.2.0–14.3.0 | 14.7.0 | É a própria |
| 15 | firebase-functions | 5.1.1 | moderada (herdada de firebase-admin) | **sim** | direta | — | 5.0.0–6.1.0 | 6.6.0 ou 7.4.1 | É a própria |

Total: 1 crítica, 2 altas e 12 moderadas.

## 2. O código das 4 funções chega ao código vulnerável?

As 4 funções são `acceptPartnerInvite`, `ensureHouseholdDocument`,
`leaveSharedWallet` e `removeSharedMember`, todas callables v1. O código delas
usa só três coisas:
- `require('firebase-functions/v1/https')`, com `onCall` e `HttpsError`;
- `firebase-admin` com `initializeApp()`, `firestore()` (leituras, escritas
  e transações) e `auth().verifyIdToken()`;
- `firebase-admin/firestore`, com `FieldValue`.

**Teste prático, com Node 22, no emulador.** Carreguei o `index.js` do pacote,
fiz login de um usuário, rodei `verifyIdToken`, uma transação com consulta e
uma leitura. Depois listei os módulos realmente carregados:

| Módulo | Carregado durante as chamadas? |
|---|---|
| websocket-driver, faye-websocket, @firebase/database | **não** |
| body-parser, express, qs | **não** |
| node-forge | **não** |
| fast-xml-parser, @google-cloud/storage, teeny-request | **não** |
| @google-cloud/firestore, google-gax, retry-request, gaxios, uuid | sim (Firestore e autenticação com o Google) |
| jsonwebtoken, semver | sim (`verifyIdToken`) |

Onde cada pacote é exigido no código das bibliotecas:
- `websocket-driver` só entra por `firebase-admin/lib/database/index.js`. Isso
  só acontece se alguém chamar `admin.database()` (Realtime Database), o que
  o pacote nunca faz.
- `express` só é exigido em `firebase-functions/lib/bin/firebase-functions.js`.
  É o servidor local que o CLI usa **no deploy** para ler a lista de funções,
  na máquina de quem publica. Não roda na nuvem.
- `node-forge` só é exigido em `ServiceAccountCredential`, para validar uma
  chave privada de conta de serviço passada com `cert(...)`. Na nuvem, o
  `initializeApp()` sem argumentos usa a credencial do ambiente (servidor de
  metadados), sem forge.

## 3. Avaliação da crítica e das duas altas

### websocket-driver (crítica): impacto real **nenhum**

- **A falha:** um *servidor* WebSocket que lê mensagens feitas para atacar
  pode corromper dados, travar ou estourar a memória. As outras sete são DoS
  do mesmo tipo.
- **No pacote:** a biblioteca só seria usada pelo cliente do Realtime
  Database. O Orbit não usa o Realtime Database e o pacote não chama
  `admin.database()`. O módulo nem é carregado: medido acima.
- Mesmo se fosse usado, o pacote seria o *cliente*, conversando com o
  servidor do Google, e não um servidor exposto.

### body-parser (alta): impacto real **nenhum no pacote**

- **A falha:** um corpo HTTP comprimido seguido de bytes extras pode causar
  negação de serviço.
- **No pacote:** o body-parser vem do express do firebase-functions. Esse
  express só roda no CLI de deploy, na máquina de quem publica. Na nuvem,
  quem recebe e lê a requisição HTTP é o *functions framework* do runtime do
  Google, com as próprias dependências, mantidas pelo Google. O código do
  pacote não carrega express nem body-parser.
- **Risco residual:** pequeno e fora do nosso controle, na máquina de deploy,
  que só escuta localhost por alguns segundos.

### node-forge (alta): impacto real **nenhum** na nuvem; **baixo** em uso local

- **As falhas:** são 24. As principais:
  - assinaturas RSA forjadas;
  - falhas na validação de certificados X.509;
  - DoS em PEM, ASN.1 e TLS;
  - PKCS#12 fraco.
- **No pacote:** o firebase-admin usa o forge só para *ler* a chave privada de
  uma conta de serviço passada por `cert(...)`. Essa chave é sempre um
  arquivo nosso, nunca dado de um usuário.
  - Na nuvem o pacote não usa `cert(...)`, e o forge nem é carregado.
  - A verificação dos tokens dos usuários (`verifyIdToken`) usa
    `jsonwebtoken` e a criptografia nativa do Node, **não** o forge.
  - Por isso a falha de assinatura forjada não se aplica ao login.

### As moderadas que chegam a rodar

- **uuid:** a falha só existe ao gerar v3, v5 ou v6 passando um buffer de
  saída. As bibliotecas usam v4 sem buffer, para gerar IDs de requisição.
  **Nenhum.**
- **semver:** a falha é um ReDoS ao ler uma faixa de versão. O `jsonwebtoken`
  só compara a versão do próprio Node com uma faixa fixa, nunca com dado do
  usuário. **Nenhum.**
- **qs** e **fast-xml-parser** não são carregados. **Nenhum.**
- **gaxios, google-gax, retry-request, teeny-request e @google-cloud/\*:**
  herdadas do uuid. **Nenhum** além do uuid.

**Conclusão:** nenhuma das 15 entradas é alcançável por dados enviados pelo
app às 4 funções em produção. Atualizar continua sendo boa higiene, mas não é
uma correção urgente de segurança para esta entrega.

## 4. Opções de correção e compatibilidade (simuladas em cópias temporárias)

Tudo foi rodado em cópias fora do repositório, com Node 22.24.0. Os testes do
pacote rodaram no emulador: `npm test` e o e2e de convite. Nada disso entrou
no pacote.

| Opção | O que muda | Audit depois | Testes | Riscos de compatibilidade |
|---|---|---|---|---|
| **1. Só o lock** (`npm audit fix` sem `--force`) | Só transitivas: websocket-driver 0.8.3, body-parser 1.20.9, node-forge 1.4.5, qs 6.16.3, semver 7.8.6, fast-xml-parser 5.12.1. Diretas iguais: functions 5.1.1, admin 12.7.0 | **9 moderadas, 0 altas, 0 críticas** (sobra a cadeia do uuid) | **31/31, 5/5** | Mínimos: mesmas versões principais, só correções. Muda o `package-lock.json` |
| **2. functions 6.6.0 + admin 13.10.0** (mais o lock) | Sobe as duas diretas de versão principal | 8 moderadas (cadeia do uuid) | **31/31, 5/5** | admin 13 exige Node 18+ (ok com 22). functions 6 aceita admin 11 a 13 e Node 14.10+. No 6.0, `functions.config()` foi marcado como obsoleto; o pacote não usa. O pacote já importa `firebase-functions/v1/https`, o caminho que continua valendo. Muda `package.json` e lock |
| **3. functions 7.4.1 + admin 14.7.0** | Sobe para as mais novas | 0 depois do fix (sobrava 1 semver) | **QUEBRA: 2/6 arquivos, e2e 0/1. O emulador carregou ZERO funções** | admin 14 **exige Node 22+** e **removeu a API antiga** (`admin.firestore()` e `admin.auth()` não existem mais; só `getFirestore()` e `getAuth()` dos subcaminhos). Exige mudar o `index.js`. functions 7 exige Node 18+, removeu `functions.config()`, usa express 5 e TypeScript 5 |

**Cuidado descoberto na opção 3:**
- O `index.js` envolve o registro das funções num `try { … } catch (_) {}`
  (herdado do `006f8aa0`).
- Com o admin 14, o erro `admin.firestore is not a function` é engolido. O
  deploy publicaria um código com **nenhuma função**, sem erro aparente.
- Antes de qualquer mudança de versão principal, vale tornar esse `catch`
  visível, com log ou erro. Seria uma mudança de código, que fica para a sua
  decisão.

## 5. Recomendação (nada feito)

1. **Esta entrega:** a opção 1 tira a crítica e as duas altas sem mudar as
   versões principais. Ela mexe só no `package-lock.json` do pacote, e os
   testes passaram 31/31 e 5/5.
   - Se aprovada, regenero o lock do pacote com `npm audit fix` (sem
     `--force`) e testo de novo com Node 22: unidade, e2e e app no AVD.
   - Manter como está também é defensável, pela análise de impacto acima.
2. **Depois desta entrega,** junto com a migração para a 2ª geração (o Node 22
   da 1ª geração vence em 2027):
   - planejar admin 13 ou 14 e functions 7;
   - trocar `admin.firestore()` e `admin.auth()` pela API modular;
   - tornar visível o `catch` silencioso.
3. A pasta `functions/` original tem o mesmo lock, então os mesmos avisos.
   Ela não foi tocada.

## Fontes

- Avisos do GitHub Advisory Database, pelos links `GHSA-…` do `npm audit`
  (github.com/advisories/GHSA-…).
- Notas de versão do Firebase Admin Node, para o Node 22+ e a remoção do
  namespace legado no 14.0.0: https://firebase.google.com/support/release-notes/admin/node
- firebase-functions 7.0.0 (Node 18+, `functions.config()` removido, TS 5):
  https://github.com/firebase/firebase-functions/releases e
  https://newreleases.io/project/npm/firebase-functions/release/7.0.0
- Metadados do npm (`npm view`): engines e peerDependencies de
  firebase-functions 6.1.0, 6.6.0 e 7.4.1 e de firebase-admin 12.7.0, 13.10.0
  e 14.7.0; faixas de express 4.22.3 e faye-websocket 0.11.4.

Evidências (JSON do audit, simulações e prova de carregamento): `npm_audit/`.
