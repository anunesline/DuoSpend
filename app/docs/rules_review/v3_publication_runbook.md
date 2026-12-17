# Runbook — publicar as regras v3 no `saturnduospend` (SEM Functions)

Preparado em 2026-12-17. **Publicado em 2026-12-17 14:56 UTC** (ver o fim
deste arquivo), com o OK da Aline. Este runbook cobre **só as regras**: as
Functions ficam para depois do Blaze (lembrete: 5/1/2027).

## 0. O que muda e o que não muda

| | Hoje (v2, d61ce134) | Com a v3, sem Functions |
|---|---|---|
| Itens de lista carregados pelo `listId` (app instalado) | Negado: a lista abre vazia | **Carregam** (`listScopeRead`) |
| Meta de carteira compartilhada | Basta estar em `memberIds` da meta | Também precisa ser membro atual da carteira (`goalAccess`) |
| `households/{id}` | Ignorado | Não existe em produção (0 docs) e só o backend grava, então o id decide, igual à v2 |
| Convite: aceitar, remover parceiro, sair da casa | Falham (callables não existem) | **Igual: continuam falhando** |
| Limitações a) e b) (parceiro edita transação; dona edita orçamento do parceiro) | Abertas | **Iguais** |
| Exceções A, B e C (cartões, eventos de consumo, perfis legíveis) | Abertas | **Iguais** |
| Ex-membro perde acesso à casa | Não | Só quando o backend fecha a casa, ou seja, **só com as Functions** |

## 1. Checagens prévias (todas precisam passar)

1. Na pasta `app/`, conferir o arquivo e o config:
   ```powershell
   Get-FileHash firestore.rules.interim-v3 -Algorithm SHA256
   ```
   Esperado: `35B01E946D5D12D8DD46C8A8835353A596D7B4D587C498CAB45F61727FB3C218`
   (o mesmo dos testes e do backup `71ef9e68`).
   `firebase.interim-v3-release.json` deve conter **só**
   `firestore.rules → firestore.rules.interim-v3` (sem functions, indexes,
   storage ou hosting).
2. Regras ativas agora (somente leitura, usa o login do Firebase CLI):
   ```powershell
   node docs/rules_review/v3_publication/check_active_rules.cjs --project saturnduospend
   ```
   Esperado: `rulesets/d61ce134-8c07-4631-bcd9-ff15d085d44c`, SHA
   `7c8c745f…82c1` ⇒ v2. Se for outro ruleset: **NO-GO**, parar e analisar.
3. Backups de reversão presentes:
   - v2: `firestore.rules.interim-v2` (`7c8c745f…82c1`) + `firebase.interim-release.json`;
   - anterior: `docs/rules_backup/firestore.rules.published-71cf27eb-2026-07-30` (`0ab5eeda…2b3f`).
4. Confirmar que **não há Functions** no projeto (Console → Functions vazio).
   Com isso nenhuma remoção de membro pode acontecer, o que mantém o
   rollback para a v2 seguro.

## 2. Comando (só com o OK final da Aline)

Na pasta `app/`:
```powershell
firebase deploy --config firebase.interim-v3-release.json --project saturnduospend --only firestore:rules
```
Saída esperada: `released rules firestore.rules.interim-v3 to cloud.firestore`
e `Deploy complete!`.

## 3. Verificação logo depois

1. `node docs/rules_review/v3_publication/check_active_rules.cjs --project saturnduospend`
   → um **ruleset novo**, arquivo `firestore.rules.interim-v3`, SHA
   `35b01e94…c218` ⇒ v3. Anotar o id do ruleset novo.
2. Smoke no app instalado (celular da Aline):
   - login e Home abrem normalmente (Solo e Nós);
   - **lista de compras com 4 itens carrega** (antes abria vazia);
   - marcar/desmarcar um item; criar e editar uma transação Solo;
   - metas abrem; carteira e cartão abrem;
   - nenhuma mensagem de "sem permissão".
3. GO/NO-GO:
   - **GO:** SHA v3 confirmado, Home OK, lista com 4 itens, nada novo
     negado.
   - **NO-GO → rollback imediato:** Home ou qualquer tela que funcionava
     antes passa a falhar, ou aparece erro de permissão novo.

## 4. Rollback para a v2

Seguro **enquanto não existir nenhuma Function** (nenhuma remoção de membro
pode ter acontecido). **Depois que as Functions forem publicadas e houver
qualquer remoção, NUNCA voltar para a v2**: a v2 ignora `households` e o
ex-membro recuperaria o acesso à casa.

Na pasta `app/`:
```powershell
firebase deploy --config firebase.interim-release.json --project saturnduospend --only firestore:rules
```
Depois: `check_active_rules.cjs` deve mostrar o arquivo
`firestore.rules.interim-v2`, SHA `7c8c745f543ced4d0e3bd0bc7efd379356bac5959035131601aa21c044f282c1`.
(O ruleset terá um id novo com o mesmo conteúdo da d61ce134. Pelo console,
também dá para reativar a d61ce134 em Firestore → Regras → Histórico.)

## 5. Monitoramento

- Primeiras 2 horas e depois uma vez por dia por 7 dias:
  Console do Firebase → Firestore → Uso (avaliações de regras) ou Cloud
  Monitoring → métrica `firestore.googleapis.com/rules/evaluation_count`
  filtrada por `result = DENY`.
- Comparar com o mesmo período antes da publicação. Aumento ligado a uma
  tela do app → rollback e análise.
- Hoje já existem negações esperadas (aceitar convite e remover parceiro
  falham por falta das Functions, não pelas regras).

## 6. Riscos

1. **Metas de carteira compartilhada:** com a v3, quem está em
   `memberIds` da meta, mas não na carteira, perde o acesso a ela. Como
   ninguém conseguiu entrar numa carteira compartilhada (as callables não
   existem), isso só afetaria metas criadas de forma atípica. Opcional:
   contagem somente leitura das metas com `walletId` de carteira
   compartilhada antes de publicar.
2. **App instalado é a versão antiga:** testado sob a v3 no AVD, com
   Functions (105/105) e sem Functions (seção 7: nada novo negado).
4. **Aportes em metas** e outras ações que usam callables continuam
   falhando, como hoje.
3. Convite, aceite, remoção e saída continuam sem funcionar até as
   Functions (Blaze). No app atual, aceitar convite mostra "Não foi
   possível aceitar o convite."; encerrar a conexão não mostra mensagem (o
   erro não é tratado na tela, o app não fecha). Igual à v2 hoje.

## 7. Evidências

- `firestore.rules.interim-v3` = `35b01e94…c218`, igual ao backup `71ef9e68`.
- Suíte de regras: 88/88 (`functions_release_membership/lockfix_and_registration/rules_suite_summary.txt`).
- App instalado sob v3 **com** Functions no emulador: 105/105.
- App instalado sob v3 **sem** Functions (2026-12-17, AVD virtual, só emuladores de
  Auth e Firestore, config `v3_publication/firebase.v3-nofn.json.txt`):
  `v3_publication/installed_app_v3_no_functions.txt`.
  - 52 casos executados: 48 iguais ao esperado; os 4 diferentes são aportes em
    metas, que passam por callable e falham com `unavailable` (sem relação com
    as regras; em produção já falham hoje com a v2).
  - Listas Solo e Nós com 4 itens carregam; criar/editar/apagar item OK; a
    lista Solo da dona continua negada ao parceiro; metas Solo e Nós listam,
    abrem e editam; rotinas e tarefas OK; Home Solo e Nós carregam o saldo.
  - O teste para na remoção do parceiro (`removeSharedMember` → `unavailable`),
    que precisa das Functions. Era o esperado.
  - O erro de consumidores da carteira principal (`permission-denied`) aparece
    igual na rodada com Functions e vem da v2 (consumidores `principal`
    fechados); não é novo.
- Leitura das regras ativas antes (2026-12-17, só GET):
  `v3_publication/pre_publication_check_*.txt` → d61ce134, v2.

## Publicado (2026-12-17 14:56 UTC)

- Autorização: mensagem da Aline em 2026-12-17 14:55 UTC ("sim, pode publicar, por favor").
- Comando, na pasta `app/`:
  `firebase deploy --config firebase.interim-v3-release.json --project saturnduospend --only firestore:rules`
  → "released rules firestore.rules.interim-v3 to cloud.firestore", "Deploy complete!".
- **Antes:** release `cloud.firestore` → `rulesets/d61ce134-8c07-4631-bcd9-ff15d085d44c`
  (`firestore.rules.interim-v2`, SHA `7c8c745f…82c1`).
- **Depois:** release `cloud.firestore` → `rulesets/50f6c59d-5bd6-4fe1-8854-48d9d9c69993`,
  criado em 2026-12-17T14:56:33.91Z, release atualizada em 2026-12-17T14:56:34.35Z,
  arquivo `firestore.rules.interim-v3`, SHA `35b01e946d5d12d8dd46c8a8835353a596d7b4d587c498cab45f61727fb3c218`.
- Functions no projeto depois da publicação: 0 (v1 e v2, leitura).
- **Rollback:** voltar para a v2 (`d61ce134`), com
  `firebase deploy --config firebase.interim-release.json --project saturnduospend --only firestore:rules`
  (SHA esperado `7c8c745f…`) ou reativando `d61ce134` no histórico de regras do console.
  Seguro só enquanto não houver Functions e nenhuma remoção de membro.
- Evidências: `v3_publication/pre_publish_*.txt`, `v3_publication/publish_v3_deploy_output.txt`,
  `v3_publication/post_publish_*.txt`.
- Pendente: smoke no celular da Aline e monitoramento de DENY (seções 3 e 5 do runbook).
