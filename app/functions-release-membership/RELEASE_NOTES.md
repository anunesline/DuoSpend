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

## Arquivos e SHA-256 (sem `node_modules` e sem este arquivo)

```
4d56952b0fb13bf8f9b6c13a6d4c34a075bac3af447636a1df4335d7576e2f97  .gitignore
2f0f432b387e302ad78bc0f8cb238f66879062c5f77f49252251a1bfdc585fb9  card-access.js
dd8cc583517f186e3e6f9975da2aa203e22a79ab7cccfe01bde85af2ceed36e7  index.js
cc22bc47e18c8d1b35b8de813c00accf350cac230cd18a14dd4251bd39016424  membership.js
7a15f2be0c31ddefa29f32d3d75276db6e02b354e5f14139d0cf00e28743bc18  package-lock.json
1c5b6f9920899f72968c2a8ab05cd89cf36b8d8812f5da2411715db9dafc9b79  package.json
a6550cef571593266b48c4de67f6738bb081b723e86b35fc420668f34c324005  test/card-access.test.js
23cda34d138cfed08c133fdb68b8af8019ba42d58aebde240bd6dc9e4f4a9e1f  test/invite-callable.e2e.test.js
1f6e1c162e6af6eddf90416132d97a816bc2be7d56e77fbb8ff517d31c4744f9  test/invite.test.js
44d8abb7b6d4d6574dc254f05fad0344f52aa44a9ea3575c148cb2e6403837d5  test/membership-goals.test.js
f6f27ae1ad5feae55a91d110d6e56108da90168bc9e009e520e318d119f55d7e  test/membership.test.js
299b0e694a9ba3b58d7efa122ee869a328d657c427b7415df68c56be5f72db5a  test/moderation.test.js
```

**SHA do pacote** (SHA-256 da lista acima, no formato `sha256sum`, ordenada):
`0ac6eda0db9545bbed84e118d7df506acfe30a38a96cf648eec198383775d746` (Node 22).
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
- Evidências: `docs/rules_review/functions_release_membership/`.
