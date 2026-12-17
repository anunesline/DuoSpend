# functions-release-membership (preparado em 2026-12-17, NÃO publicado)

Pacote separado com só as 4 funções de membros, para o app instalado.
Aprovado pela Aline em 2026-12-17 01:02.

- **Origem:** `app/functions` do commit `006f8aa0` (`git archive`, só leitura).
- **Mudanças em relação à origem** (diff completo:
  `docs/rules_review/functions_release_membership_vs_006f8aa0.diff`):
  1. `membership.js`:
     - tira o membro removido ou que saiu do `memberIds` das metas da
       carteira;
     - transfere para a dona as metas que ele criou (`createdByUserId` →
       dona, mais `originalCreatedByUserId` e `responsibilityTransferred*`);
     - correção de segurança: checa a permissão antes do retorno "já
       removido".
  2. `index.js`: exporta **só** `acceptPartnerInvite`, `ensureHouseholdDocument`,
     `leaveSharedWallet` e `removeSharedMember`. O código dessas 4 é idêntico
     à origem. As outras 14 funções do 006f8aa0 foram retiradas.
  3. `package.json`: só as listas de testes (unidade e ponta a ponta das 4
     funções).
  4. `test/membership-goals.test.js` foi adicionado. Saíram
     `card-sharing-callable.e2e` e `financial-reversal.e2e`, que testam
     funções que não estão no pacote.
  5. `.gitignore` (`node_modules/`) e este arquivo foram adicionados.
- **`node_modules/`:** cópia exata da árvore rastreada no 006f8aa0. Não entra
  na publicação (`ignore`); a nuvem instala pelo `package-lock.json`.
- **Runtime:** `engines.node = "22"` (mudado de "20" em 2026-12-17, aprovado
  pela Aline às 01:56). O Google desativou o Node 20 em 2026-10-30. O Node 22
  na 1ª geração vale até 2027-04-30 (descontinuação) e 2027-10-31
  (desativação). A mudança está em `package.json` e no campo `engines` da raiz
  do `package-lock.json`; o lock não foi regenerado. Evidências do Node 22
  (v22.24.0, SHA do zip conferido): `docs/rules_review/functions_release_membership/node22/`.
- **Correções de 2026-12-17 (aprovadas pela Aline às 13:44):**
  1. `package-lock.json` atualizado só nas dependências transitivas
     (`npm audit fix --package-lock-only`, sem `--force`): websocket-driver
     0.7.5→0.8.3, websocket-extensions 0.1.4→0.3.0, body-parser 1.20.8→1.20.9,
     node-forge 1.4.0→1.4.5, qs 6.16.0→6.16.3, semver 7.8.5→7.8.6,
     fast-xml-parser 5.11.2→5.12.1, fast-xml-builder 1.3.1→1.3.2, is-unsafe
     2.0.2→2.0.3, xml-naming 0.3.0→0.3.1. firebase-admin (12.7.0) e
     firebase-functions (5.1.1) não mudaram; `package.json` byte-idêntico.
     Audit depois: 0 críticas, 0 altas, 9 moderadas (cadeia do uuid).
  2. `index.js`: um erro ao carregar ou registrar as funções agora é
     registrado e **relançado**, sem ser engolido, e há uma checagem
     (`assertCallablesRegistered`) que falha se uma das 4 não estiver
     exportada. Um pacote vazio não passa mais pela análise do deploy.
  3. `test/membership.test.js`: +2 testes da checagem das exportações.
  Evidências: `docs/rules_review/functions_release_membership/lockfix_and_registration/`.

## Arquivos e SHA-256 (sem `node_modules`, sem `staging-validation/` e sem este arquivo)

```
4d56952b0fb13bf8f9b6c13a6d4c34a075bac3af447636a1df4335d7576e2f97  .gitignore
2f0f432b387e302ad78bc0f8cb238f66879062c5f77f49252251a1bfdc585fb9  card-access.js
48a21e633be57a6d9f2399863e3cedf282dc278c2ed8a3367392f89efd521128  index.js
cc22bc47e18c8d1b35b8de813c00accf350cac230cd18a14dd4251bd39016424  membership.js
fc0b7f020c964afcb69ab429eb68ce2d3b883209d1eec092506deabbeac6e924  package-lock.json
1c5b6f9920899f72968c2a8ab05cd89cf36b8d8812f5da2411715db9dafc9b79  package.json
a6550cef571593266b48c4de67f6738bb081b723e86b35fc420668f34c324005  test/card-access.test.js
23cda34d138cfed08c133fdb68b8af8019ba42d58aebde240bd6dc9e4f4a9e1f  test/invite-callable.e2e.test.js
1f6e1c162e6af6eddf90416132d97a816bc2be7d56e77fbb8ff517d31c4744f9  test/invite.test.js
44d8abb7b6d4d6574dc254f05fad0344f52aa44a9ea3575c148cb2e6403837d5  test/membership-goals.test.js
8385d05cb075963d0d8a87b2b50987933feedf7dd52ec8772a02d469a0696444  test/membership.test.js
299b0e694a9ba3b58d7efa122ee869a328d657c427b7415df68c56be5f72db5a  test/moderation.test.js
```

**SHA do pacote** (SHA-256 da lista acima, no formato `sha256sum`, ordenada):
`963c0e3fa9e1820224684bfd46a7c57a06adca149f5afbdf6129c0b425dee607` (Node 22, lock corrigido e registro visível).
Antes das correções de 2026-12-17: `0ac6eda0db9545bbed84e118d7df506acfe30a38a96cf648eec198383775d746`.
Antes, com Node 20: `f5080397ff202de0276aa31181fb927b2ee11364c374aaee60755f18dd9e591e`.

## Publicação (NÃO executada; só depois da v3, com aprovação)

Arquivo: `app/firebase.release-membership.json`, com codebase `membership`
e só a seção `functions`. Comando previsto:

```
firebase deploy --config firebase.release-membership.json --project <projeto> --only functions:membership
```

- Publicar uma codebase apaga as funções **daquela codebase** que não estão
  no pacote. A produção hoje não tem nenhuma função, então nada é apagado.
- Quando o código de cartões e finanças for publicado na codebase padrão com
  os mesmos nomes, será preciso tirar essas 4 da codebase `membership`
  antes.

## Testes (emulador, projeto demo; o pacote copiado byte a byte para uma pasta temporária)

- `npm test`: **31/31**.
- `npm run test:e2e`: **5/5** (convite).
- App instalado 006f8aa0 no AVD, com regras v3 e este pacote: **105/105**.
  - O aporte em meta veio de uma segunda codebase só de teste, com as outras
    funções do 006f8aa0.
  - O removido ficou com 0 metas da casa. A dona editou, retirou e arquivou a
    meta herdada, com o autor original registrado.
- **Repetido com Node 22.24.0 em 2026-12-17:** `npm ci` ok (239 pacotes, sem
  EBADENGINE), `npm ls --all` sem erro, `npm test` 31/31, e2e 5/5, app
  instalado no AVD 105/105 (emulador de Functions usando node@22).
- **Depois das correções de 2026-12-17 (lock e registro visível), Node 22.24.0:**
  `npm test` 33/33 (31 + 2 da checagem), e2e 5/5, regras v3 88/88, app
  instalado no AVD 105/105 e `staging-validation/validate.cjs` no emulador
  12/12 cenários.
- Evidências: `docs/rules_review/functions_release_membership/`.
