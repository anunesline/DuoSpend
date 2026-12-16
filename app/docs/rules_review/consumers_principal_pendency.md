# Pendência: perfis de consumo com walletId "principal"

Data: 2026-12-16. Nada publicado. Backup das regras atuais e plano de rollback
inalterados (`docs/rules_backup/`, `docs/rules_publication_plan.md`).

## O que é a coleção `consumers`

- Perfis de consumo ("quem consome": Eu, filho, pet, casa) usados para
  atribuir compras/consumo. Campos gravados pelo app instalado (006f8aa0):
  `id, walletId, name, type, icon, color, isActive, createdAt, updatedAt`.
  **Não há campo de dono** (nenhum `ownerId`, `userId` ou `createdBy`).
- Quem grava no app instalado:
  - `ConsumerBootstrap.initialize`: cria `"${walletId}_owner"` com nome "Eu"
    se a carteira não tiver perfis. Chamado ao salvar uma transação
    (`NewTransactionPage._resolveConsumerId` → `ConsumerController.initializeWallet`).
  - `ConsumerLifecycleService`: cria `"${walletId}_<micros>"`, edita,
    arquiva, restaura e apaga.
  - Leitura: `where('walletId', '==', walletId)`.
- Por que "principal": no app instalado a carteira Solo de **todo** usuário se
  chama `principal`. Portanto `consumers/principal_owner` é **o mesmo
  documento para todos os usuários**: o primeiro cria "Eu", os demais o
  reutilizam, e a lista Solo mostra os perfis Solo de todo mundo. Isso já é
  mistura de dados entre contas, mesmo sem atacante.
- App atual (árvore de trabalho): perfis Solo vão para
  `users/{uid}/consumers` com id prefixado pelo uid; `getAll()` foi bloqueado.
  O app atual **não** grava mais `walletId == "principal"`.

## Dados em produção (somente leitura, contagens sem conteúdo)

- `consumers`: 11 documentos; **0** com `walletId == "principal"`.
- 5 apontam para carteiras compartilhadas existentes (`wallets/{id}`),
  6 apontam para carteiras que não existem mais (órfãos).
- Método: Firestore REST `runAggregationQuery` (COUNT) e `runQuery`
  projetando só `walletId` e nomes de documento; nenhum nome ou valor impresso.

## Risco se ficar aberto (regra intermediária v1)

- Qualquer usuário logado pode ler, listar, criar, alterar e apagar perfis
  "principal" de qualquer pessoa.
- Exposto: nomes dados aos perfis (ex.: nome de filho ou pet), tipo, ícone, cor.
  Sem valores, saldos ou transações.
- Ataque possível: renomear ou apagar perfis alheios, criar perfis falsos que
  aparecem para todos. Efeito financeiro: nenhum saldo muda; transações podem
  ficar com `consumerId` apontando para perfil apagado/alterado (só exibição
  e atribuição de consumo).
- Hoje não há nenhum documento assim em produção: o risco vale só para os que
  o app instalado criar daqui em diante.

## Alternativas

- (a) Manter aberto (4ª exceção) — `firestore.rules.interim`. Nada muda para o
  app instalado; continua o vazamento e a mistura entre contas descritos acima.
- (b) Fechar — `firestore.rules.interim-v2` (recomendado). No app instalado,
  no escopo Solo: ao salvar uma transação, a inicialização de perfis falha em
  silêncio (erro só no log, sem mensagem na tela) e a transação/compra é salva
  com `consumerId = null`. Escopo Nós e todo o resto: inalterados. Nenhuma
  outra tela do app instalado usa perfis.
- (c) Meio-termo sem mudar o app: **não é possível**. O app instalado não grava
  nenhum campo de dono e usa o mesmo id (`principal_owner`) para todos, então
  a regra não tem como saber quem criou o documento. Liberar só leitura ainda
  exporia os nomes; liberar só escrita quebraria o app do mesmo jeito que (b).

## Testes

- Executados (emulador, `npm run test:proposed`): 77/77, incluindo
  `test/interim-v2-rules.test.js` — V2-00 (v2 difere da v1 só no acesso a
  consumers), V2-01 (10 negações: Alice e terceiro não leem, listam, criam,
  alteram nem apagam "principal"), V2-02 (carteira compartilhada: membros
  listam/criam/alteram; terceiro negado; transações sem mudança).
  Saída: `interim_v2_test_run_20261216T012047Z.txt`.
- Feito em 2026-12-16 05:01 UTC: app instalado (006f8aa0) contra a v2 no AVD:
  transação Solo salva com `consumerId` nulo, sem erro na tela; Nós normal.

## Arquivos

- `firestore.rules.interim-v2` — SHA-256
  `7c8c745f543ced4d0e3bd0bc7efd379356bac5959035131601aa21c044f282c1`.
- Diff contra a v1: `interim_v2_vs_interim.diff` (4 linhas de regra/comentário).
- `firestore.rules.interim` (v1) não foi alterado: SHA-256 `08dedf98…`.
