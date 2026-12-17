# Validação das 4 funções de membros no projeto de teste (orbit-staging-a02)

Script: `validate.cjs`. Ele cria usuários de teste, chama as 4 funções por
HTTPS e confere o resultado no Firestore com os tokens dos próprios usuários,
passando pelas regras. Os cenários e os critérios estão em `CRITERIOS.md`.

**Nada aqui foi rodado contra um projeto real.** Até agora só rodou no
emulador local (projeto `demo-orbit-security`).

## Travas de segurança (sem opção para desligar)

- Só aceita `--project orbit-staging-a02` ou `--project demo-*`.
  Recusa `saturnduospend` e qualquer outro valor.
- No modo `demo-*`, exige `FIRESTORE_EMULATOR_HOST` e
  `FIREBASE_AUTH_EMULATOR_HOST` apontando para 127.0.0.1.
- No modo staging, recusa rodar se qualquer variável de emulador estiver
  definida.
- Só usa os endpoints do projeto informado. Não tem lista de projetos nem
  `.firebaserc`.
- As senhas são geradas na hora e ficam só em `.staging-credentials.local.json`.
  Esse arquivo fica nesta pasta, é ignorado pelo git e pelo deploy, e é apagado
  depois de uma limpeza completa.
- Os relatórios em `results/` não têm e-mails, senhas, tokens nem uids: os
  uids viram `<owner>`, `<member>` e assim por diante.
- A pasta `staging-validation` está no `ignore` do
  `firebase.release-membership.json`, então **não é enviada** no deploy das
  funções.

## Pré-requisitos

Feitos pela Aline no console, com aprovação específica para cada etapa:
1. Criar o projeto **Orbit Staging** com o ID `orbit-staging-a02`.
2. Ligar o **Blaze** e criar o **orçamento de US$ 5 por mês**, com alertas em
   50%, 80% e 100%.
3. **Firestore**: banco `(default)`, modo nativo, região **southamerica-east1**.
4. **Authentication**: ativar só **E-mail/senha**.
5. **Registrar um app Web** (Configurações do projeto → Seus apps → Web) e
   copiar a `apiKey` do `firebaseConfig`. É a chave pública do app, não um
   segredo, mas não deve ir para o git.
6. Ter o `gcloud` com a conta da Aline (`gcloud auth login`), para gerar um
   token de acesso temporário.

Depois, com aprovação específica para cada uma, duas publicações **só no
staging**:

7. **Publicar as regras v3 no staging.** O S10 (perda de acesso) e a
   preparação dos dados (S06) dependem delas. Com as regras padrão do projeto
   novo, que negam tudo, os cenários que gravam dados falham.
   ```
   firebase deploy --project orbit-staging-a02 --only firestore:rules --config <config com "firestore": {"rules": "firestore.rules.interim-v3"}>
   ```
8. **Publicar só o pacote das 4 funções no staging:**
   ```
   firebase deploy --config firebase.release-membership.json --project orbit-staging-a02 --only functions:membership
   ```

## Como rodar no staging (depois dos passos 1 a 8)

Em PowerShell, a partir de `app/functions-release-membership/staging-validation`:

```powershell
$env:ORBIT_VALIDATION_ADMIN_TOKEN = (gcloud auth print-access-token)
node validate.cjs --project orbit-staging-a02 --api-key <apiKey do app Web>
```

- Precisa de Node 22 ou mais. Não usa dependências: só `fetch` e `crypto` do
  Node.
- O token de admin (cerca de 1 hora de validade) só é usado para duas coisas:
  marcar como verificados os e-mails dos usuários de teste, porque não há
  caixa de e-mail real, e apagar os documentos `households/*`, que nenhum
  cliente pode apagar. Todo o resto usa os tokens dos usuários.
- O resultado aparece na tela e em `results/validation-orbit-staging-a02-<data>.json`.
  O processo sai com código 0 só se todos os cenários forem aprovados.
- A limpeza (S12) roda no fim, sozinha. Se a rodada parar no meio:
  ```powershell
  node validate.cjs --project orbit-staging-a02 --api-key <apiKey> --cleanup-only
  ```

## Como rodar no emulador (o que já foi feito)

```bash
firebase emulators:exec --only auth,firestore,functions --config <config de teste> --project demo-orbit-security \
  "node validate.cjs --project demo-orbit-security"
```

A config de teste carrega `firestore.rules.interim-v3` e só a codebase
`membership` (o pacote). No emulador, o token de admin é o `owner` do próprio
emulador.

## Custos esperados no staging

Uma rodada cria 4 usuários e cerca de 20 documentos, faz cerca de 40 chamadas
de função e cerca de 80 leituras. Isso fica muito abaixo das cotas gratuitas
(ver `docs/rules_review/staging_project_proposal.md`).
