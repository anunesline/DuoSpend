# Revisão consolidada da v3 + função de remoção (2026-12-17, NÃO publicada)

Nada foi publicado. A produção continua com a v2: ruleset d61ce134,
SHA-256 `7c8c745f…282c1`. Nenhuma função está publicada, porque o projeto
está no Spark.

- **Regras candidatas:** `firestore.rules.interim-v3`, SHA-256
  `35b01e946d5d12d8dd46c8a8835353a596d7b4d587c498cab45f61727fb3c218`.
- **Diff das regras:** `v3_final_consolidated.diff` (v2 publicada → v3).
- **Diff da função:** `functions/membership.js`.
  - `functions_membership_final.diff`: contra o app instalado 006f8aa0.
    Inclui o trabalho local anterior de casa e cartões.
  - `functions_membership_vs_backup.diff`: contra o backup 92e9fdec, só as
    metas.
- **Evidências:** pasta `final_20261217/`, testes rodados de novo no estado
  final.

## 1. As sete correções

| # | Correção | Onde | Testes | Situação |
|---|---|---|---|---|
| 1 | Leitura dos itens de lista pelo escopo da lista | `listScopeRead()` + `household_list_items` read (a exclusão continua só por `scopedRead`) | V3-08; app instalado: 4 itens carregam em Solo e Nós, CRUD 4→5→4; sonda `listid_query_probe_20261216.txt` | OK |
| 2 | Bloqueio do membro removido | `householdStillMember()` em `scopeMember` + leitura de `households` fechada; a função grava `households/{id}` 'closed' na mesma transação | V3-01..V3-05; app instalado: removido negado em 14/14 | OK, depende da função (seção 3) |
| 3 | Proteção das rotinas (e listas, itens e tarefas da casa) | Via `scopeMember` (todas as coleções `household_*`) | V3-01..V3-07; app instalado: removido negado em ler, criar, editar e excluir rotinas, listas, itens e tarefas; a dona continua | OK |
| 4 | Proteção das metas compartilhadas | `goalAccess()`: meta de carteira compartilhada exige ser membro atual da carteira (get/update/delete/create e movimentos); a função tira o removido de `memberIds` | V3-09; `membership-goals.test.js`; app instalado: lista do removido = 0 metas da casa, todo acesso negado | OK, a lista depende da função |
| 5 | Responsabilidade das metas passa para a dona | `membership.js` `detachGoals()`: `createdByUserId` → dona, mais `originalCreatedByUserId` e `responsibilityTransferred*` | `membership-goals.test.js` (8); app instalado: a dona edita, retira 19 e arquiva; histórico com o autor original | OK (regra de produto aprovada em 2026-12-17) |
| 6 | Metas Solo preservadas | `goalAccess` não muda nada para `walletId` 'principal'; a função só lê metas `walletId == carteira` | V3-09 (Solo); função: Solo e outras carteiras intactas; app instalado: Solo da dona e do removido intactas | OK |
| 7 | Compatibilidade com o app instalado (006f8aa0) | Sem mudança no app; a consulta de metas por `memberIds` continua válida | App instalado: 105/105; app atual: A02 aprovado | OK |

## 2. Testes consolidados (rodados de novo em 2026-12-17, emulador, projeto demo)

| Conjunto | Resultado |
|---|---|
| Regras, suíte completa (`npm run test:proposed`) | **88/88** |
| Testes da v3 (`interim-v3-rules.test.js`) | 10/10, 343 verificações, 0 divergências |
| Suíte da v2 contra a v3 | 4/4 |
| Pacote de 57 casos contra a v3 | **idêntico à v2**. O único caso diferente da v1 é o consumidor 'principal' fechado, já aprovado na v2 |
| Funções, unidade (`npm test`) | **41/41**, sendo 8 de metas na remoção |
| Funções, e2e (`npm run test:e2e`) | **88/88** |
| App instalado 006f8aa0 no AVD (virtual) | **105/105 casos**. O fim do teste aparece como falho pelo defeito do próprio teste ("disposed"), já documentado |
| App atual, teste completo A02 contra a v3 | aprovado: 27 negados, 3 diferenças da exceção B, a) e b) registradas, **0 inesperados** |

## 3. Dependências para publicar as funções

1. **Plano Blaze no `saturnduospend`.** Hoje está no Spark (verificado pela
   API de faturamento). Decisão da Aline.
2. **Validação antes num projeto de teste separado**
   (`staging_functions_plan.md`). Precisa de Blaze, cartão e alerta de
   orçamento.
3. **Região e runtime:** região us-central1, porque o app instalado chama a
   região padrão. O runtime do pacote passou para `engines.node = "22"` em
   2026-12-17, porque o Node 20 foi desativado pelo Google em 2026-10-30
   (testado de novo com Node 22: 31/31, 5/5, AVD 105/105).
4. **Origem do código.** A pasta `functions/` local tem outras alterações não
   commitadas além de `membership.js`: 7 arquivos e cerca de 1.200 linhas
   contra 006f8aa0, de trabalho anterior de cartões e financeiro. Uma
   publicação envia a pasta inteira. Antes de publicar é preciso definir e
   revisar o commit exato que vai.
5. **Funções do conjunto de membros:**
   - `acceptPartnerInvite`, `removeSharedMember` e `leaveSharedWallet`;
   - a função interna de reconciliação de cartões que elas chamam
     (`card-access.js`);
   - `ensureHouseholdDocument`, que existe no `index.js`.

   O app instalado também chama outras funções (`moveSavingsGoalMoney`,
   transferências, cartões etc.). Hoje elas não existem em produção: é uma
   limitação já atual, fora deste escopo.
6. **Índices:** a consulta `savingsGoals where walletId ==` usa um índice de
   campo único, criado automaticamente. Não há segredos nem variáveis de
   ambiente.
7. **Permissões:** conta Proprietária. Arquivo de publicação próprio, sem o
   bloqueio do emulador, separado do `firebase.json` de produção.
8. **Ordem:**
   1. Publicar a **v3**.
   2. Observar.
   3. Publicar as **funções de membros**.

   Nunca publicar as funções antes da v3. Depois que houver remoções, nunca
   voltar para a v2.
9. **Reversão por etapa:**
   - **v3 → v2:** é seguro **só** antes de qualquer remoção ou saída feita
     pela função.
   - **Funções:** apagar a função (`functions:delete`). O que ela já gravou
     (casas fechadas, metas transferidas) fica gravado e continua correto
     com a v3.

## 4. Riscos que ficaram

1. **a)** Atualização de transação compartilhada. **b)** Atualização de
   orçamento compartilhado. As duas ficam para a regra definitiva.
2. **Exceções A, B e C da v2:** cartões, eventos de consumo e perfil de
   usuário legíveis por qualquer conta logada. Ficam para a regra definitiva.
3. **Convite, remoção e saída** só funcionam com as funções publicadas. Sem
   elas, um casal não se forma nem se desfaz pelo app em produção, como já
   acontece hoje.
4. **Casais que já existem:** os 2 em produção não têm o documento de casa.
   Para eles a v3 se comporta como a v2 até a primeira mudança de membros
   feita pela função.
5. **Mudança direta em `memberIds`** sem passar pela função não fecha a casa.
   Só o backend deveria fazer isso.
6. **Consulta de metas por autor** feita fora do app pelo autor removido:
   depois da transferência ele deixa de ser o autor, então o risco fica
   eliminado nas metas transferidas.
7. **Mínimo de versão do app não ativo** (`min_version_gate.md`). Versões
   antigas continuam podendo acessar.
8. **Regra de transição e regra definitiva** ainda estão por fazer. A v3 é
   intermediária.
9. **Autor original não aparece na tela.** Está registrado como melhoria no
   roadmap ("Docs plus/04 - Roadmap.md", Fase 4). Os dados já ficam gravados.
10. **Leituras a mais por acesso:** até 2 em rotinas e listas, 1 a 2 em metas
    e até 3 em itens lidos pela lista. O custo é pequeno, mas existe.
11. **As evidências vêm só do emulador e do AVD virtual.** O teste nos dois
    celulares físicos está pausado.
12. **Limite de 400 metas por carteira** numa remoção. Acima disso a remoção
    é recusada inteira.
