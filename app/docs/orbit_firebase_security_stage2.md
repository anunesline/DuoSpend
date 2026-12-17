# Orbit — Firebase Security Stage 2 evidence

Date: 2026-11-20  
Local-only project: `demo-orbit-security`  
Status: candidate hardening in progress; **not approved for production**.

## 1. Isolated candidate environment

`firebase.security.json` is intentionally separate from `firebase.json`. It loads
`firestore.rules.proposed` on `127.0.0.1:8088` with the Emulator UI disabled.
The test bootstrap refuses to run unless:

- `GCLOUD_PROJECT` is exactly `demo-orbit-security`;
- `FIRESTORE_EMULATOR_HOST` is exactly `127.0.0.1:8088`;
- the isolated config names `firestore.rules.proposed`;
- the candidate and `firestore.rules.test` contents have different SHA-256 hashes.

Candidate reproduction from `app/`, using a process-local JDK:

```powershell
$env:JAVA_HOME='C:\Program Files\Eclipse Adoptium\jdk-25.0.3.9-hotspot'
$env:PATH=(Join-Path $env:JAVA_HOME 'bin') + ';' + $env:PATH
npm.cmd --prefix firestore-security-tests run test:proposed
```

The runner controls the Emulator lifecycle and verifies that the actual Firestore
launch uses the absolute path to `firestore.rules.proposed`. Run the baseline
separately using the command in the Stage 2F supplement below.

No production credential, project, data, deploy, or migration is used.

## 2. Candidate-rule findings and corrections

| Finding | Original exposure | Rule correction | Regression evidence |
|---|---|---|---|
| S2-R01 cross-scope list-item capture | update checked only the destination `scopeId` | require access to the current scope and immutable `scopeId` | `T-G05 list items...` |
| S2-R02 mutable consumption history | client could update any field while keeping scope | allow creation subject to the access rules and limited invalidation of an active event. Only the allowlisted fields may change: `isActive`, `invalidatedAt`, `invalidatedByUserId`, and `invalidationReason`. Additional changes such as `productId` are denied. | `CON creation and limited invalidation...`, `CON invalidation rejects fields outside the allowlist...` |
| S2-R03 draft catalog disclosure | any authenticated user could read any product | require `reviewStatus == published` | `T-Q13 catalog reads...` |
| S2-R04 draft variant disclosure | variant reads ignored parent publication | require published parent product | `T-Q13 catalog variants...` |
| S2-R05 candidate deletion | owner could delete moderation candidates | direct delete denied | `catalog candidates...` |

The first candidate run reproduced all five defects (11 pass, 5 fail). After
the focused rule changes, the same suite passed 16/16. These changes do not
resolve any of the ten pending product decisions.

## 3. Test matrix status

Implemented and executed against candidate rules:

- environment identity and candidate-rules guard;
- `T-G01`, `T-G02`, `T-G03`, `T-G04`, `T-G05`, `T-G06`, `T-G07`, and a
  personal-scope case of `T-G10`;
- backend-only direct client denials from `T-F02`;
- focused `T-Q12` and `T-Q13` positive and negative cases;
- household membership, removal, personal scope, protected profile fields,
  append-only events, catalog privacy, and administrative collection denial.

Not yet fully implemented or blocked:

- `T-G08` and `T-G09` for every real query shape;
- complete modern/legacy equivalence for `T-G10`;
- positive Function execution for all backend-only operations (`T-F01`);
- `T-Q01` through `T-Q11` and `T-Q14` through `T-Q17` as complete contract
  families;
- operations whose mutation semantics depend on the ten product decisions.

Passing 16 tests is evidence only for the listed cases, not for the complete
34-specification contract.

## 4. Cloud Functions authorization audit

All 28 exported callables enter the common `call(context, work)` wrapper. The
wrapper rejects a missing authenticated callable context and bearer token; each
service or inline implementation then verifies the ID token. Firestore Rules do
not protect these Admin SDK operations.

| Callable | Authorization implementation | Named automated coverage found |
|---|---|---|
| `acceptPartnerInvite` | verified token; recipient/invite domain checks | yes |
| `ensureHouseholdDocument` | verified token; current shared-wallet member | no |
| `leaveSharedWallet` | membership service | service tests only; no callable-named E2E |
| `removeSharedMember` | membership service; owner/member checks | service tests only |
| `setHouseholdSharing` | card-access service; card owner | yes |
| `settleFinancialObligation` | verified token; transaction and source access | no named test |
| `createFinancialTransactions` | verified token; wallet/domain validation | no named test |
| `settleRecurringOccurrence` | verified token; wallet/domain validation | no named test |
| `transferBetweenWallets` | verified token; wallet/domain validation | no named test |
| `confirmSettlementReceipt` | verified token; settlement actor/state | no named test |
| `payCreditCardInvoice` | invoice-ledger service; card owner | yes |
| `reopenCreditCardInvoice` | invoice-ledger service; card owner | yes |
| `amendReopenedCreditCardPurchase` | invoice-ledger service; card owner | yes |
| `closeCreditCardInvoice` | invoice-ledger service; card owner | yes |
| `getCreditCardInvoiceHistory` | invoice-ledger service; card access | yes |
| `getCreditCardCreditHistory` | invoice-ledger service; card access | yes |
| `payCardCreditRecovery` | invoice-ledger service; card owner | yes |
| `reverseCardCreditApplication` | invoice-ledger service; card owner | yes |
| `initializeCreditCardInvoice` | verified token; card owner | no named test |
| `amendSettledTransaction` | verified token; wallet/source authorization | yes |
| `reconcileSettlementAmendment` | verified token; wallet/revision checks | yes |
| `correctSettledTransaction` | verified token; wallet/source authorization | no named test |
| `reverseSettledTransaction` | verified token; wallet/source authorization | yes |
| `registerCreditCardPurchase` | verified token; card access projection | yes |
| `registerBalanceCardPurchase` | verified token; card access projection | yes |
| `defineCardPurchaseResponsibilities` | verified token; card owner | yes |
| `depositIntoWallet` | verified token; individual wallet ownership; operation ID | no |
| `moveSavingsGoalMoney` | verified token; goal membership/creator and wallet owner | no |

Static review is not equivalent to callable Emulator coverage. The uncovered
rows remain security-validation gaps. `functions/index.js` was already modified
before Stage 2 and is protected by the mission, so no backend correction was
made in this stage.

## 5. Query and index audit

There is no release `firestore.indexes.json` in the audited repository and the
isolated config does not load one. A separate, unreferenced candidate index
file is described in the A02 section below. Index availability remains
unverified until the real authorized queries run in an approved Firestore
homologation project.

| Query formats | Candidate status after this stage |
|---|---|
| Q-01, Q-02 | partial; wallet reads exist, exact query predicates still untested |
| Q-03a, Q-03b | blocked by candidate deny on invites |
| Q-04 | blocked by candidate deny on cards |
| Q-05 | blocked by required technical design; no replacement invented |
| Q-06 | blocked by missing savings-goal rule and `GOAL-01` |
| Q-07a, Q-07b, Q-07c, Q-07d-SOLO, Q-07d-NÓS | blocked by purchase deny and `PUR-01` |
| Q-08a, Q-08b | blocked by transaction deny and `TX-01`/`TX-02` |
| Q-09 | blocked by settlement deny and `SET-01` |
| Q-10a | partial; scope isolation tested, mutation allowlists await `ROUT-01` |
| Q-10b | compatible; append-only mutation denial tested |
| Q-11 | incompatible query: `listId` alone does not prove authorized scope |
| Q-12a | compatible after append-only correction; focused tests pass |
| Q-12b | incompatible query: `productId` alone does not prove scope |
| Q-13a, Q-13b | corrected and focused positive/negative tests pass |
| Q-14, Q-15 | Admin SDK paths; Rules apply only to direct-client denial |
| Q-16 | blocked by reset subcollection deny and `RESET-01` |
| Q-17 | partial; Worker query still lacks `type == shared` proof |

The 26 formats are retained individually: Q-01, Q-02, Q-03a, Q-03b, Q-04,
Q-05, Q-06, Q-07a, Q-07b, Q-07c, Q-07d-SOLO, Q-07d-NÓS, Q-08a, Q-08b,
Q-09, Q-10a, Q-10b, Q-11, Q-12a, Q-12b, Q-13a, Q-13b, Q-14, Q-15, Q-16,
and Q-17.

## 6. App Check

No `enforceAppCheck` or application App Check initialization was found in the
audited Functions or Flutter sources. No remote enforcement was enabled.
Recommended future rollout: telemetry/observation, consumer inventory, debug
token procedure for local environments, validation in a non-production Firebase
project, then callable-by-callable enforcement. App Check is additive and does
not replace authentication or authorization.

## 7. Pending Product Owner decisions

No answer was assumed for: `BUD-01`, `TX-01`, `TX-02`, `SET-01`, `CARD-01`,
`GOAL-01`, `PUR-01`, `PROFILE-01`, `ROUT-01`, and `RESET-01`.

## 8. Release assessment

The isolated foundation and five independent hardening fixes are validated.
Stage 2 is **not complete** and the Orbit Firebase policy is **not ready for
production** because most real client query shapes and individual callable
authorization paths do not yet have candidate-rule/Functions Emulator evidence,
several operations are intentionally denied pending product decisions, and
required index definitions have not been proven.
# Complemento da Etapa 2F

O runner candidato recusa a porta ocupada e exige um único registro estruturado de lançamento do Firestore. Confere os argumentos efetivos de regras, projeto, host e porta e compara o conteúdo da candidata antes e depois da execução. O contrato de log depende da versão local do Firebase CLI e falha se a evidência estiver ausente.

A matriz cobre a listagem de variantes publicadas e a busca por código de barras com filtro de publicação e limite de dois, conforme o Flutter. Também cobre pai draft, listagem sem filtro e acesso anônimo. A matriz de itens verifica mudança isolada de `id` e a de consumo mantém os casos de invalidação legítima e rejeição de campos protegidos.

Execute os comandos a partir de `app`, com JDK 25 no processo:

```powershell
npm.cmd --prefix firestore-security-tests run test:proposed
node firestore-security-tests/node_modules/firebase-tools/lib/bin/firebase.js emulators:exec --only firestore --config firebase.baseline.json --project demo-orbit-security "npm.cmd --prefix firestore-security-tests test"
```

A candidata usa `firebase.security.json`, `firestore.rules.proposed` e `127.0.0.1:8088`. O baseline usa `firebase.json`, `firestore.rules.test` e a porta 8080. Ambos usam o projeto `demo-orbit-security`. Mutation testing permanece sem evidência conclusiva.

Resultados do fechamento em 1º de dezembro de 2026: candidata 24/24 e baseline 15/15, ambos com código de saída 0. O runner confirmou o caminho absoluto das regras candidatas nos argumentos do Firestore. Com um listener temporário em 8088, recusou iniciar e retornou código 1. O CLI tentou consultar seu endpoint público de metadados durante a execução candidata, mas a consulta expirou e os testes locais prosseguiram.

### A02: seleção de configuração e bloqueio de publicação

`firebase.json` mantém apenas os metadados do FlutterFire. Não seleciona
regras, índices nem Functions para publicação. Para testes locais, a partir de
`app/`, use `--config firebase.baseline.json --project demo-orbit-security`
nos comandos do baseline e de integração. A suíte candidata continua usando
o runner próprio e `firebase.security.json`. Os dois manifests de teste
rejeitam publicação via hook `predeploy`; não use esses manifests como release.

Não há manifesto de release autorizado. Antes de criá-lo, valide a política
com os consumidores reais do aplicativo e com a matriz de autorização. Exija
projeto explicitamente autorizado e valide o caminho e SHA-256 do mesmo
arquivo de regras testado e aprovado antes de chamar a CLI. Restrinja
credenciais de publicação ao pipeline autorizado: hooks locais não protegem
contra outros manifests, console ou APIs. A configuração do runtime Android
não mudou; não use a inicialização normal do app para testar contra o demo.

#### Gate de encerramento A02

- Bootstrap: o backend cria perfil e carteira Solo na mesma transação. A
  candidata autoriza apenas o `get` da `users/{uid}/wallets/principal` pelo
  próprio UID; lista, escritas e demais carteiras aninhadas continuam negadas.
- Memória no primeiro acesso: `ProductBootstrap` pode ler
  `users/{uid}/products` pelo próprio UID, inclusive quando a coleção está
  vazia. A política candidata também permite escrita limitada de produtos e
  observações em `priceHistory` do próprio UID, com esquema e identidade
  imutável; leitura global, exclusão e `collectionGroup` seguem negadas.
- Acertos: a listagem é restrita a participantes atuais e as transições passam
  pelo backend. A confirmação rejeita uma revisão de declaração obsoleta;
  recuperação pontual continua separada da escrita.
- Transações e comprovantes: leituras pelo caminho pessoal do próprio UID ou
  pela subcoleção de uma carteira Nós com associação atual. A descoberta de
  carteiras compartilhadas para comprovantes exige `type == shared` e o UID
  em `memberIds`. Escritas diretas e consultas globais continuam negadas.
  Consultas compostas precisam de verificação operacional de índices além
  da autorização demonstrada no Emulator.
- Orçamentos: consultas por coleção do próprio usuário ou de carteira Nós
  com associação atual. No Solo, mutações requerem autoria, carteira
  individual própria, esquema limitado e ausência de reset ativo.
  Em Nós, membros atuais podem criar em nome próprio; somente o autor ainda
  associado pode editar, alterar estado ou excluir (BUD-01). A titularidade
  da carteira não permite administrar orçamento de outro membro.
- Perfis de consumo novos da `principal` usam `users/{uid}/consumers`, com
  IDs distintos dos legados e sem leitura ou migração dos documentos globais
  de titularidade inconclusiva. Nenhuma referência histórica é reatribuída.
- Release continua bloqueado enquanto os consumidores da V1 não tiverem
  validação integrada com a candidata. O contrato de acesso delimita
  o que exige decisão de produto; o gate não autoriza regras permissivas
  provisórias para contornar essas lacunas.
- Validar o aplicativo V1 completo em ambiente isolado, registrar a
  compatibilidade por fluxo e testar o arquivo exato a promover. Não criar
  manifesto de release com base apenas no smoke do bootstrap ou em testes
  das callables.

O smoke Android `integration_test/a02_candidate_android_test.dart` usa
`--dart-define=ORBIT_EMULATOR_ONLY=true` para retirar o inicializador
nativo padrão do APK debug de teste e desativar a inicialização automática do
Messaging. Não executar esse smoke no entrypoint normal. Antes de instalar,
conferir que o manifesto **dentro do APK** não contém `FirebaseInitProvider`. No
`demo-orbit-security` local, `functions/test/a02-android-fixture.js` carrega
explicitamente as regras candidatas no Firestore da sessão e registra o hash.
O smoke inicializa explicitamente o app Firebase padrão com opções do demo
(o plugin Firestore requer um app padrão). No AVD Galaxy, passou a validação
de primeiro acesso, perfis privados Solo, leituras de transações e comprovantes
Solo/Nós, mutação de orçamento pelo autor e negação após remoção real de um
membro pela callable. A rodada ampliada também passou no mesmo AVD: descoberta
de cartão próprio e compartilhado, fatura restrita ao titular, criação e aceite
de convite e ciclo de declaração, cancelamento, confirmação e replay de acerto.
Após a remoção, o membro perdeu o acesso ao cartão e ao acerto. O cenário
terminou com código 0 e usou `firestore.rules.proposed` com SHA-256
`f1710526957689d59d53ed18bfda98ac488d38b867c6dc1081a199a00dcc8a70`.
As callables Android foram exercitadas via HTTP local de teste. O smoke não
substitui a regressão de navegação e funcionalidades da V1 completa.

Na rodada de navegação real no Galaxy virtual, o mesmo arquivo candidato
foi carregado no `demo-orbit-security`. O primeiro lançamento parou no
pré-check de Auth, sem fallback. A repetição do mesmo APK conseguiu abrir
a Home e chegar ao detalhe da carteira Solo `principal`, mas a aba
Transações não mostrou o lançamento sintético. O log Android confirmou
`PERMISSION_DENIED` na consulta `savingsGoals` com `memberIds array-contains`
do titular. Ela faz parte da carga conjunta do detalhe da carteira: um erro
na leitura de metas invalida o resultado da carga, mesmo quando a leitura de
transações já funciona. O log também registrou uma negação em `priceHistory`
na Home, sem comprovar o impacto nos fluxos de edição de produtos. A rodada
não validou a navegação posterior de Nós ou Finanças e não libera o release.
Nenhuma regra foi alterada para essa validação.

O bloqueio de leitura identificado acima foi tratado pela callable
`listV1SavingsGoals`. Ela pagina por carteira e revalida a autorização em
cada página, na mesma transação somente leitura. Em Solo, inclusive para
`principal`, exige titularidade da carteira, autoria e vínculo com a meta.
Para a `principal` legada sem tipo e titular, a carteira precisa existir sob
o UID autenticado, conforme o movimento de meta já implementado.
Em Nós, exige vínculo com a meta e associação atual à carteira. A resposta
tem somente os campos do modelo usados pelo aplicativo. O detalhe da carteira
carrega o contador de metas separadamente; em caso de falha, informa que as
metas estão indisponíveis e continua exibindo as transações que carregaram.
A mudança não concede acesso direto à coleção nem altera criação, edição,
movimentos, histórico de metas ou `priceHistory`. A validação da consulta
no Emulator não comprova a disponibilidade de índices no ambiente de release.

GOAL-01 (rodada posterior): criação, edição cadastral, arquivamento e
compartilhamento Solo → Nós passaram a usar callables específicas. A leitura
pontual da meta e de `movements` também passa pelo backend; a listagem
`listV1SavingsGoals` permanece. O backend valida o UID, a carteira persistida,
a associação atual, a autoria para mutações cadastrais e o marcador de reset
na transação de escrita. `shareSavingsGoal` altera apenas `walletId`,
`memberIds` e `updatedAt`; não reescreve `savedAmount`, autoria ou movimentos.
`moveSavingsGoalMoney` passou a revalidar a carteira de escopo da meta antes
do replay ou do lançamento. As regras candidatas continuam negando leitura e
escrita direta de `savingsGoals` e do histórico. Testes no Emulator local não
equivalem a deploy, homologação dos índices ou validação Android da nova UX.

A repetição posterior do smoke Android no AVD Galaxy concluiu com código 0
usando `demo-orbit-security`, Auth/Firestore/Functions locais e o mesmo hash
de `firestore.rules.proposed` acima. O APK de teste passou por Home, detalhe
Solo `principal`, detalhe Nós, aba Transações de cada carteira e Finanças →
Contas. O teste verificou uma meta em cada escopo pelo endpoint real
`listV1SavingsGoals`, a renderização do contador após rolagem, e emitiu
`A02_ANDROID_NAVIGATION_VALIDATED home=true solo=true shared=true finances=true`.
No APK sintético, os repositórios de cartões e metas recebem transporte HTTP
local injetado: o Firebase App ID fictício não permite a inicialização do
transporte nativo de Functions. O runtime normal mantém as dependências
padrão. O resultado anterior de navegação incompleta permanece acima como
registro da investigação, não como estado atual. Este smoke ainda não cobre
todas as telas e operações da V1 nem valida índices do projeto de release.

Inspeção posterior do fluxo de memória de preços encontrou leitura direta de
`users/{uid}/products/{productId}/priceHistory` pelo repositório Flutter,
negada até ao titular pela candidata anterior. A política candidata agora
permite leitura apenas sob o UID próprio, criação e atualização de produtos e
observações privadas com esquema estrito, identidade imutável e bloqueio
durante reset pessoal. Exclusões e consultas `collectionGroup` continuam
negadas. Esta memória de consumo não é lançamento financeiro; a compra e os
efeitos do ledger permanecem sob autoridade do backend. A busca ativa de
`users/{uid}/merchant_memory` ganhou somente leitura do próprio UID; seu
escritor não possui consumidor ativo e segue bloqueado. A suíte candidata
passou 44/44, código 0, com `demo-orbit-security`, `127.0.0.1:8088` e o caminho
absoluto de `firestore.rules.proposed` verificado pelo runner. A primeira
tentativa desta rodada não iniciou por herdar Java 8; as execuções válidas
usaram JDK 25 somente no processo. Ainda faltam validação integrada dos demais
consumidores da V1 e verificação operacional dos índices antes de encerrar A02.

O smoke Android sintético foi ampliado para usar os repositórios Flutter reais de
produto, observação de preço e memória de comerciante. O titular conseguiu
persistir e reler produto e observação; o usuário externo recebeu
`permission-denied` ao tentar ler esses documentos e a memória de comerciante
do titular. A primeira execução ampliada revelou uma notificação assíncrona do
`OrbitIntelligenceController` após seu descarte ao trocar de tela. A proteção
do ciclo de vida e o teste de regressão focalizado passaram 36/36. Após a
correção, o APK foi reconstruído e o smoke Android completo terminou com
`A02_ANDROID_NAVIGATION_VALIDATED` e `A02_ANDROID_VALIDATED`, código de saída 0,
no projeto `demo-orbit-security`. O fixture carregou explicitamente a regra
candidata, SHA-256 `e378bad1d2a0ba680bfcb0c3913ac63b4615b56c1ba9c75cbe3873e570261d11`;
o manifesto do APK foi verificado sem `FirebaseInitProvider` antes da instalação.
Essa evidência não substitui a cobertura integral da V1 nem comprova índices
operacionais no projeto de release.

O smoke Android foi ampliado novamente para exercitar os repositórios reais de
tarefas, rotinas, listas e itens. O titular criou dados Solo e Nós após
`ensureHouseholdDocument`; o membro ativo leu somente o escopo compartilhado;
o usuário externo e o membro removido receberam `permission-denied` nas
consultas correspondentes. O APK foi reconstruído, a análise estática do teste
não encontrou problemas e a execução integrada terminou com
`A02_ANDROID_VALIDATED ... routines=true lists=true removed_member_denied=true`,
código 0, no `demo-orbit-security` com a mesma regra candidata. A regressão
Flutter focalizada de tarefas, rotinas e listas passou 24/24, código 0.
Esta ampliação não certifica todas as telas da V1 nem a disponibilidade de
índices no projeto de release.

Uma ampliação adicional do smoke Android para categorias personalizadas e
eventos de consumo detectou uma incompatibilidade real: `record()` fazia
`transaction.get` de um evento inexistente antes da criação, mas a regra
candidata só consegue autorizar a leitura de um evento com `scopeId` persistido.
A leitura negada abortava a criação. O repositório agora tenta a criação sob a
regra existente, sem abrir `get` de IDs ausentes; para replay, confere os campos
originais de um documento autorizado e rejeita payload divergente. Campos de
invalidação não são revertidos por replay. O teste Flutter focalizado passou
16/16, a análise dos arquivos alterados não encontrou problemas, e o APK
reconstruído passou o smoke Android completo com
`A02_ANDROID_VALIDATED ... categories=true consumption=true removed_member_denied=true`,
código 0, no projeto `demo-orbit-security`. A regra candidata não foi
enfraquecida e nenhum documento financeiro foi modificado para esse ajuste.
Uma revisão adicional normalizou a comparação de replay pela leitura do
modelo, para aceitar campos opcionais ausentes em documentos legados sem
reescrevê-los. O teste específico de legado passou; o conjunto Flutter focal
de consumo passou 17/17. A suíte candidata recebeu um caso explícito que
exige `get` negado antes da criação, criação autorizada e `get` autorizado
depois; sua execução isolada terminou com código 0 e confirmou novamente
`demo-orbit-security`, `127.0.0.1:8088` e a regra candidata absoluta.

A regressão Flutter global da versão ampliada encontrou inicialmente cinco
falhas de fixtures: dois testes de criação de cartão chamavam Functions sem
injeção, o handoff de compra consultava o fake de cartão sem titular, e dois
testes de confirmação compartilhada chamavam a callable sem fake. As fixtures
foram alinhadas aos endpoints já existentes; o teste de replay compara agora
o horário persistido pelo backend, não um horário local provisório. Após as
correções, os três arquivos focais passaram 15/15 e a suíte Flutter global
terminou com 789 aprovados, 4 ignorados, nenhuma falha, código 0. A análise
estática global terminou com código 0 usando `--no-fatal-infos
--no-fatal-warnings`, registrando 189 avisos/informações não fatais.

Não existe `firestore.indexes.json` no diretório `app/`. Consultas reais como
`wallets` com `type == shared` e `memberIds array-contains`, `partnerInvites`
com igualdade e `orderBy('createdAt')`, e `purchases` Solo com `walletId` e
`orderBy('purchaseDate')` exigem revisão explícita dos índices antes de
qualquer release. O [Emulator Firestore](https://firebase.google.com/docs/emulator-suite/connect_firestore)
executa consultas válidas sem controlar índices compostos; portanto, os testes
locais comprovam autorização e comportamento, mas não disponibilidade desses
índices em um projeto real. Nenhum índice foi publicado.

A verificação estática posterior produziu `firestore.indexes.candidate.json`,
agora referenciado somente por `firebase.security.json`, o manifesto local da
política candidata. `firebase.json` e `firebase.baseline.json` não o referenciam.
O hook desse manifesto continua bloqueando deploy. As seis definições são rastreáveis
às consultas atuais:

| Coleção | Campos candidatos | Consumidor real |
|---|---|---|
| `wallets` | `type`, `memberIds CONTAINS` | `WalletRepository.getWallets`, `FirebasePurchaseRepository` e Notification Worker |
| `partnerInvites` | `inviterUserId`, `createdAt DESC` | `PartnerInviteRepository.getSentInvites` |
| `purchases` | `walletId`, `purchaseDate DESC` | `FirebasePurchaseRepository.getPurchasesByWallet/getPurchasesByDateRange` Solo |
| `purchases` | `merchantId`, `purchaseDate DESC` | `FirebasePurchaseRepository.getPurchasesByMerchant` Solo |
| `savingsGoals` | `walletId`, `memberIds CONTAINS` | `listV1SavingsGoals` Nós |
| `savingsGoals` | `walletId`, `createdByUserId`, `memberIds CONTAINS` | `listV1SavingsGoals` Solo |

O JSON foi analisado localmente e as seis assinaturas são únicas. Índices
automáticos para consultas simples ou com apenas igualdades não foram
duplicados neste artefato. A suficiência e a ordem exata das definições ainda
precisam ser comprovadas num projeto Firestore de homologação autorizado;
o Emulator não realiza essa prova. O arquivo candidato não é uma configuração
de release e não foi implantado. A integração local valida a resolução do
caminho e a sintaxe, não a disponibilidade operacional em homologação.
Em 10 de dezembro de 2026, o JSON foi analisado localmente, os seis índices
foram resolvidos pelo manifesto candidato e o hook de bloqueio retornou 78.
A suíte candidata executou com JDK 25 no processo, projeto
`demo-orbit-security`, host `127.0.0.1:8088` e regras
`firestore.rules.proposed`, terminando com código 0. A primeira tentativa
herdou Java 8 e terminou antes dos testes; não foi contada como validação.

## Etapa 2G: Q-17 e fronteira de transferência

Em Q-17, as duas formas de listagem falhavam na avaliação da regra candidata
porque a autorização tentava resolver a carteira via `get/exists` com o ID da
consulta. A regra de listagem agora usa os campos do próprio recurso e preserva
os predicados de titularidade ou associação. A leitura direta por ID continua
usando a regra anterior. O Worker consulta `type == shared` e
`memberIds ARRAY_CONTAINS sender`, e ainda valida os participantes e o escopo
canônico antes de reservar ou emitir um lembrete.

A suíte candidata passou 28/28 com o runner documentado acima. Ela verificou
consultas Solo e Nós e o REST de Firestore do próprio Worker, com autenticação
sintética do Emulator e provedor push simulado. A suíte local do Worker passou
28/28 com `node --test`. Não houve validação de entrega em dispositivos.

Para Q-11 e Q-12b, as consultas usam duas igualdades. Em Q-17, a documentação
do Firestore recomenda avaliar um índice composto para desempenho da combinação
de igualdade e associação por array. O sucesso no Emulator comprova consulta e
autorização locais. Índices e latência em um ambiente publicado seguem sem
validação operacional. Nenhum índice foi criado.

Em `transferBetweenWallets`, a compatibilidade com metadata ausente é restrita a
`users/{uid}/wallets/principal`. Em `wallets/{id}`, origem e destino precisam
comprovar titularidade e tipo individual. O teste
`wallet-transfer-security.e2e.test.js` cobre a fronteira do callable com Auth,
Firestore e Functions locais, além do replay concorrente e do conflito de payload.
O mesmo arquivo verifica que `correctSettledTransaction` rejeita a chamada legada
autenticada sem alterar saldo, transação ou histórico.

Para reproduzir a validação focalizada a partir de `app`, com JDK 25:

```powershell
$env:FUNCTIONS_DISCOVERY_TIMEOUT='60'
node firestore-security-tests/node_modules/firebase-tools/lib/bin/firebase.js emulators:exec --only auth,firestore,functions --config firebase.baseline.json --project demo-orbit-security "node --test functions/test/wallet-transfer-security.e2e.test.js"
```

O baseline de regras passou 15/15 e a suíte de serviços Node passou 32/32
com Firestore Emulator. A regressão Flutter focalizada passou 80/80.
Os dois cenários novos de callable passaram 2/2 e a regressão E2E existente
(`npm.cmd --prefix functions run test:e2e`) passou 48/48 no mesmo projeto demo.
A primeira execução de
transferência falhou na descoberta das Functions antes de chegar ao handler.
O limite maior de descoberta, restrito ao processo local, permitiu a validação.

Para Q-05, o desenho deve partir das cobranças do cartão após validar titular ou
autorização ativa. Os retornos precisam separar compras gerais, compras de uma
fatura e a verificação de existência antes da exclusão. Antes da implementação,
é necessário confirmar o vínculo persistido com a transação e o conjunto de
campos que cada consumidor precisa receber. A decisão CARD-01 continua separada.

Os registros atuais de cobrança de crédito e de saldo persistem
`transactionId`, mas não persistem o caminho da transação na própria cobrança.
Para novos registros, a proposta é persistir no backend um localizador imutável
na mesma transação da compra. Uma leitura autorizada pode paginar cobranças
do cartão ou filtrar por `invoiceId`, resolver somente locadores verificados
e devolver os campos necessários para cada tela. Para a exclusão, o backend
deve decidir pela existência de histórico e tratar vínculo legado ambíguo
como impedimento à exclusão. A estratégia de compatibilidade do legado precisa
ser validada antes de substituir as três leituras atuais.

Não foi encontrada inicialização de App Check no Flutter nem enforcement
nos handlers inspecionados. O estado remoto ficou fora da verificação.
Antes de propor enforcement, validar registro de plataformas e builds de QA,
observar métricas de tokens válidos e testar separadamente o Worker REST e
as versões de cliente suportadas em ambiente não produtivo.

### Continuidade: callables e resolução de histórico Q-05

Os testes individuais de depósito, movimento de meta e inicialização de fatura
verificam autorização, recurso inexistente, rejeições sem escrita e concorrência
no endpoint real. A chave de replay da meta agora também exige que o autor do
movimento persistido seja o ator autenticado. Dois membros podem ter carteiras
privadas chamadas `principal`; o nome da carteira sozinho não prova que o
movimento anterior pertence ao ator. A precisão monetária de metas continua
uma pendência separada.

Para Q-05, a cobrança e a operação de compra podem fornecer `transactionId`,
cartão e, em registros recentes, ator e pagador. Esses dados não identificam
sozinhos a carteira histórica. A carteira compartilhada atual do cartão não
prova onde uma compra anterior foi registrada. Um índice sobre
`paymentSourceId` também não prova essa relação.

1. Para compras novas, gravar o localizador derivado pelo backend no mesmo
   commit da compra, preferencialmente em uma operação financeira privada.
2. Para legados, usar apenas caminhos sustentados por evidência persistida,
   como uma operação com localizador confiável. Antes de resolver cada caminho,
   validar acesso atual ao cartão e ao escopo autorizado para aquela leitura.
   Conferir identidade da transação, cartão, cobrança e fatura quando aplicável.
   Não escolher o primeiro resultado em caso de colisão de IDs.
3. Classificar vínculos como comprovados, ausentes ou ambíguos. Retornar
   detalhes somente dos comprovados. Para excluir cartão, qualquer evidência
   de histórico ou vínculo inconclusivo deve bloquear a operação. A decisão
   final deve ocorrer no backend na mesma fronteira que controla a exclusão.
4. Validar em dados sintéticos um inventário sem escrita com contagens e
   casos ambíguos. Uma futura migração deve ser idempotente, adicionar apenas
   locadores comprovados e preservar os documentos e pagamentos históricos.
   Não usar a associação atual para reconstruir links antigos.

Q-05 permanece sem implementação de leitura ou migração até comprovar a
proveniência dos legados e fechar o retorno autorizado de cada consumidor.
CARD-01 trata de metadados e não define a resolução desses vínculos.

Para App Check, iniciar em projeto não produtivo com as plataformas Flutter
registradas, debug separado do release e emissão de tokens sem enforcement.
Medir tokens ausentes, inválidos e válidos por callable e validar clientes
antigos. O Worker usa Firestore REST: a emissão, encaminhamento e validação
dos tokens desse caminho precisam de teste próprio antes de proteger
Firestore. Manter a autorização de usuário independente do App Check e exigir
um plano de reversão antes da ativação futura.

Validação da continuidade no projeto `demo-orbit-security`: as dez callables
receberam testes individuais, executados com Auth, Firestore e Functions
Emulator. Depósito, meta e fatura inicial passaram 3/3. Criação de household,
saída, remoção e confirmação de acerto passaram 4/4. Liquidação, recorrência e
criação em lote passaram 3/3 na última execução. A primeira execução das duas
liquidações falhou com 403; as fixtures passaram a incluir o meio de pagamento
persistido e a última execução também cobriu carteiras globais sem vínculo
comprovado. A regressão existente de Functions passou 48/48.

A confirmação de acerto resolve a carteira privada `principal` pelo membro
registrado para cada lado e compara os caminhos efetivos. A liquidação e a
criação em lote exigem titularidade e tipo em fontes financeiras globais. A
liquidação, a recorrência e o lote só toleram ausência de titular para
`principal` quando a referência está no caminho privado do ator. O replay do
lote também exige a transação persistida no escopo e valida o localizador da
operação quando presente.

A evidência individual não inclui injeção de falha entre a atualização de
membership e a reconciliação posterior de acesso a cartões. Também não resolve
precisão monetária das metas nem inventa uma política de autoria/pagador para
campos recebidos na criação em lote. Q-11, Q-12b e Q-17 não foram alteradas nesta
continuidade.

### Autoria em lotes, precisão de metas e localizadores de compras

O lote financeiro imediato já exige fonte pessoal pertencente ao ator. O
backend grava o ator como autor e pagador efetivo e rejeita declarações
divergentes. O escopo do lançamento continua vinculado à carteira autorizada.
No Emulator, passaram os casos de autor e pagador divergentes, escopo incorreto,
lote misto sem escrita parcial e replay concorrente.

Novos movimentos de meta passam pelo conversor de centavos do ledger para
rejeitar frações de centavo e valores fora do intervalo seguro, sem arredondar
histórico legado. Os testes incluem zero, negativo, saldo insuficiente,
contribuição válida e replay. A representação persistida existente permanece
compatível. GOAL-01 continua aberto e não foi usado para decidir compartilhamento.

Operações financeiras privadas de novas compras de crédito e saldo registram
`transactionPath` derivado pelo backend no mesmo commit da compra. O replay
preserva o evento anterior. Isso prepara uma prova para novos registros, sem
expor caminhos via cobrança e sem reconstruir históricos. Q-05 continua
pendente para leitura, vínculos legados ambíguos e verificação de exclusão.

Não alterar regras candidatas ou baseline para tratar projeções antigas.
No baseline, a projeção auxiliar de um usuário pode permanecer legível
durante uma falha de reconciliação. Os documentos de cartão e seu histórico
devem continuar dependendo da associação atual. Não usar a projeção como
prova isolada de acesso em Q-05.

A regressão focalizada de compras passou 6/6. Com falha injetada na
reconciliação após o commit de membership, a projeção ficou ativa no banco,
mas leituras REST do cartão e da cobrança foram negadas ao ex-membro. O titular
continuou lendo o histórico. O retry pelo titular reconciliou a projeção sem
reescrever a cobrança. Essa verificação usou as regras baseline locais.

Os testes comprovaram locadores nos caminhos privado e compartilhado para
compras de crédito e de saldo. A gravação rejeita carteiras globais sem
titularidade ou associação comprovada e mantém o locador no replay.

### Q-05: leitura comprovada e limites de exclusão

As listagens do cartão e da fatura usam `getCardPurchaseHistory`. O backend
lê cobranças do cartão e usa apenas operações privadas de compra como fonte
dos locadores. O filtro de fatura preserva acesso apenas ao titular. Um membro
autorizado precisa ter projeção válida e pertencer ao Nós atual do cartão.
O escopo da transação também é conferido. O seletor de escopo do cliente apenas
restringe resultados. As callables anteriores de histórico de fatura e crédito
também verificam a associação atual, e a resposta de fatura omite o localizador
privado das operações.

| Vínculo | Evidência | Resultado |
|---|---|---|
| Comprovado | Operação privada aplicada, locador canônico, cobrança e transação coerentes, escopo autorizado | Retorna a transação |
| Ausente | Sem operação determinística ou sem locador na operação existente | Preserva a cobrança e sinaliza vínculo não resolvido |
| Ambíguo | Operações concorrentes para a mesma identidade, caminho inválido ou documentos divergentes | Preserva os documentos e sinaliza vínculo não resolvido |
| Indisponível | Caminho comprovável fora do escopo corrente do ator | Omite a transação |

O teste sintético inclui coincidência de ID em caminho alheio, vínculo
inconsistente, compra comprovada, titular, externo e membro removido com
projeção antiga. Nenhuma migração ou reescrita histórica foi executada. A
reconstrução exigirá evidência independente para cada locador legado.

Inventário de exclusão ainda aberto: `CreditCardRepository.deleteCard`
mantém o guard legado sem operação atômica de exclusão no backend.
`TransactionMaintenanceService` rejeita a exclusão direta de compras de
cartão e de transações regulares efetivadas, mas permite exclusão de pendências.
`FirebasePurchaseRepository.deletePurchase` ainda emite exclusão direta
da compra. As regras candidatas negam as escritas diretas nesses caminhos.
Não há prova de ausência de histórico suficiente para habilitar uma nova
exclusão. Nenhuma permissão de escrita foi acrescentada.

Depois de uma falha de reconciliação, o retry pelo titular pode reconstruir
a projeção. Não existe nesta entrega novo retry automático nem monitoramento
de falha persistente. A leitura depende do estado atual e não da conclusão
desse retry. A leitura nova usa documentos por ID e igualdade de
`invoiceId` em cobranças. Nenhum índice composto foi acrescentado. Volume
de compras e latência de transações de leitura ainda precisam de validação.

Validação local no projeto `demo-orbit-security`: regressão de Functions
de compras, faturas reabertas e créditos 20/20, confirmação focalizada
de histórico e revogação 3/3, candidata 29/29 e Flutter focalizado 19/19
mais 1/1 no novo teste de aviso. Na candidata, tentativas de exclusão direta
de cartão, fatura, cobranças, compras e transações Solo e Nós foram negadas
e os documentos permaneceram iguais. Essa negação não comprova a existência
de uma operação autorizada de exclusão atômica.

### Q-05: migração exclusivamente sintética e recuperação da projeção

`functions/q05-synthetic-migration.js` só opera no projeto demo e no
Firestore Emulator local. Seu namespace de fixtures é separado das coleções
do aplicativo. Em uma transação, compara cobrança, recibo histórico
independente e alvo. A decisão é registrada em um documento próprio com o
caminho da fonte e um fingerprint da evidência. Um ID de transação coincidente
ou a presença de um ex-membro não comprova vínculo. Fontes ambíguas ou sem
prova ficam intactas. Uma transação abortada pode ser repetida e uma decisão
já gravada não é sobrescrita se a evidência mudar. O leitor de produção não
consome esse namespace.

Após o commit de membership, a projeção é repetida uma vez para erros
transitórios de indisponibilidade, deadline ou abort. O retry usa o reconciliador
existente, sem repetir a alteração de membership. Uma segunda falha é
propagada. O retry pelo titular permanece disponível. Não há fila durável de
reconciliação nesta versão. A autorização atual continua independente da
projeção durante toda a janela de falha.

Nenhuma nova exclusão destrutiva foi habilitada. Um cartão legado sem charges
ou faturas ainda pode ter transações sem ligação comprovada. Nem a ausência
dos documentos filhos nem a consulta por identificador de cartão provam um
inventário completo. Uma exclusão segura depende de uma fonte completa de
vínculos e de uma barreira comum às escritas concorrentes de cartão, compra,
cobrança, fatura e transação. As regras candidatas continuam negando os
caminhos diretos de exclusão identificados.

Medição local para histórico Solo de uma fatura, com todos os vínculos
comprovados e uma execução por volume:

| Cobranças | Chamadas de leitura do adaptador | Documentos encontrados | Latência local |
|---:|---:|---:|---:|
| 10 | 33 | 31 | 642 ms |
| 50 | 153 | 151 | 1.514 ms |

O caminho medido faz `3 + 3N` chamadas lógicas. As contagens não representam
faturamento de produção e a amostra não mede percentis. O endpoint ainda é
sem paginação e a variante Nós pode fazer leituras adicionais de carteira.
As consultas testadas não justificaram um índice composto novo. O aceite
de alto volume deve incluir paginação e nova medição.

A regressão de cartões e membership passou 13/13. O teste de migração
cobre competição pela mesma decisão, registro ausente, testemunhos
ambíguos e retomada após abortar uma transação antes do commit. O teste
dedicado de volume passou 1/1.

### Q-05: auditoria da barreira de exclusão e paginação opcional

| Caminho de escrita | Situação da barreira |
|---|---|
| Flutter `CreditCardRepository.createCard`, metadados e exclusão histórica | Escreve diretamente; não registra nascimento de cartão sob protocolo de exclusão |
| `registerCreditCardPurchase` e `registerBalanceCardPurchase` | A mesma transação lê e atualiza o cartão, grava cobrança, transação e operação privada; crédito também atualiza fatura |
| Inicialização, pagamento, reabertura, emenda e fechamento de fatura | Operações próprias em Functions, com histórico financeiro preservado |
| `FirebasePurchaseRepository` e `TransactionMaintenanceService` | Caminhos diretos e legado não participam de um registro completo de vínculos negativos |
| Histórico sem locador | Ausência de cobrança atual não exclui evidência financeira legada em outro caminho |

Uma barreira para cartões novos exige criação controlada no backend,
marcação de proveniência completa e leitura do mesmo estado de vida por
todos os escritores financeiros. Para legados, resolver ou preservar
vínculos inconclusivos antes de autorizar exclusão. Sem esses pré-requisitos,
a exclusão continua bloqueada pelas regras candidatas. Nenhuma operação
destrutiva, replay de exclusão ou nova permissão foi introduzida.

O endpoint aceita opcionalmente `pageSize` (1 a 50) e
`afterChargeId`. A paginação usa ordem crescente de ID da cobrança e retorna
`nextAfterChargeId`. Cada página revalida acesso, inclusive após remoção
do membro. Os consumidores Flutter continuam usando o formato anterior,
sem paginação. Operações privadas de uma página são lidas em lote e carteiras
são reutilizadas dentro da transação de leitura. Páginas independentes não
compartilham um snapshot: inserções antes do cursor podem aparecer somente
ao atualizar a consulta desde o início.

Medição Solo, Firestore Emulator, lotes de 25:

| Cobranças | Modo | Chamadas | Documentos encontrados | Latência |
|---:|---|---:|---:|---:|
| 75 | Integral | 228 | 226 | 2.805 ms |
| 75 | 3 páginas | 87 | 230 | 1.370 ms |
| 120 | Integral | 363 | 361 | 3.187 ms |
| 120 | 5 páginas | 140 | 369 | 2.084 ms |

Os documentos extras refletem releituras e a cobrança de look-ahead por
página. As contagens são do adaptador, não de operação faturável. As consultas
usam `invoiceId ==` opcional e ordem por ID no mesmo subcaminho de cobranças.
Não foi demonstrada necessidade de índice composto. A validação de índices
fora do Emulator permanece pendente.

A recuperação durável de membership ainda não foi instalada. O retry atual
ocorre no processo que já confirmou a alteração. A condição de desbloqueio
é registrar a pendência no mesmo commit, reaproveitar o reconciliador atual
e validar que a finalização de uma geração não apaga uma mais recente.

### Q-05: recuperação persistente da projeção

A tentativa anterior foi interrompida por erro de escrita do patch em
`functions/membership.js`. Não houve execução no Firestore nessa tentativa,
portanto o erro não foi atribuído a regras, autorização ou concorrência.

A remoção agora grava `cardAccessReconciliations/{walletId}` no mesmo commit
que altera membership e fecha o household anterior. O reconciliador existente
lê a associação atual. Falhas transitórias continuam com um retry imediato.
Falhas persistentes deixam estado `failed` recuperável. Um encerramento
antes da projeção deixa `pending`. A callable
`recoverHouseholdCardAccess` permite ao titular ativo retomar o trabalho sem
repetir a remoção. A finalização só altera o checkpoint da geração observada,
e um resultado tardio não reabre um checkpoint já aplicado.

Não há nova fila ou scheduler. A recuperação após encerramento depende de
uma chamada do titular. Durante a pendência, o histórico exige membership
atual, mesmo que a projeção antiga ainda esteja ativa.

A exclusão continua bloqueada para cartões novos e legados. A criação Flutter
continua direta e não registra proveniência completa. As compras de crédito
e saldo já leem o cartão e atualizam cartão, cobrança, transação e operação
privada dentro de uma transação. A inicialização e as correções de fatura têm
escritores próprios. As gravações legadas pelo cliente ainda precisam ser
inventariadas e migradas para o perímetro controlado antes de prometer ausência
de histórico. Não há endpoint destrutivo novo nem marcador de completude
atribuído retroativamente.

Além da exclusão em `CreditCardRepository`, `OrbitResetService` contém
um caminho de reset pessoal que exclui transações, depois faturas e
cobranças, e por fim o cartão em operações separadas. Não participa de
uma barreira de ciclo de vida. `card-access.js` atualiza compartilhamento
e projeções, e `invoice-ledger.js` grava pagamento, emendas, créditos e
recuperações. Uma futura ativação precisa cobrir também esses escritores
e a política de reset, sem usar o reset para contornar a proteção.

O teste de recuperação encerra um subprocesso Node com código 77 após
o commit e antes da reconciliação. A Functions Emulator retoma pelo
endpoint como titular. Confirma negação ao ex-membro com projeção ainda
ativa, manutenção do acesso do titular, duas recuperações concorrentes,
estado `applied` e repetição idempotente. Na primeira rodada, a fixture
usava um nome de callable inexistente e recebeu 404. Após corrigir a
fixture, a repetição focalizada passou 1/1. Os demais 13 testes de compras,
membership e migração sintética haviam passado na rodada integrada.
Flutter de cartão e fatura passou 20/20.
A candidata passou 30/30, incluindo a negação de leitura, atualização e
exclusão direta do checkpoint mesmo para o titular. O runner confirmou
o carregamento de `firestore.rules.proposed` no projeto demo.

### Q-05: cadastro backend e restrição de exclusão

`createCreditCard` substitui o cadastro direto do Flutter. A callable deriva
o titular do ID token, valida modalidade, parâmetros financeiros e carteira
individual vinculada, e grava o cartão e `cardLifecycle/{cardId}` no mesmo
commit. O registro privado comprova a origem backend e inicializa estado
ativo, com completude explicitamente `unverified`. O cliente não define
titularidade, limite utilizado nem a completude persistida.

| Escritor | Situação |
|---|---|
| Cadastro Flutter | Migrou para a callable. Metadados, ativação e desativação seguem no fluxo existente. |
| Compras de crédito e saldo | Leem o cartão e gravam cobrança, transação e operação privada na transação de compra. Completude comum ainda não certificada. |
| Faturas e ajustes | Inicialização, pagamento, emenda, créditos e recuperação têm escritores próprios em Functions. |
| Compras, transações e reset legados | Caminhos diretos ainda fora da barreira. O reset pessoal exclui registros em etapas e não foi convertido. |

O repositório Flutter não emite mais exclusão direta de cartão. A candidata
já nega exclusões diretas e acesso cliente ao registro privado. Nenhuma
callable destrutiva foi habilitada. Para cartões legados inconclusivos, a
política definitiva é preservar o histórico e permitir apenas a alternativa
não destrutiva existente de desativação. Para novos, a exclusão exige antes
integrar todos os escritores, inclusive reset, e provar corridas e replays.

No projeto `demo-orbit-security`, a regressão de compras e cadastro passou
10/10. A candidata passou 31/31, incluindo a rejeição de proveniência
fabricada pelo cliente. No Flutter, cartão e fatura passaram 30/30 e reset
com Firestore simulado passou 5/5. O teste de reset não comprova corrida com
gravação financeira. Nenhuma exclusão autorizada foi exercitada.

Na retomada, a regressão adicional de faturas reabertas pelo endpoint e
de serviços de membership com Firestore Emulator passou 13/13 no projeto
`demo-orbit-security`. O Emulator encerrou ao final.

### Q-05: matriz anterior à barreira comum

| Caminho | Operação | Transação | Lê cartão | Atualiza cartão | Verifica ciclo/prova | Situação inicial |
|---|---|---|---|---|---|---|
| `card-registration.js/registerCard` | Cadastro e registro privado | Sim | Não, cria | Cria | Origem backend, completude não verificada | Origem protegida |
| `index.js/registerCreditCardPurchase` | Cobrança, fatura, transação e operação | Sim | Sim | Limite | Não | Integrar |
| `index.js/registerBalanceCardPurchase` | Cobrança, transação e operação | Sim | Sim | Saldo | Não | Integrar |
| `index.js/initializeCreditCardInvoice` | Fatura inicial | Sim | Sim | Limite se houver delta | Não | Integrar |
| `index.js/defineCardPurchaseResponsibilities` | Responsabilidades e revisão privada | Sim | Sim | Não | Não | Integrar |
| `invoice-ledger.js/reopen, amendPurchase, close, pay, payRecovery, reverseApplication` | Fatura, cobrança, crédito, recuperação e operações | Sim | Sim | Conforme a operação | Não | Integrar |
| `card-access.js/setHouseholdSharing` e reconciliadores | Compartilhamento e projeções | Sim | Sim | Compartilhamento; projeções em documentos separados | Não | Escrita auxiliar, não certifica completude |
| `credit_card_repository.dart/updateCard, setCardActive` | Metadados e desativação | Não | Há leituras prévias conforme o fluxo | Sim | Não | Escrita cliente fora da barreira |
| `transaction_repository.dart` / `firebase_purchase_repository.dart` / `transaction_maintenance_service.dart` | Transações, compras, recusas e deleções legadas | Misto | Não em todos os caminhos | Não em todos | Não | Fora da barreira |
| `orbit_reset_service.dart/resetMyData` | Exclusão de transações, faturas, cobranças e cartões | Não, sequência de escritas | Lista cartões | Exclui | Não | Bloqueador |

Os escritores financeiros identificados em `index.js` e
`invoice-ledger.js` agora usam `readWritableCard`. A função lê cartão e
`cardLifecycle/{cardId}` dentro da mesma transação que gravará os efeitos.
Se o registro existir, exige identidade, origem backend e estado ativo.
Estado em exclusão ou incoerente aborta antes da escrita. Um cartão sem
registro continua compatível com operações legadas e inelegível para
exclusão. O status `unverified` não é promovido.

Uma transição no mesmo documento disputa a leitura transacional dos
escritores: a escrita pode concluir antes da transição ou ser rejeitada
após a transição. O teste usa somente mudança sintética de estado, sem
apagar objetos financeiros.

Reset pessoal continua bloqueando a conclusão da barreira. `resetMyData`
começa a excluir coleções pessoais antes de listar cartões e não tem
commit único nem registro de recuperação. O volume é aberto e não pode
ser assumido como cabendo em uma transação. Uma migração segura exige
barreira por titular compartilhada por todos os escritores daquele escopo,
inventário paginado e retomada persistente, preservando escopos Nós.
O fluxo existente não foi convertido nem executado contra dados reais.
Não foram habilitados exclusão e replay destrutivo.

Validação: 28/28 no Auth, Functions e Firestore Emulator do projeto
`demo-orbit-security`, incluindo compras de crédito e saldo e inicialização
de fatura disputando a alteração do estado. As chamadas posteriores à
transição foram rejeitadas e os documentos verificáveis permaneceram
coerentes. A regressão incluiu faturas reabertas, crédito, recuperações,
histórico, migração sintética e membership. Flutter e regras candidatas
não foram modificados nem reexecutados nesta rodada.

### Q-05: trava por titular e perímetro restante do reset

Nas callables, uma nova concessão em `setHouseholdSharing` verifica o
marcador transacionalmente pelo titular do cartão persistido. Uma repetição
sem escrita e a revogação permanecem disponíveis. `createFinancialTransactions`
verifica o marcador do pagador após comprovar acesso à carteira da transação
e titularidade da carteira debitada, inclusive quando o lançamento é em Nós.
Essas travas ainda não autorizam executar o reset. A reconstrução de
`creditCardAccess` usa o mesmo caminho transacional para a operação
administrativa e a recuperação por carteira. Com marcador ativo, as
revogações são gravadas, novas concessões ficam pendentes e a chamada
não informa reconciliação concluída quando uma concessão foi adiada.
A edição cadastral de cartão pelo formulário e pelo vínculo de conta usa
`updateCreditCardDetails`: a callable verifica o titular persistido, a
carteira de destino e a barreira na transação da alteração. Ela não escreve
proveniência, titularidade, `usedLimit` nem a projeção de acesso.
`addTransactions` (inclusive `addTransaction`) não grava mais lotes no
Flutter. A callable `createUnpostedTransactions` comprova titularidade ou
membership, lê os marcadores na transação e só cria novos documentos ou
aceita replay idêntico, sem lançar saldo. Ela não trata compras de cartão.
`savePurchaseReceipt` cria comprovantes sem impacto contábil. A transação
valida o escopo pelo caminho privado ou pela carteira persistida e lê os
marcadores dos participantes; replay divergente não sobrescreve. Isso não
certifica vínculo financeiro. `requestPurchaseDeletion` substitui a exclusão
direta pelo ID e recusa exclusão quando o histórico não é verificável.

| Mutação | Consumidor | Antes | Fluxo protegido |
| --- | --- | --- | --- |
| Metadados de item | `purchase_detail_page.dart` | Flutter escrevia itens do comprovante e da transação | `mutatePurchaseItems` no modo `metadata`; atualiza só campos permitidos, com checkpoint de replay na mesma transação |
| Consumo de item | `purchase_consumption_page.dart` | Flutter escrevia itens do comprovante | `mutatePurchaseItems` no modo `consumption`; valida membros e percentuais e não escreve na transação |
| Eventos de consumo | `firestore_consumption_event_repository.dart` | Escrita de evento direto | Permanece no fluxo independente, sujeito às regras candidatas de escopo, marcador e invalidação limitada |
| Edições gerais de transação | `TransactionRepository` e `TransactionMaintenanceService` | Há escritas de documento inteiro (`toMap`) em caminhos legados | Fora da migração do repositório de compras; as regras candidatas já negam escrita financeira direta, mas essas rotas não foram certificadas para o executor |
| Criação / pedido de exclusão de comprovante | controladores de compras e histórico | `set` / `delete` direto | `savePurchaseReceipt` / `requestPurchaseDeletion`; criação ou replay e nenhuma exclusão sem prova |

`purchaseFinancialBindings/{sha256(caminho do comprovante)}` é evidência
privada, nunca derivada de IDs coincidentes: deve identificar o caminho do
comprovante, o da cobrança e o da operação. A callable verifica uma única
operação aplicada e o `transactionPath` persistido, autoriza o escopo atual e
consulta os marcadores de membros e do titular do cartão na mesma transação.
A compra simples com itens em `NewTransactionPage` prepara o comprovante
sem gravá-lo separadamente; `TransactionController`, `CreateTransactionUseCase`
e `CreditCardRepository` o encaminham a `registerCreditCardPurchase` ou
`registerBalanceCardPurchase`. `planCardReceipt` verifica ator, escopo,
referências, total e correspondência de itens e cria comprovante e prova na
mesma transação da cobrança, lançamento, operação aplicada e saldo/limite.
O fingerprint de criação permite replay idêntico sem alterar uma prova ou
comprovante existentes. Parcelas, recorrências e chamadas sem comprovante
não produzem esta prova.

Classificação: **comprovado** exige a prova privada e toda a cadeia
consistente; **ausente** se não há prova; **ambíguo** se há operações
concorrentes para o mesmo lançamento; **inconsistente** se os caminhos,
documentos ou escopo não conferem. Não há backfill nem reconstrução por
coincidência de IDs. A fase permanece aberta: eventos de consumo e as
rotas legadas de `TransactionRepository`/`TransactionMaintenanceService`
não foram certificadas para um executor de reset.

Interface de RESET-01 (não habilitada no aplicativo): iniciar e retomar pelo
UID autenticado e `commandId`; nenhum caminho de documento vindo do cliente
autoriza exclusão. Vincular a versão do plano e o cursor da etapa a um
marcador ativo antes do primeiro lote. Pré-validar o plano completo e recusar
sem excluir se qualquer vínculo estiver inconclusivo. Gravar cada lote e
seu checkpoint na mesma transação, verificando o marcador e a versão antes
das escritas. Na retomada, usar o último checkpoint; só marcar `completed`
após confirmar as invariantes finais. O plano preserva históricos, dados
compartilhados e de terceiros, e exige prova de titularidade e independência
para cada exclusão Solo.

O piloto `stepPersonalResetPilot`, restrito a Functions Emulator com
Firestore local e projeto `demo-orbit-security`, implementa essa máquina de
estados para um único conjunto: até 40 tarefas Solo avulsas, sem lista,
rotina, repetição, lembrete ou predecessora. O UID vem do token. Cada chamada
avança uma etapa: ativa a trava, pré-valida e persiste o plano, aplica até
dois deletes com o cursor no mesmo commit ou verifica o conjunto vazio e
finaliza. Reenvios leem o mesmo diário. Alterações inesperadas no conjunto
ou nos hashes impedem o lote. Uma recusa na pré-validação libera a trava
sem marcar o comando como concluído.

| Escritor | Evidência no piloto | Limite |
| --- | --- | --- |
| `FirestoreHouseholdTaskRepository` | Escrita de cliente testada na coleção real com Auth e regras do Emulator; aceita sem marcador, bloqueada durante execução | Somente tarefas Solo `user:<uid>`; compartilhado não foi alterado |
| Eventos de consumo | Regras candidatas já consultam a trava em Solo | Não entram no plano do piloto |
| `TransactionRepository` | Callable de lotes sem impacto protege a criação; rotas legadas diretas não certificadas | Nenhuma transação removida |
| `TransactionMaintenanceService` | Não certificado para o executor; regras candidatas não são prova de cobertura dos caminhos legados | Nenhuma operação financeira removida |

O piloto recusa contextos financeiros ou adicionais identificados pelas
consultas de pré-validação. Não é um classificador completo para operações
legadas, compras sem comprovante, parcelas, recorrências ou múltiplas
referências. Não extrapolar os testes de tarefas para declarar RESET-01
pronto ou ligar a tela de Configurações.

`solo-tasks-routines-v2` preserva os diários v1 e acrescenta rotinas Solo
avulsas, com passos de esquema conhecido, sem repetição e sem referência por
tarefa. O plano tipado usa a coleção e o ID: IDs iguais em categorias
diferentes não certificam uma relação. A v2 repete a inspeção dos bloqueios
e das referências antes de todo lote e da conclusão. Se surgir uma
dependência, o checkpoint não avança e o marcador permanece ativo.

| Coleção / caso | Tratamento da v2 | Escritor e evidência |
| --- | --- | --- |
| `household_tasks`, `household_routines` Solo avulsas | Elegíveis apenas com escopo explícito, esquema esperado e sem dependências | Repositórios Firestore de tarefas e rotinas; teste envia a escrita autenticada nas coleções reais com o marcador ativo |
| `consumption_events`, listas, itens e eventos de compra de lista Solo | Não elegíveis; presença recusa o plano | Eventos Solo checam o marcador também na baseline do Emulator; listas não foram certificadas para exclusão |
| `users/{uid}/purchases`, transações, carteiras e operações privadas | Preservar; presença recusa o plano, inclusive compra sem prova, parcela e recorrência | Callables financeiras já protegidas e fluxos legados ainda não inteiramente certificados |
| Cartões, cobranças, faturas, metas e movimentos | Nunca excluir nem percorrer como candidatos; recusar quando detectado o documento pai relevante | O executor não certifica integralmente os escritores financeiros dessas coleções |
| `financialOperations` com papel de ator, pagador, usuário do cartão ou titular | Preservar; presença impede lote mesmo após o plano | Não inferir independência de operações antigas que não declaram esses campos |
| Compartilhados, terceiros e dados com escopo ou origem inconclusiva | Fora do plano; quando detectado um vínculo inconclusivo no universo observado, recusar | Sem alteração das permissões de Nós; referências externas e caminhos Admin legados ainda impedem certificação completa |

Não há inventário completo de documentos financeiros legados, sem metadados
de autoria ou com múltiplos caminhos de referência. A v2 é um piloto no
Emulator, não substitui RESET-01 nem libera a interface.

`solo-tasks-routines-empty-lists-v3` usa a mesma callable e o mesmo diário,
sem alterar planos v1/v2. A lista só entra no plano se for geral, Solo, com
campos de esquema conhecido, sem `financialReferenceId` e sem referências
por tarefas, itens de lista, eventos de compra de lista ou eventos de consumo.
As consultas de dependência não filtram por escopo: uma referência de outro
escopo também impede a exclusão. Listas de compras, seus itens e eventos
permanecem fora da elegibilidade. O piloto continua indisponível no app.

| Escritor | Proteção adicional |
| --- | --- |
| Repositório de listas, itens e eventos de lista | A baseline do Emulator verifica o marcador para escritas Solo. Edição de item não muda o escopo. |
| `depositIntoWallet` | Verifica o marcador do titular na mesma transação que credita o saldo e cria o lançamento. |
| `settleFinancialObligation` e `settleRecurringOccurrence` | Consultam os marcadores do titular ou dos membros da carteira compartilhada persistida antes do débito/crédito e da gravação da operação. Replays já aplicados não gravam. |
| `transferBetweenWallets`, `confirmSettlementReceipt`, `moveSavingsGoalMoney` | Leem os marcadores dos titulares ou membros comprovados na transação que produz os novos efeitos. Validado por chamadas reais, com saldo e registros preservados após a recusa. |
| Outros escritores Admin, referências legadas e rotas de edição direta | Não certificados integralmente. O bloqueio ou a preservação de uma categoria no piloto não comprova o universo completo do reset. |

**RESET-01 — decisão aprovada para o reset pessoal.** Preservar integralmente
os documentos que sustentam histórico financeiro. Excluir apenas dados Solo
cuja titularidade e independência estejam comprovadas. Qualquer vínculo
inconclusivo deve recusar o comando inteiro antes da primeira exclusão.
`walletId` isolado não comprova titularidade ou escopo. O reset compartilhado
não muda; seu quórum continua fora desta decisão.

| Conjunto auditado em `OrbitResetService.resetMyData` | Classificação e ação |
| --- | --- |
| Transações, compras, transferências, operações, carteiras e saldos | A se sustentam histórico; preservar, inclusive os destinos de `transactionPath`. D se uma referência relevante não puder ser resolvida. |
| Cartões, faturas, cobranças, créditos, pagamentos e proveniência | A; preservar integralmente. Titularidade do cartão não autoriza apagar histórico ou efeitos de outros membros. |
| Carteira, meta, tarefa, rotina ou lista comprovadamente compartilhada ou de terceiro | C; preservar, inclusive filhos e membership. |
| Orçamentos, memória de comerciantes, produtos e preços, listas e itens, tarefas e rotinas Solo | B somente com escopo próprio e ausência comprovada de dependência financeira; pertencer ao caminho do usuário não prova independência. |
| Eventos de consumo e de compra de lista, metas e movimentos, acertos | A quando sustentam histórico ou reconciliação; D quando a proveniência ou dependência não puder ser comprovada. |
| `consumers` por `walletId`, carteiras sem tipo/titular explícito, escopos de tarefas e rotinas legados | D quando não houver prova independente; recusar integralmente. A ausência de `type == shared` não prova Solo. |
| Perfil fora do escopo, autenticação e configurações | Preservar. `primaryWalletId` não deve ser removido se a carteira for preservada. |

O marcador por titular protege os escritores backend que o leem na própria
transação. A regra candidata também consulta o marcador para escritas Solo
de listas, itens, eventos de compra e consumo, tarefas e rotinas, sem mudar
o ramo compartilhado nem as permissões de leitura. Isso não cobre escritores
via Admin SDK que não consultam o marcador, nem equivale a deploy. Uma
pré-validação seguida de lotes não é segura enquanto uma escrita concorrente
puder criar uma dependência após a classificação. O reset continua
indisponível: antes de habilitá-lo, o plano versionado precisa proteger tanto
as fontes de evidência quanto os candidatos à exclusão até o último checkpoint.

Os escritores que passam por `readWritableCard` e o cadastro backend leem
`personalFinancialResets/{ownerId}` na própria transação. O dono vem do
cartão persistido ou da identidade autenticada no cadastro. Um registro
existente em estado diferente de `completed` bloqueia escrita. A ausência
do registro preserva operações existentes. A trava é por titular, de modo
que compras de outros membros no cartão compartilhado também disputam a
mesma leitura. O estado do cartão continua sendo verificado separadamente.

| Caminho ativo | Consumidor | Situação |
|---|---|---|
| Cadastro, compras de crédito/saldo, inicialização, responsabilidades, pagamento, emenda, fechamento, recuperação e reversão de crédito | Callables de cartão e fatura | Trava por titular e leitura do ciclo de vida dentro da transação |
| Ativação e desativação | Tela de cartão / controller | `setCreditCardActive` verifica titularidade e as duas travas dentro da transação; não altera histórico |
| Metadados e vínculo de carteira | Tela de cartão e formulário de conta | `updateCard` ainda escreve diretamente; a candidata nega essa escrita |
| Compartilhamento | Tela de cartão / `setHouseholdSharing` | Backend próprio, fora da trava por titular nesta rodada |
| Criação em lote sem impacto imediato | `CreateTransactionUseCase` / `TransactionRepository.addTransactions` | Escrita direta, sem protocolo de reset |
| Compra e metadados de itens | `FirebasePurchaseRepository` / fluxo de compras | Operações diretas e transações próprias; a candidata mantém compras negadas |
| Exclusão direta de compra | `PurchaseHistoryController` / `DeletePurchaseUseCase` | Operação legada ainda presente; sem permissão nova |
| Exclusão de transação pendente | Detalhe da transação / `TransactionMaintenanceService` | Escrita direta; efetivadas e compras de cartão são rejeitadas pelo serviço |
| Reset pessoal | Configurações / `OrbitResetService.resetMyData` | Único chamador de produção bloqueado antes de qualquer deleção; sequência antiga permanece no serviço e em testes isolados |

O registro de reset usado nos testes é sintético. Não foi disponibilizada
operação que inicie exclusões. A tela de Configurações informa que o reset
pessoal está indisponível e não chama a sequência antiga. O reset
compartilhado não foi alterado. O backend ainda precisa de um job idempotente
com inventário e progresso por titular, e os caminhos diretos precisam
migrar ou ser retirados do fluxo com validação dos consumidores. Em
particular, negar escritas financeiras nas regras candidatas não transforma
o reset legado em um processo retomável. Não se deve marcar o reset como
`completed` sem prova do escopo e dos efeitos persistidos. Nenhuma exclusão
de cartão novo ou legado foi habilitada.

O Emulator demonstrou 29/29 na regressão financeira e 32/32 na candidata.
A corrida sintética incluiu compra de crédito por membro autorizado,
compra de saldo e inicialização de fatura. Chamadas posteriores à trava
foram negadas, inclusive cadastro do titular bloqueado. Um titular
independente continuou apto a cadastrar. O cliente não pôde criar, ler,
limpar ou excluir a trava. Não houve teste de exclusão real, duas
solicitações de reset, falha ou reinício de um executor de reset.
