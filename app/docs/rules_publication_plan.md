# Plano de publicação das regras do Firestore — saturnduospend

Preparado em 2026-12-15. **Nada foi publicado.** Todas as verificações de
produção foram somente leitura (GET na Rules API e `functions:list`).

## Veredito: NÃO PUBLICAR (no-go) só as regras

Publicar `firestore.rules.transitional` hoje quebraria o app instalado nos
celulares e o app atual:

1. O app instalado (código de 006f8aa0) grava **diretamente** transações,
   carteiras, cartões, metas, compras, acertos e produtos. As regras de
   transição só permitem essas escritas pelo backend → essas telas param de
   salvar.
2. **Não há nenhuma Cloud Function publicada** em `saturnduospend`
   (`functions:list`: "No functions found"). O app atual (pasta de trabalho)
   depende de callables (`bootstrapUserAccount`, `listV1Cards`,
   `listV1SavingsGoals`, `listMySettlements`, `acceptPartnerInvite`, …) e o
   app antigo também chama 7 delas (`depositIntoWallet`,
   `transferBetweenWallets`, `correctSettledTransaction`, …), que hoje já
   falham em produção.

Uma publicação segura exige decisões e mudanças de produção além das regras
(seção "Decisões").

## Estado atual em produção (somente leitura)

- Projeto: `saturnduospend` (número 286653865904).
- Release `cloud.firestore`, ruleset
  `projects/saturnduospend/rulesets/71cf27eb-b51d-49eb-9f24-d6271fe4800e`,
  criado 2026-06-29, atualizado **2026-07-30T03:32:55Z**.
- SHA-256 do conteúdo publicado:
  `0ab5eeda3a3cb77d443b9a4ca377b738978854d483a5f9a7848e6148bd992b3f`.
- Conteúdo integral (cópia para reversão):

```
rules_version = '2';

service cloud.firestore {
  match /databases/{database}/documents {

    match /{document=**} {
      allow read, write: if request.auth != null;
    }
  }
}
```

**Risco atual:** qualquer usuário logado lê e escreve qualquer documento de
qualquer outro usuário (comprovado no emulador com esta cópia: um terceiro
lê as transações e sobrescreve a carteira de outra pessoa).

## Candidata

- Arquivo: `firestore.rules.transitional` (763 linhas), SHA-256
  `28cb89877f365062ec17586ddbbb31af6a1c98579af21d762e80258111cee02c`.
- Alvo final: `firestore.rules.proposed`, SHA-256
  `620e783a0e210dfa9f6b9ae172587c3dad31372aa8113aa7921d5648b2ebdcd9`.
- Testes no emulador: 70/70 (proposta + transição), código 0.

## Compatibilidade com o app instalado (emulador)

Operações com o formato do app de 006f8aa0, regras publicadas × transição:

| Operação do app antigo | Publicada | Transição |
|---|---|---|
| Criar transação em `users/{uid}/transactions` | permite | **nega** |
| Criar carteira compartilhada em `wallets` | permite | **nega** |
| Gravar `users/{uid}/wallets/principal` | permite | **nega** |
| Criar cartão em `creditCards` | permite | **nega** |
| Criar meta em `savingsGoals` | permite | **nega** |
| Criar compra em `users/{uid}/purchases` | permite | **nega** |
| Criar acerto em `wallets/{id}/settlements` | permite | **nega** |
| Criar produto em `users/{uid}/products` (formato sintético) | permite | nega¹ |
| Ler o próprio perfil `users/{uid}` | permite | permite |
| Criar tarefa com data local antiga | permite | permite |
| Terceiro lê transações de outra pessoa | **permite** | nega |
| Terceiro sobrescreve a carteira de outra pessoa | **permite** | nega |

¹ A transição permite produtos com o esquema estrito; o formato do teste era
sintético. Precisa de confirmação com o formato real.

Caminhos usados pelo app que as regras de transição negam a qualquer cliente
(na arquitetura nova passam pelo backend):
- sem bloco próprio (negados por padrão): `savingsGoals` e `movements`,
  `wallets/{id}/resetRequests`, `users/{uid}/accountTransfers`,
  `users/{uid}/accountOperations`;
- negados explicitamente: `creditCards` e suas subcoleções (`invoices`,
  `charges`), `financialOperations`, `settlements`, `consumption_events`
  aninhado em `users`;
- escrita de `transactions` (Solo e Nós) e de carteiras: só leitura para o
  cliente.

## Decisões necessárias (recomendação em cada uma)

1. **Fechar a exposição já, sem quebrar o app instalado** — escrever e
   testar uma regra **intermediária** que mantém as escritas diretas que o app
   antigo faz, mas só para o próprio dono ou membro (por exemplo:
   `users/{uid}/**` só para `uid`; carteiras por `ownerId`/`memberIds`;
   cartões por `ownerMemberId`; household por escopo). *Recomendo*: é a forma
   mais rápida de acabar com o acesso cruzado sem depender do backend.
2. **Publicar as Cloud Functions em produção** (mudança de produção fora das
   regras) — pré-requisito para o app atual e para as regras de transição.
   *Recomendo* só depois de uma rodada de homologação num projeto de teste.
3. **Distribuir o app novo** antes das regras de transição; depois ativar a
   versão mínima (`appConfig/minimumVersion`) conforme
   `min_version_gate.md`.
4. **Migração de dados** — documentos `household_*` antigos com
   `scopeId = <uid>` (sem `user:`) e casas sem documento `households/{id}`
   ficam inacessíveis com as regras novas. Precisa de levantamento em produção
   (leitura) e de uma migração no backend.

## Ordem segura proposta

1. (Decisão 1) Regra intermediária de propriedade → testes no emulador →
   publicação com seu ok → monitorar.
2. Projeto de homologação: Functions + regras de transição + app novo.
3. (Decisão 2) Publicar Functions em `saturnduospend`.
4. (Decisão 3) Publicar o app novo nos dois celulares.
5. Publicar `firestore.rules.transitional`; depois de 2–4 semanas sem negações
   inesperadas, `minimumVersion` e `firestore.rules.proposed`.

## Comando de publicação (NÃO executado)

`firebase.json` não seleciona regras (de propósito). A publicação exigiria um
manifesto de release que aponte para o arquivo aprovado — ainda não criado:

```
firebase deploy --only firestore:rules --project saturnduospend --config <manifesto-de-release-aprovado>.json
```
Antes de rodar: conferir o SHA-256 do arquivo com o desta página.

## Reversão

- Console do Firebase → Firestore → Regras → histórico → voltar para o ruleset
  `71cf27eb-b51d-49eb-9f24-d6271fe4800e`; ou republicar o conteúdo acima.

## Checklist depois de publicar (nos dois celulares)

Login; Home; criar e editar transação Solo e Nós; carteira e cartão; meta;
compra com itens; lista de compras (marcar/desmarcar); tarefa (concluir,
reabrir); rotina; convite; acerto. Conferir no logcat/console que não há
`PERMISSION_DENIED`.

## Monitoramento

Cloud Monitoring → métrica de avaliações das regras do Firestore filtrada por
resultado `DENY`, comparando antes e depois. Qualquer aumento → reverter.

## Intermediária — regra de propriedade (preparada em 2026-12-15, NÃO publicada)

Objetivo: fechar já o acesso cruzado entre usuários sem quebrar o app
instalado (código de 006f8aa0) e sem depender de Cloud Functions.

- Arquivo: `firestore.rules.interim` (206 linhas), SHA-256
  `08dedf98bfa611bde785e92c2560d31c8e68474c61b80d72b799cf7a8e232fe1`.
- Testes: `firestore-security-tests/test/interim-rules.test.js`, executados
  junto com as demais suítes por `npm run test:proposed` (emulador, JDK 25
  só no processo). Resultado: **74/74** (I1–I4 incluídos), código 0.

### Cobertura

| Dados | Quem lê | Quem escreve |
|---|---|---|
| `users/{uid}` (perfil) | qualquer usuário logado (exceção C) | o próprio |
| `users/{uid}/**` (transações, carteira principal, compras, produtos, orçamentos…) | o próprio | o próprio |
| `wallets/{id}` | dono ou membro | criar: o dono; alterar: membro (sem trocar o dono); apagar: o dono |
| `wallets/{id}/**` (transações, acertos, orçamentos, categorias, pedidos de reset) | membro | membro |
| `creditCards/{id}` | qualquer usuário logado (exceção A) | o dono; num cartão compartilhado com a casa, também membro da carteira |
| `creditCards/{id}/**` (faturas, lançamentos) | dono ou membro da carteira do cartão compartilhado | idem |
| `savingsGoals/{id}` e `movements` | membros / autor | membros / autor |
| `financialOperations` | o próprio ator | o próprio ator, sem apagar |
| `partnerInvites` | quem convidou e o e-mail convidado | idem, sem trocar as partes |
| `consumers` | membros da carteira; `principal` legado aberto (pendente) | idem |
| `consumption_events` | qualquer usuário logado (exceção B) | escopo do próprio usuário/casa |
| `household_*` | membros do escopo (`user:`, `household:a\|b`, legado) | idem; históricos só acrescentam |
| `households`, `appConfig/minimumVersion`, `catalogProducts` | membros / logados / logados | ninguém (cliente) |
| Demais coleções | ninguém | ninguém |

### Resultados no emulador

- **I1** — fluxos do app instalado do titular: 15 grupos permitidos (transação,
  carteira principal, compras/produtos/preços/orçamentos, carteira
  compartilhada e suas subcoleções, listagem de carteiras, adicionar
  parceiro, cartão com listagem da coleção inteira, faturas e lançamentos,
  metas, diário financeiro em transação, convites, consumidores, eventos de
  consumo, dados da casa Solo/Nós/legado, perfil do parceiro e catálogo).
- **I2** — terceiro logado: 25 tentativas negadas, incluindo o ataque
  reproduzido antes (ler transações e sobrescrever a carteira de outra
  pessoa), entrar na carteira ou meta alheia e escrever na casa do casal.
- **I3** — parceiro da carteira compartilhada: lê e escreve os dados
  compartilhados e o cartão compartilhado; não acessa dados Solo da outra
  pessoa; o convidado vê e recusa o convite enviado ao seu e-mail.
- **I4** — formatos do app atual (UTC, `clientBuild`, reabertura com
  histórico) aceitos.

### Riscos residuais

1. Exceção A: qualquer usuário logado lê os cartões de todos (nome, 4 últimos
   dígitos, limite, uso). Escrita só do dono.
2. Exceção B: eventos de consumo de todos legíveis por qualquer usuário logado.
3. Exceção C: documento de perfil (nome, foto, e-mail) legível por qualquer
   usuário logado; subcoleções fechadas.
4. **Pendente de aprovação**: consumidores legados com `walletId = principal`
   não têm dono gravado; ficaram legíveis e graváveis por qualquer usuário
   logado (é o comportamento de hoje). Alternativa: fechar e aceitar que o
   app instalado deixe de listar esses perfis.
5. Um membro de carteira pode incluir outra pessoa na lista de membros (o app
   instalado faz isso ao convidar). Ninguém de fora consegue se incluir.
6. As regras não validam formato dos documentos (o app instalado depende
   disso); a validação estrita fica para a transição.
7. Entrada de parceiro por convite continua dependendo de uma Cloud Function
   que não está publicada (já não funciona hoje).

### Publicação (NÃO executada)

O `firebase.json` não seleciona regras. Para publicar seria preciso um
manifesto de release, ainda não criado, por exemplo `firebase.interim-release.json`:

```
{ "firestore": { "rules": "firestore.rules.interim" } }
```
```
firebase deploy --only firestore:rules --project saturnduospend --config firebase.interim-release.json
```
Antes: conferir o SHA-256 acima; depois: reverter, se preciso, para o ruleset
`71cf27eb-b51d-49eb-9f24-d6271fe4800e` (conteúdo integral no início deste
documento) pelo histórico de regras do console.

### Checklist depois de publicar (nos dois celulares)

Login e Home; transação Solo e Nós; carteira compartilhada (ver transações do
parceiro); cartão próprio e compartilhado (escolher cartão na nova
transação); fatura; meta compartilhada; compra com itens; lista de compras;
tarefa e rotina Solo e Nós; convite enviado e recebido; perfis de consumo;
ajustes. Em seguida, uma conta de teste sem vínculo não deve ver nada disso.

### Monitoramento

Cloud Monitoring → avaliações das regras do Firestore com resultado `DENY`,
nas primeiras horas e por 7 dias. Aumento ligado a um fluxo do app →
reverter para `71cf27eb` e analisar.

### Veredito da intermediária

**GO técnico** no emulador, condicionado a: (1) sua decisão sobre o item 4
(consumidores `principal`); (2) o checklist nos dois celulares logo após a
publicação, com reversão pronta. A publicação continua dependendo do seu ok.

## Intermediária v3 (preparada em 2026-12-16, NÃO publicada)

Em produção desde 2026-12-16 15:04 UTC: `firestore.rules.interim-v2`
(ruleset d61ce134, SHA-256 7c8c745f…). Candidata: `firestore.rules.interim-v3`
(SHA-256 cbcba1ec23f6700f41097d2a09cdafb66634bd0661bd94ccf919d330f1fcd79f).
Detalhes e resultados: `rules_review/interim_final_review.md`, seção 12.

Correções da v3 sobre a v2:
1. Membro removido da casa perde o acesso aos dados dela (rotinas, tarefas,
   listas, itens e históricos) quando o backend registra a remoção em
   `households/{scopeId}` (status `closed`); quem continua na carteira mantém.
2. Itens de lista podem ser lidos por quem participa do escopo da lista:
   o app instalado busca os itens só por `listId`, e a v2 negava essa consulta
   (os itens das listas não carregam no app instalado com a v2 publicada).

### Limitações conhecidas para a regra definitiva (decisão de 2026-12-16)
- a) Um membro da carteira compartilhada consegue alterar diretamente uma
  transação compartilhada (`wallets/{id}/transactions`); na regra proposta
  isso só passa pelo backend.
- b) Um membro consegue alterar diretamente o orçamento criado pelo outro;
  falta a regra "só o autor altera".
- c) Na v3, a remoção só vale quando passa pelo backend (que fecha
  `households/{scopeId}`). Se o `memberIds` da carteira for alterado direto
  no cliente ou no console, sem esse documento, o ex-membro continua com
  acesso pelo id da casa, como na v2.
