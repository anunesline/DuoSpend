# Versão mínima do app (A02 / Etapa 1B)

Este documento explica como o Orbit impede que versões antigas do app escrevam
dados de casa (tarefas, rotinas, listas, itens e históricos), o que isso
garante, o que não garante e como operar o bloqueio com segurança.

Nada aqui foi publicado. As regras vivem em `firestore.rules.proposed`
(alvo final) e `firestore.rules.transitional` (fase de transição), e só são
exercitadas no emulador pelos testes de `firestore-security-tests`.

## Como o bloqueio funciona

São duas metades independentes. O bloqueio é efetivo por causa da metade do
servidor; a tela só informa o usuário.

1. **Servidor (Firestore Rules, efetivo).**
   - Toda escrita de casa feita pelo app novo leva o campo `clientBuild`
     (constante `kOrbitClientBuild` em `lib/core/app_version/client_build.dart`).
   - As regras leem `appConfig/minimumVersion`. Se o documento existir e tiver
     `minBuild` inteiro, toda criação ou atualização em `household_tasks`,
     `household_routines`, `household_lists`, `household_list_items`,
     `household_list_purchase_events` e `household_task_events` exige
     `clientBuild >= minBuild` (função `householdClientAllowed`).
   - Um app antigo não envia `clientBuild` e regrava o documento inteiro, então
     é recusado pelo servidor, mesmo que a tela de bloqueio seja contornada.
2. **App (tela de bloqueio, informativa).**
   - `MinimumVersionGate` (`lib/core/app_version/minimum_version_gate.dart`)
     observa `appConfig/minimumVersion` depois do login (`auth_gate.dart`).
   - Se `minBuild` for maior que o build do app, mostra "Atualize o Orbit" e
     não deixa usar o app. Subir o valor bloqueia na hora, sem reiniciar.
   - Sem o documento, com erro de leitura ou offline, a tela não bloqueia; a
     proteção continua no servidor.

## O que é garantido

- Com `minBuild` definido, nenhum build abaixo dele cria ou altera dados de casa.
- Um app atual (build >= `minBuild`) continua funcionando normalmente.
- Sem `appConfig/minimumVersion` (ou com `minBuild` não inteiro), nada é
  bloqueado: este é o estado de transição.
- Clientes nunca escrevem `appConfig/minimumVersion`; só leem (usuário logado).

## O que NÃO é garantido (limites conhecidos)

- **Cliente modificado:** `clientBuild` é declarado pelo próprio cliente. Um app
  alterado pode enviar um número maior. O bloqueio protege contra versões
  antigas legítimas, não contra adulteração.
- **Exclusões não são bloqueadas:** uma exclusão não envia dados, então as regras
  não conseguem ver o build. Um app antigo ainda pode excluir tarefas, listas e
  itens que já podia excluir.
- **Leituras não são bloqueadas:** um app antigo continua lendo os dados.
- **Somente dados de casa:** coleções financeiras e as demais não são cobertas
  (a matriz financeira não foi alterada).
- **Atualização parcial:** um `update` que não envia `clientBuild` mantém o valor
  gravado. O app antigo sempre regrava o documento inteiro (`set`), então é
  recusado; o app novo sempre envia o valor atual.
- **Custo:** cada escrita de casa faz até 1 `exists` + 1 `get` extra em
  `appConfig/minimumVersion` (cobrados como leitura, contam no limite de
  acessos por requisição das regras).

## Como operar

Pré-requisito: confirmar quais regras estão publicadas (seção final).

1. **Publicar o app novo** (com `kOrbitClientBuild = 2`) e esperar a adoção.
   O app novo funciona com as regras atuais e com as novas.
2. **Publicar `firestore.rules.transitional`** (somente com aprovação explícita).
   Ela aceita os horários locais antigos e UTC, e aplica todas as demais
   proteções da 1B. Sem `appConfig/minimumVersion`, o app antigo continua
   funcionando.
3. **Acompanhar por 2 a 4 semanas** as escritas negadas no Cloud Monitoring
   (métrica de avaliações das regras com resultado `DENY`) e os erros do app.
4. **Ativar o bloqueio:** no console do Firebase, em Firestore, criar
   `appConfig/minimumVersion` com o campo `minBuild` (número) igual ao build do
   app novo (hoje `2`). A partir desse momento, builds antigos são recusados e o
   app novo mostra a tela só para quem estiver abaixo.
5. **Publicar `firestore.rules.proposed`** (estrita: só horários UTC com `Z`).
6. **Em cada nova versão que precise bloquear a anterior:** aumentar
   `kOrbitClientBuild`, publicar o app, esperar a adoção e só então aumentar
   `minBuild`.

**Ordem que nunca deve ser invertida:** o app novo precisa estar instalado
antes de `minBuild` subir; caso contrário, os próprios usuários atualizados
ficariam bloqueados se o build deles for menor.

## Reversão

- Para desbloquear imediatamente: apagar `appConfig/minimumVersion` ou baixar
  `minBuild`. O efeito nas regras e na tela é imediato.
- Para voltar as regras: o console do Firestore guarda o histórico de versões
  publicadas; guarde também o texto das regras em uso antes de cada publicação.

## Como confirmar as regras em produção (sem publicar nada)

Projeto real: `saturnduospend` (`android/app/google-services.json` e
`lib/firebase_options.dart`). O `.firebaserc` aponta só para o projeto de
emulador `demo-orbit-security`.

1. Console do Firebase → projeto `saturnduospend` → Firestore → Regras.
2. Ver a data e o histórico da versão publicada.
3. Procurar no texto:
   - `canWriteResetPilotScope` → regras de baseline (`firestore.rules.test`);
   - `householdUtcTimestamp` e `householdClientAllowed` → regras da 1B;
   - `Transitional: the trailing Z is optional` → variante de transição.
4. Usar o Playground de regras para simular uma escrita em `household_tasks`
   com `updatedAt` sem `Z` e sem `clientBuild`, e ver o resultado.

## Testes

- Regras (`npm run test:proposed` em `firestore-security-tests`, só no emulador):
  - `1B minimum version gate refuses household writes from older builds`
  - `TR-03 the minimum version gate blocks pre-1B builds once configured`
- Flutter: `test/minimum_version_gate_test.dart`.
