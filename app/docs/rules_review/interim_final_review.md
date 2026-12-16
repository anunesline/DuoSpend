# Revisão final — regra intermediária v2 do Firestore (saturnduospend)

Preparado em 2026-12-16 (atualizado às 05:05 UTC para a **v2**: consumidores
"principal" fechados, por decisão de 2026-12-16 04:17 UTC). **Nada foi
publicado.** Todas as consultas à produção foram somente leitura.

## 1. Destino confirmado: `saturnduospend`

| Fonte | Valor |
|---|---|
| `android/app/google-services.json` | `"project_id": "saturnduospend"` |
| `lib/firebase_options.dart` | `projectId: 'saturnduospend'` (Android, iOS, web) |
| `firebase projects:list` (CLI logada) | SaturnDuoSpend · `saturnduospend` · 286653865904 |
| GET `projects/saturnduospend/releases` (2026-12-16) | `cloud.firestore` → ruleset `71cf27eb-b51d-49eb-9f24-d6271fe4800e`, criado 2026-06-29, atualizado 2026-07-30T03:32:55Z |
| Comando previsto (não executado) | `firebase deploy --only firestore:rules --project saturnduospend --config firebase.interim-release.json`, com `{ "firestore": { "rules": "firestore.rules.interim-v2" } }` (arquivo ainda não criado) |

O ruleset publicado foi baixado de novo em 2026-12-16 05:02 UTC e continua
**idêntico** à cópia de backup: SHA-256
`0ab5eeda3a3cb77d443b9a4ca377b738978854d483a5f9a7848e6148bd992b3f`.
Nada mudou em produção desde a análise.

## 2. Backup das regras atuais e reversão

- Backup no repositório: `docs/rules_backup/firestore.rules.published-71cf27eb-2026-07-30`
  e o hash em `….sha256` (`0ab5eeda…2b3f`).
- Conteúdo publicado hoje (completo):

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

**Reversão (escolher uma):**
1. Console do Firebase → projeto `saturnduospend` → Firestore → Regras →
   histórico → selecionar a versão de 2026-07-30 (ruleset `71cf27eb…`) →
   publicar. Efeito em até cerca de 1 minuto.
2. Republicar o arquivo de backup:
   `firebase deploy --only firestore:rules --project saturnduospend --config firebase.rollback-release.json`,
   com `{ "firestore": { "rules": "docs/rules_backup/firestore.rules.published-71cf27eb-2026-07-30" } }`
   (conferir antes o SHA-256 `0ab5eeda…`).

**Quem e quando:** quem tem acesso de editor ao projeto (hoje a conta logada na
CLI). Reverter se qualquer fluxo do checklist falhar nos celulares ou se as
negações (`DENY`) subirem de forma ligada a um fluxo do app.
**Conferência após reverter:** GET da release volta a apontar para
`71cf27eb…`, e login, Home e uma transação funcionam nos dois celulares.

## 3. Regra candidata

- **Candidata: `firestore.rules.interim-v2`**, SHA-256
  `7c8c745f543ced4d0e3bd0bc7efd379356bac5959035131601aa21c044f282c1`.
- Diff exato publicada → v2: `docs/rules_review/interim_v2_vs_published.diff`
  (200 linhas adicionadas, 3 removidas: a regra aberta
  `allow read, write: if request.auth != null`, uma linha vazia e uma chave).
- Diff v1 → v2: `docs/rules_review/interim_v2_vs_interim.diff` — só o acesso a
  `consumers`: `walletId == 'principal'` deixa de ser liberado (2 linhas de
  regra, 3 de comentário).
- A v1 (`firestore.rules.interim`, SHA-256 `08dedf98…`) fica como referência e
  não foi alterada.

## 4. Evidências de teste (emulador)

- Suíte completa, 2026-12-16 13:20 UTC (`npm run test:proposed`, JDK 25 só no
  processo, projetos demo): **78/78 aprovados, 0 falhas** (proposta, transição,
  intermediária v1 e v2). Saída: `interim_v2_test_run_20261216T132012Z.txt`.
- Teste próprio da v2 (`interim-v2-rules.test.js`): V2-00 (a v2 difere da v1
  só em `consumers`), V2-01 (10 negações "principal": titular e terceiro não
  leem, listam, criam, alteram nem apagam), V2-02 (consumidores da carteira
  compartilhada seguem funcionando para membros; terceiro negado), **V2-03
  (outra conta, 17 casos):** nos perfis da carteira compartilhada, ler, listar,
  listar a coleção inteira, alterar, mover para outra carteira, apagar e
  criar dentro dela → negado; nos perfis "principal", ler e apagar → negado;
  nos perfis por usuário do app atual (`users/{uid}/consumers`), ler, listar,
  alterar, apagar e criar → negado; a dona lista, altera e apaga os próprios
  → permitido.
- **Os mesmos 57 casos das tabelas abaixo rodados diretamente contra a v2**
  (2026-12-16 13:21 UTC, `ORBIT_INTERIM_RULES=firestore.rules.interim-v2`):
  56 iguais e **1 diferença, a esperada** — "consumidores por carteira
  (compartilhada e `principal`)" passa de permitido para **negado**.
  Contra a v1 os 57 passam. Saídas: `interim_cases_against_interim-v2_20261216T132149Z.txt`
  e `interim_cases_against_interim_20261216T045527Z.txt`.

As tabelas 4.1 e 4.2 mostram os resultados contra a v2.

### 4.1 Ataques bloqueados (I2): 26 de 26 negados

| # | Ator | Operação | Esperado | Resultado |
|---|---|---|---|---|
| 1 | terceiro (mallory) | ler transações de Alice `users/alice/transactions` | negar | negado |
| 2 | terceiro | ler uma transação de Alice | negar | negado |
| 3 | terceiro | sobrescrever a carteira principal de Alice `users/alice/wallets/principal` | negar | negado |
| 4 | terceiro | listar perfis `users` | negar | negado |
| 5 | terceiro | ler carteira compartilhada `wallets/w-home` | negar | negado |
| 6 | terceiro | incluir-se na carteira compartilhada | negar | negado |
| 7 | terceiro | tomar a titularidade da carteira | negar | negado |
| 8 | terceiro | ler transações da carteira compartilhada | negar | negado |
| 9 | terceiro | gravar transação na carteira compartilhada | negar | negado |
| 10 | terceiro | alterar o cartão de Alice `creditCards/c-alice` | negar | negado |
| 11 | terceiro | apagar o cartão de Alice | negar | negado |
| 12 | terceiro | criar cartão em nome de Alice | negar | negado |
| 13 | terceiro | ler faturas do cartão de Alice | negar | negado |
| 14 | terceiro | ler meta compartilhada `savingsGoals/g-home` | negar | negado |
| 15 | terceiro | entrar na meta compartilhada | negar | negado |
| 16 | terceiro | ler tarefas da casa do casal `household:alice\|bob` | negar | negado |
| 17 | terceiro | gravar na casa do casal | negar | negado |
| 18 | terceiro | gravar no escopo Solo de Alice | negar | negado |
| 19 | terceiro | evento de consumo no escopo de Alice | negar | negado |
| 20 | terceiro | diário financeiro em nome de Alice `financialOperations` | negar | negado |
| 21 | terceiro | ler convite de Alice `partnerInvites/inv-1` | negar | negado |
| 22 | terceiro | ler consumidores da carteira compartilhada | negar | negado |
| 23 | terceiro | gravar marcador de reset `personalFinancialResets/alice` | negar | negado |
| 24 | terceiro | gravar a versão mínima `appConfig/minimumVersion` | negar | negado |
| 25 | terceiro | gravar no catálogo `catalogProducts` | negar | negado |
| 26 | sem login | ler o perfil de Alice | negar | negado |

Os casos 1 e 3 reproduzem o ataque comprovado com as regras publicadas
(onde ambos são permitidos).

### 4.2 Fluxos legítimos (I1, I3, I4): 31 casos — contra a v2, 26 permitidos e 5 negações esperadas, todos conforme

| Grupo | Ator | Fluxo | Esperado | Resultado |
|---|---|---|---|---|
| I1 | Alice (titular, app instalado) | transação própria | permitir | permitido |
| I1 | Alice | carteira principal | permitir | permitido |
| I1 | Alice | compras, produtos, histórico de preços, orçamentos, memória de comerciante, candidatos ao catálogo | permitir | permitido |
| I1 | Alice | criar carteira compartilhada | permitir | permitido |
| I1 | Alice | listar carteiras (por dono e por membro) | permitir | permitido |
| I1 | Alice | incluir parceiro na lista de membros | permitir | permitido |
| I1 | Alice | subcoleções da carteira compartilhada (transações, acertos, orçamentos, categorias, pedidos de reset, compras) | permitir | permitido |
| I1 | Alice | cartão: criar, listar a coleção inteira, faturas e lançamentos | permitir | permitido |
| I1 | Alice | metas: criar, consultar por membro, movimentos | permitir | permitido |
| I1 | Alice | diário financeiro próprio (dentro de transação) | permitir | permitido |
| I1 | Alice | convites: criar, listar enviados, cancelar | permitir | permitido |
| I1 | Alice | consumidores da carteira compartilhada | permitir | permitido |
| I1 | Alice | consumidores `principal` (legado sem dono) | **negar na v2** | negado (V2-01; permitido na v1) |
| I1 | Alice | eventos de consumo: gravar no próprio escopo, consultar por produto | permitir | permitido |
| I1 | Alice | casa: Solo, compartilhada e escopo legado por carteira | permitir | permitido |
| I1 | Alice | perfil do parceiro e catálogo | permitir | permitido |
| I3 | Bob (parceiro) | ler a carteira compartilhada | permitir | permitido |
| I3 | Bob | listar transações compartilhadas | permitir | permitido |
| I3 | Bob | criar transação compartilhada | permitir | permitido |
| I3 | Bob | lançamento no cartão compartilhado com a casa | permitir | permitido |
| I3 | Bob | atualizar uso do cartão compartilhado | permitir | permitido |
| I3 | Bob | alterar o cartão privado de Alice | negar | negado |
| I3 | Bob | atualizar meta compartilhada | permitir | permitido |
| I3 | Bob | concluir tarefa da casa | permitir | permitido |
| I3 | Bob | ler transações Solo de Alice | negar | negado |
| I3 | Carol (convidada) | listar convites enviados ao seu e-mail | permitir | permitido |
| I3 | Carol | recusar o convite | permitir | permitido |
| I3 | Carol | trocar o e-mail do convite | negar | negado |
| I4 | Alice (app atual) | tarefa com datas UTC e `clientBuild` | permitir | permitido |
| I4 | Alice | reabertura com registro de histórico no mesmo lote | permitir | permitido |
| I4 | Alice | apagar um registro de histórico | negar | negado |
| I4 | Alice | ler `appConfig/minimumVersion` | permitir | permitido |

### 4.3 App instalado contra a v2 (AVD, emulador demo)

- Código: `006f8aa0` extraído **fora do repositório** com `git archive`; `lib/`
  sem nenhuma alteração. Só para compilar o APK de teste foram copiados os
  arquivos de build de teste já existentes (manifesto `emulatorOnly` sem
  `FirebaseInitProvider`, rede local liberada só para 10.0.2.2/127.0.0.1).
- Ambiente: AVD `Galaxy` (VIRTUAL, `sdk_gphone16k_x86_64`), emuladores Auth e
  Firestore do projeto `demo-orbit-security` com `firestore.rules.interim-v2`,
  **sem Cloud Functions** (como em produção). `saturnduospend` nunca usado.
- Fluxo: a tela real `NewTransactionPage` do app instalado, no Solo
  (carteira `principal`), com nome "Mercado V2" e valor 12,50 → Salvar.
- Resultado (2026-12-16 05:01 UTC, **All tests passed**):
  - a busca de perfis `consumers where walletId == principal` foi **negada**
    pela regra (PERMISSION_DENIED no log);
  - o erro ficou só no log ("Não foi possível inicializar os consumidores.");
    **nenhuma mensagem na tela** e a tela fechou normalmente após salvar;
  - transação gravada em `users/{uid}/transactions` com valor 12,5 e
    `consumerId` **nulo**;
  - Nós: perfis da carteira compartilhada criados e listados (`v2-shared_owner`).
- Saídas: `installed_app_v2/run_20261216T0501Z.txt`; teste, dados e
  configuração usados: `installed_app_v2/*.txt`.
- Tentativas anteriores: a 1ª e a 2ª confirmaram o Solo igual, mas a
  verificação do Nós do próprio teste não esperava a carga da carteira
  compartilhada; corrigido só no teste.

### 4.4 Home do app instalado: regra publicada × v2 (AVD, emulador demo)

- Mesmo APK (Home real do app instalado, `lib/` sem alteração), mesmos dados
  (saldo Solo R$ 100,00, carteira Nós, cartão e meta), rodado duas vezes:
  uma com a cópia da regra publicada (backup `71cf27eb`) e outra com a v2.
- **v2 (2026-12-16 13:53 UTC): aprovado.** Solo: "Saldo disponível R$ 100,00",
  saldo previsto, orçamento, vencimentos, meta, insights e rotinas. Nós:
  "Boa tarde, nós!", "Total disponível", gastos, acertos e contribuição.
  Nenhum texto de erro na tela. Capturas: `installed_app_v2/home_v2_solo.png`
  e `home_v2_shared.png`.
- **Regra publicada (14:03 UTC): aprovado**, com o mesmo conteúdo.
  A primeira tentativa com a regra publicada estourou o tempo de 150 s no
  Solo por lentidão do AVD; repetida, passou.
- Tempo para o saldo aparecer: 121 s (v2) e 113 s (publicada) — lentidão do
  AVD, igual nas duas. O aviso "System UI isn't responding" nas capturas é do
  próprio Android do AVD sobrecarregado, não do app.
- Conclusão: **nenhuma regressão da Home causada pela v2.**
- Saídas: `installed_app_v2/home_v2_run.txt`, `home_published_run.txt`
  (1ª tentativa) e `home_published2_run.txt`.

## 5. Riscos residuais e exceções

1. **Exceção A (aprovada):** cartões legíveis por qualquer usuário logado
   (nome, 4 últimos dígitos, limite, uso). Escrita só do dono (ou membro, no
   cartão compartilhado com a casa).
2. **Exceção B (aprovada):** eventos de consumo legíveis por qualquer usuário logado.
3. **Exceção C (aprovada):** documento de perfil (nome, foto, e-mail)
   legível por qualquer usuário logado; subcoleções fechadas.
4. **Consumidores `principal` — FECHADOS na v2 (decidido em 2026-12-16):**
   perfis legados sem dono, com o mesmo id para todos os usuários. Produção
   tinha 0 documentos assim (contagem só leitura). Efeito no app instalado
   comprovado na seção 4.3: no Solo a transação é salva sem perfil de consumo
   (`consumerId` nulo), sem mensagem de erro na tela; Nós sem mudança.
   Detalhes: `consumers_principal_pendency.md`.
5. Um membro de carteira pode incluir outra pessoa na lista de membros (o app
   instalado faz isso ao convidar); ninguém de fora consegue se incluir.
6. Sem validação de formato dos documentos (o app instalado depende disso).
7. Entrada por convite continua dependendo de Cloud Function não publicada
   (já não funciona hoje).

## 6. Checklist logo após publicar (nos dois celulares)

Login e Home; transação Solo e Nós; carteira compartilhada com as transações
do parceiro; escolher cartão na nova transação (próprio e compartilhado);
fatura; meta compartilhada; compra com itens; lista de compras; tarefa e
rotina Solo e Nós; convite; perfis de consumo (no app instalado, só no Nós; no Solo a transação sai sem perfil, como esperado); ajustes. Depois, uma conta de
teste sem vínculo não deve ver nada disso.

## 7. Monitoramento

Cloud Monitoring → avaliações das regras do Firestore com resultado `DENY`:
comparar a primeira hora e os primeiros 7 dias com o período anterior.
Aumento ligado a um fluxo → reverter (seção 2).

## 8. Veredito

**GO técnico para `firestore.rules.interim-v2`**, condicionado ao checklist
nos dois celulares logo após a publicação, com a reversão pronta (seção 2).
A pendência dos consumidores `principal` está resolvida (fechados, efeito no
app instalado comprovado). **A publicação só acontece com o seu ok final.**

Antes de publicar, ainda falta criar `firebase.interim-release.json`
(aponta só para `firestore.rules.interim-v2`) e conferir o SHA-256 `7c8c745f…`.

## 9. Publicado (2026-12-16)

Autorização: mensagem da Aline em 2026-12-16 15:02:47 UTC ("OK explícito
para publicar as regras v2 no projeto saturnduospend").

Conferências antes de publicar (todas OK):
- SHA-256 de `firestore.rules.interim-v2` = `7c8c745f…f282c1` (aprovado).
- Diff publicada → v2 regenerado: idêntico, byte a byte, a
  `interim_v2_vs_published.diff`.
- Projeto: `saturnduospend` (286653865904), conta logada na CLI; `--project`
  explícito no comando.
- Produção antes: ruleset `71cf27eb-b51d-49eb-9f24-d6271fe4800e`, SHA-256
  `0ab5eeda…2b3f`, igual ao backup em `docs/rules_backup/`.

Publicação:
- 2026-12-16 15:04:01–15:04:42 UTC, a partir de `app/`:
  `firebase deploy --only firestore:rules --project saturnduospend --config firebase.interim-release.json --non-interactive`
- `firebase.interim-release.json` contém só `{"firestore": {"rules": "firestore.rules.interim-v2"}}`.
- Saída completa: `publish_v2_deploy_output.txt` ("released rules
  firestore.rules.interim-v2 to cloud.firestore", "Deploy complete!").
  Nada além das regras foi publicado (sem índices, funções ou app).

Verificação depois (consulta só de leitura):
- Release `cloud.firestore` → ruleset **`d61ce134-8c07-4631-bcd9-ff15d085d44c`**,
  atualizado em 2026-12-16T15:04:55Z.
- Conteúdo baixado desse ruleset: SHA-256 `7c8c745f…f282c1`, **idêntico byte a
  byte** a `firestore.rules.interim-v2`.

Reversão: inalterada (seção 2). Alvo: ruleset `71cf27eb-b51d-49eb-9f24-d6271fe4800e`
(backup `docs/rules_backup/firestore.rules.published-71cf27eb-2026-07-30`).

## 10. Depois da publicação: teste completo do app atual no AVD (2026-12-16)

AVD `Galaxy` reiniciado com Cold Boot (autorizado), emuladores do projeto demo.
- Regra proposta (o alvo do A02): **aprovado** (15:14 UTC), com as 16 marcas
  `A02_ANDROID_VALIDATED` e a navegação Home/Solo/Nós/Finanças.
  Log: `a02-coldboot-firestore.rules.proposed_20261216.txt`.
- Regra v2 (a publicada): 1ª tentativa sem resultado (o emulador de Functions
  não carregou a tempo depois do Cold Boot). 2ª tentativa: o teste parou numa
  verificação feita para a regra proposta — esperava que um terceiro fosse
  **negado** ao ler eventos de consumo, mas na v2 isso é a **exceção B
  aprovada** (leitura por qualquer usuário logado). Diferença esperada, não
  regressão. As verificações anteriores de terceiro (carteira, perfil
  "principal", transações, compras, orçamentos, tarefas, rotinas, listas,
  categorias) foram negadas como esperado. Log: `a02-coldboot-v2-retry_20261216.txt`.
- Teste físico: nenhum celular conectado (`adb devices` só mostra o AVD).

## 11. Teste completo do app atual com a v2, adaptado às exceções (2026-12-16 17:44 UTC)

`integration_test/a02_candidate_android_test.dart` agora sabe qual regra está
sendo testada (`--dart-define=ORBIT_RULES_VARIANT=interim-v2`; o padrão é a
proposta). As 32 checagens de bloqueio usam um único auxiliar: na proposta,
todas precisam ser negadas (como antes); na v2, só as exceções aprovadas podem
passar, e qualquer outro acesso liberado é anotado e reprova o teste no fim,
depois de o fluxo inteiro rodar.

AVD `Galaxy` (VIRTUAL) reiniciado com Cold Boot; emuladores do projeto demo.

- **Proposta (17:55 UTC): aprovado**, navegação e as 16 marcas. Log:
  `a02_full_variant_proposed_20261216T1755Z.txt`.
- **v2 (17:44 UTC): fluxo completo executado** (bootstrap, Solo, Nós, recibos,
  orçamentos, rotinas, listas, categorias, cartões, faturas, convites,
  acertos, navegação Home/Solo/Nós/Finanças, remoção de membro). Log:
  `a02_full_variant_interim-v2_20261216T1744Z.txt`.
  - 25 bloqueios iguais à proposta.
  - 3 diferenças esperadas, **exceção B** (eventos de consumo legíveis):
    terceiro, parceiro no escopo Solo da dona e membro removido.
  - **4 diferenças fora de A/B/C** (o teste reprova por elas):
    1. o parceiro altera diretamente o valor de uma transação compartilhada
       (`wallets/{id}/transactions`) — na v2 todo membro grava nas
       subcoleções da carteira, porque o app instalado grava transações
       direto; na proposta isso só passa pelo backend;
    2. a dona altera diretamente o orçamento criado pelo parceiro — na v2 não
       há regra "só o autor" para orçamentos;
    3. e 4. **o membro removido da carteira continua lendo as rotinas e os
       itens de lista da casa compartilhada** (`household:a|b`) — na v2 a
       participação vem do próprio id do escopo, que não muda quando alguém
       sai; na proposta a participação vem do documento da casa.
  - Nenhuma das 4 é regressão em relação à produção anterior (regra aberta,
    em que tudo isso e muito mais era permitido), mas ficam abaixo da regra
    proposta. A de número 3/4 é a mais relevante.
