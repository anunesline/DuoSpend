# Critérios de aprovação — validação das 4 funções no staging

Todos os cenários usam os tokens dos próprios usuários de teste. As regras do
Firestore são aplicadas de verdade. A validação só é aprovada quando **todos**
os cenários passam, de S01 a S12.

Usuários criados:
- **dona**, **membro** e **terceiro**, com e-mail verificado;
- **não verificado**.

Os e-mails seguem o formato `staging-a02-test-<rodada>-<papel>@example.test`,
com senhas geradas na hora.

| Cenário | O que faz | Esperado | Aprovado se |
|---|---|---|---|
| S01 | Convite inválido | O terceiro tenta aceitar o convite do membro; alguém aceita um convite inexistente; um e-mail não verificado tenta aceitar; há uma chamada sem login | Respostas 403 com `invite_recipient_mismatch`, `invite_not_found` e `verified_email_required`; a chamada sem login dá 401 ou 403; a carteira continua só com a dona |
| S02 | Convite expirado | O membro aceita um convite com `expiresAt` no passado | 403 com `invite_expired`; o convite continua `pending` |
| S03 | Convite válido | O membro aceita o convite certo | 200, `status: accepted`, `idempotent: false`; o membro lê a carteira e ela tem 2 membros; a casa `household:<a>\|<b>` fica `active` e o membro a lê; o convite fica `accepted` com o membro |
| S04 | Convite reusado | O membro aceita de novo; o terceiro tenta o mesmo convite | Membro: 200 e `idempotent: true`; terceiro: 403 com `invite_unavailable`; a carteira continua com 2 membros |
| S05 | `ensureHouseholdDocument` | Chamado pelo membro, pela dona, pelo terceiro, numa carteira só com a dona e sem `walletId` | Membro e dona: 200, com a mesma casa e `idempotent: true`. Terceiro: 403 com `active_shared_wallet_required`. Sem `walletId`: 403 com `household_wallet_required`. Na carteira só com a dona: 200 e casa de 1 membro (comportamento mantido por decisão da Aline, ver abaixo) |
| S06 | Preparação | O membro cria uma meta da casa e um aporte nela, uma meta Solo, uma rotina e um item; a dona cria uma meta da casa e uma lista | Tudo criado pelas regras; o membro lê as metas, a rotina e o item; o membro lista 3 metas |
| S07 | Remoção por quem não é dono | O membro tenta remover a dona; o terceiro tenta remover o membro | 403 com `owner_cannot_be_removed` e `shared_membership_required`; a carteira continua com 2 membros |
| S08 | Remoção pela dona | `removeSharedMember(carteira, membro)` | 200, `idempotent: false`, `goalsDetached: 2`; a carteira fica só com a dona. Na meta criada pelo membro: `createdByUserId` = dona, `originalCreatedByUserId` = membro, `responsibilityTransferredFrom/To` = membro/dona, `responsibilityTransferReason` = `member_removed`, `responsibilityTransferredAt` preenchido, membro fora de `memberIds`, valor, nome e status iguais, e o aporte igual, com o autor original. A meta da dona só perde o membro, sem campos de transferência. A meta Solo do membro não muda (nem o `updatedAt`). A casa antiga fica `closed` |
| S09 | Idempotência | Repetir a remoção | 200, `idempotent: true`, `goalsDetached: 0`; a meta não muda |
| S10 | Perda de acesso (**exige as regras v3 no staging**) | O ex-membro tenta ler as metas da casa, a rotina, o item e a carteira; tenta listar as metas; tenta alterar e excluir uma meta da casa; a dona lê | O ex-membro recebe 403 em todas as leituras, na alteração e na exclusão; a lista dele só tem a meta Solo, que ele continua lendo; a dona continua lendo a meta, a rotina e o item |
| S11 | Saída voluntária | O membro entra na carteira 2, cria uma meta e sai; a dona tenta "sair"; o membro tenta sair de novo | Dona: 403 com `owner_cannot_be_removed`. Saída: 200, `goalsDetached: 1`, e a meta passa para a dona com `member_left` e o valor preservado. Segunda saída: 403 com `shared_membership_required`, sem mudança. A carteira 2 fica só com a dona |
| S12 | Limpeza | Apaga os documentos criados (com o usuário dono do dado; se falhar, com o token de admin), os documentos `households/*` (token de admin) e os 4 usuários (cada um apaga a si mesmo) | Todas as exclusões dão HTTP 200; o arquivo local de credenciais é apagado. Se algo falhar, o arquivo fica, para rodar `--cleanup-only` |

## Decisão (S05)

`ensureHouseholdDocument` aceita uma carteira compartilhada em que só a dona é
membro e cria `households/household:<dona>`.

**Decisão da Aline em 2026-12-17 13:44:** manter o comportamento atual. Uma
carteira só com a dona é válida, e não se exige 2 membros. O código não foi
mudado; é o mesmo da origem (`006f8aa0`). O critério do S05 confirma esse
comportamento.

## O que este roteiro não cobre

- O app instalado no celular, que será uma validação de integração separada.
- Cartões e finanças, que não fazem parte do pacote.
- Carga e concorrência real. A concorrência já foi coberta nos testes do
  emulador (`membership-goals.test.js`).
