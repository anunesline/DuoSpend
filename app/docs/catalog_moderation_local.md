# Moderação externa do catálogo — preparação local

Esta etapa não altera `firebase.json`, não faz deploy e não acessa o projeto `saturnduospend`.

## Artefatos

- `functions/index.js`: domínio de materialização, aprovação, vinculação/rejeição e auditoria, com Firestore injetado.
- `functions/package.json`: dependências esperadas para futura execução por Firebase Functions; não foram instaladas.
- `functions/test/moderation.test.js`: testes locais sem credenciais.
- `firestore.rules.proposed`: regras propostas, não implantadas e não substitutas das regras reais.

## Operação externa

Uma ferramenta administrativa autenticada deverá chamar `createModerationService` com Firebase Admin SDK configurado fora do repositório, injetando `auth.verifyIdToken`. A decisão só prossegue quando o token verificado contém o custom claim `admin: true`; UID/e-mail recebido como parâmetro não é aceito. O fluxo é:

1. `materialize(uid, candidateId)` cria ou reutiliza `catalogReviewQueue/{uid}_{candidateId}`.
2. Um administrador revisa os dados de identidade fora do app.
3. `decide` aprova, vincula ou rejeita de forma idempotente e grava auditoria.

O código não aceita credenciais no Flutter. A operação `link` exige produto publicado, e variante publicada quando informada; o destino nunca é sobrescrito com dados do candidato. Ela não deve ser simulada por edição manual no Console.

## Antes de qualquer deploy

Confirmar regras reais, claims administrativas, região/runtime, índices, Emulator Suite, projeto alvo e estratégia de autenticação. Executar testes de regras e concorrência no Emulator. Revisar a operação `approve` para usar IDs validados e detectar barcode conflitante antes de publicar. Instalar as dependências de `functions/package.json` somente em ambiente aprovado.
