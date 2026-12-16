# A02 — Roteiro de validação em Android físico

Status em 2026-12-15: **não executado em aparelho físico.** Todas as rodadas
Android registradas até hoje (ver `orbit_firebase_security_stage2.md`, seção
A02) rodaram no AVD `Galaxy` (`emulator-5554`, `ro.kernel.qemu=1`). Nenhum
aparelho físico estava conectado nesta data (`adb devices -l` listou só o AVD).
Este roteiro só pode ser marcado como aprovado com a evidência pedida no fim,
coletada num aparelho físico real (por exemplo, o Galaxy S20).

## Regras de segurança da rodada

- Usar **somente** o projeto de emulador `demo-orbit-security`. Nunca apontar
  o APK de teste para `saturnduospend` (produção).
- Nada é publicado: sem `firebase deploy`, sem mudança no console.
- O APK de teste é construído com `--dart-define=ORBIT_EMULATOR_ONLY=true`,
  o que remove o `FirebaseInitProvider` do manifesto. Conferir antes de instalar.

## Pré-condições

1. Aparelho físico Android com depuração USB ativada, autorizado no PC
   (`adb devices -l` mostra o número de série com `device`, sem `emulator-`).
2. Aparelho e PC na mesma rede, ou túnel USB:
   - **Túnel USB (recomendado):** `adb reverse tcp:9099 tcp:9099`,
     `adb reverse tcp:8080 tcp:8080`, `adb reverse tcp:5001 tcp:5001`.
     Nesse caso o app deve usar `127.0.0.1`. Hoje
     `integration_test/firebase_emulator_bootstrap.dart` usa `10.0.2.2` para
     Android (endereço exclusivo do AVD). **Para o aparelho físico é preciso
     um ajuste pequeno** (por exemplo, um `--dart-define=ORBIT_EMULATOR_HOST`)
     — ver "Pendências para rodar no físico".
3. Emuladores locais (a partir de `app/`, JDK 21+ no processo):
   `node firestore-security-tests/node_modules/firebase-tools/lib/bin/firebase.js emulators:exec --only auth,firestore,functions --config firebase.baseline.json --project demo-orbit-security "<comando>"`
4. Regras carregadas no emulador: `firestore.rules.proposed` (o fixture
   `functions/test/a02-android-fixture.js` carrega e registra o SHA-256).
   Para validar a fase de transição, repetir com `firestore.rules.transitional`.
5. Dois usuários sintéticos (titular e membro) e um externo, criados pelo
   fixture. Build com `kOrbitClientBuild = 2`
   (`lib/core/app_version/client_build.dart`).
6. Documento `appConfig/minimumVersion`: **ausente** na rodada principal;
   presente só no passo de versão mínima.

## Build e instalação

```
flutter build apk --debug -t integration_test/a02_candidate_android_test.dart --dart-define=ORBIT_EMULATOR_ONLY=true
<sdk>/build-tools/37.0.0/aapt.exe dump xmltree build/app/outputs/flutter-apk/app-debug.apk AndroidManifest.xml
```
O manifesto não pode conter `com.google.firebase.provider.FirebaseInitProvider`.
`functions/test/run-a02-android-smoke.js` hoje fixa `emulator-5554` e o AVD
`Galaxy`; para o físico, rodar os mesmos passos com `adb -s <serial>`.

## Passos e resultados esperados

### A. Smoke A02 existente (integration_test/a02_candidate_android_test.dart)
1. Instalar e abrir o APK de teste; acompanhar `adb logcat -s flutter`.
2. Esperado: `All tests passed!`, a linha
   `A02_ANDROID_NAVIGATION_VALIDATED home=true solo=true shared=true finances=true`
   e a linha `A02_ANDROID_VALIDATED ... routines=true lists=true ... cards=true invoices=true invites=true settlements=true`.
3. Os testes de reinício A02 (`a02_*_restart_test.dart`, `a01_process_restart_test.dart`
   apenas como regressão, sem reabrir A01) seguem o mesmo procedimento,
   cada um com seu fixture em `functions/test/`.

### B. Fluxos novos da 1B (manual, no app de teste ou build de homologação apontado para o emulador)
| # | Ação | Esperado | Evidência |
|---|---|---|---|
| B1 | Concluir uma etapa de rotina compartilhada nos dois aparelhos ao mesmo tempo | Uma única próxima etapa | print da lista + documento `household_tasks` |
| B2 | Reabrir a tarefa concluída (menu → Reabrir tarefa → Reabrir) | Tarefa volta a pendente; próxima etapa pendente some; "Histórico de reaberturas" mostra quem reabriu e a conclusão anterior | print do detalhe + `household_task_events/reopen_<id>_1` |
| B3 | Concluir e reabrir de novo | Segundo registro `reopen_<id>_2`; o primeiro não muda | dois documentos de histórico |
| B4 | Reabrir quando a próxima etapa já foi concluída | Recusa: "A próxima etapa desta tarefa já avançou" | print da mensagem |
| B5 | Desmarcar o mesmo item comprado nos dois aparelhos | Um único evento `reverted_<compra>`; o histórico não conta a compra | `household_list_purchase_events` |
| B6 | Registrar compra paga pelo parceiro em carteira compartilhada com item na lista | Item "comprado por" o parceiro; evento `financial:<tx>:<item>` | documentos item/evento + transação |
| B7 | Editar tarefa salva | Contexto aparece fixo ("… · definido na criação") | print do editor |
| B8 | Criar `appConfig/minimumVersion` com `minBuild: 3` no emulador | Tela "Atualize o Orbit" na hora; escritas de casa recusadas (`permission-denied` no logcat) | print + logcat |
| B9 | Apagar `appConfig/minimumVersion` | App volta ao normal sem reinstalar | print |

### C. Reset pessoal (somente emulador, piloto v4)
Não acionar pela tela do app (o reset de produção continua bloqueado). A
prova do backend está em `functions/test/personal-reset-history.e2e.test.js`.

## Evidência obrigatória para marcar como aprovado

- Saída de `adb devices -l` mostrando o **número de série físico** e o modelo.
- `adb -s <serial> shell getprop ro.kernel.qemu` **vazio ou 0** (não emulador)
  e `getprop ro.product.model`.
- SHA-256 do arquivo de regras carregado no emulador, impresso pelo fixture.
- Logcat completo do `flutter` com as linhas `A02_ANDROID_*` e `All tests passed!`.
- Prints dos passos B2, B4, B7 e B8, com data e hora.
- Código de saída 0 do runner.

## Ajustes para aparelho físico (feitos em 2026-12-15)

1. `integration_test/firebase_emulator_bootstrap.dart` aceita
   `--dart-define=ORBIT_EMULATOR_HOST=<host>`. Sem o define, o padrão segue
   `10.0.2.2` no Android (AVD). O projeto continua fixo em
   `demo-orbit-security`, então o ajuste nunca aponta para produção.
   Teste novo em `firebase_emulator_preflight_test.dart`.
2. `functions/test/run-a02-android-smoke.js` aceita `A02_DEVICE_SERIAL`
   (padrão `emulator-5554`). Para `emulator-*` exige o AVD `Galaxy`; para
   outro serial recusa `ro.kernel.qemu=1` (não aceita rotular um emulador
   como físico), imprime `PHYSICAL` e o modelo, faz `adb reverse` das portas
   9099, 8080 e 5001 e testa a Auth em `127.0.0.1`.

Execução no físico:
```
flutter build apk --debug -t integration_test/a02_candidate_android_test.dart --dart-define=ORBIT_EMULATOR_ONLY=true --dart-define=ORBIT_EMULATOR_HOST=127.0.0.1
```
e, a partir de `app/`, com JDK 21+ no processo e `A02_DEVICE_SERIAL=<serial do aparelho>`:
```
node firestore-security-tests/node_modules/firebase-tools/lib/bin/firebase.js emulators:exec --only auth,firestore,functions --config firebase.baseline.json --project demo-orbit-security "node functions/test/a02-android-fixture.js && node functions/test/run-a02-android-smoke.js"
```

## Execuções registradas

- 2026-12-15 ~19:40 — **AVD** `Galaxy`: APK instalado ("Success"); o AVD
  estava degradado ("Can't find service: package") e o app não abriu. Sem
  resultado.
- 2026-12-15 22:55 — **AVD** `Galaxy` (virtual, `ro.kernel.qemu=1`), regras
  `firestore.rules.proposed` SHA-256 `620e783a…`: APK instalado, manifesto sem
  `FirebaseInitProvider`, fases de dados executadas (callables de cartões,
  faturas, acertos, convites e metas chamadas no emulador); o teste **falhou**
  depois de ~5 min na navegação da Home: "Saldo disponível" não apareceu em
  20 s (`a02_candidate_android_test.dart:366`, em `openDetails('principal')`).
  Causa ainda não isolada (pode ser estado da Home no AVD ou mudança recente
  na Home) e precisa de investigação antes de
  repetir. **Não é evidência de aparelho físico.**
- 2026-12-16 — causa da Home parada isolada: o APK de teste usava um App ID
  fictício (`demo-orbit-security-flutter-test`) fora do formato que o SDK
  Android valida, e o transporte nativo de Functions da Home nunca chegava ao
  emulador. Correção só de teste: `integration_test/firebase_emulator_bootstrap.dart`
  usa `1:000000000000:android:0000000000000a02` (projeto demo, nunca
  `saturnduospend`); `waitFor` do teste aceita até 90 s; o runner espera até
  20 min. Nenhum arquivo de `android/`, `google-services.json` ou
  `firebase_options.dart` foi alterado. A injeção de teste na HomePage foi
  desfeita (a HomePage voltou a ser idêntica ao backup).
- 2026-12-16 01:47 — **AVD**: falha transitória antes da Home
  (`cloud_firestore/unavailable` na linha 96 do teste). Repetido.
- 2026-12-16 01:57 — **AVD** `Galaxy` (VIRTUAL, `sdk_gphone16k_x86_64`),
  regras `firestore.rules.proposed` `620e783a…`: **APROVADO**, com
  `A02_ANDROID_NAVIGATION_VALIDATED home=true solo=true shared=true finances=true`
  e `A02_ANDROID_VALIDATED` com as 16 marcas `true`. Callables nativos da Home
  (`listV1SavingsGoals`, `listV1Cards`, `getV1Card`) chegaram ao emulador.
  Log: `docs/rules_review/a02_avd_smoke_run_20261216T0157Z.txt`.
  **Não é evidência de aparelho físico.**
- Aparelho físico: **nenhuma execução**. Nenhum aparelho conectado.
