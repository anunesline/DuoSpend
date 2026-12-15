# Orbit — ledger financeiro, Fase 2

## Implementado

- `amendSettledTransaction` é o comando versionado para emendar transações
  liquidadas por carteira, com `commandId` global, `expectedRevision` e
  idempotência por fingerprint do payload.
- O commit registra a projeção seguinte da transação, a revisão, autor e data;
  cria uma operação append-only com estados financeiro anterior e posterior,
  efeitos em centavos, motivo obrigatório e referências do comando.
- Alteração de valor, pagador, origem e meio é uma unidade atômica. Neste
  recorte, somente instrumentos de carteira são aceitos; transições de cartão
  continuam explicitamente bloqueadas até o fluxo próprio de fatura/charge.
- Dados legados sem `wallet-impact` aceitam somente emenda cadastral; qualquer
  alteração financeira continua bloqueada. O endpoint antigo foi aposentado em
  modo fail-closed para não criar correções de chave fixa fora do ledger.
- O estorno consulta a operação da revisão financeira corrente, em vez de
  comparar somente o impacto inicial; assim, compensa o efeito líquido vigente
  sem alterar o histórico das emendas.
- Carteira compartilhada recebe `reconciliationStatus=pending` e uma entrada
  rastreável em `settlementReconciliations`; o Flutter interrompe o fluxo com
  erro explícito, sem apresentá-la como acerto definitivo. Carteira individual
  recebe `notRequired`.
- O Flutter persiste o comando financeiro pendente antes da chamada. Um retry,
  inclusive após reiniciar o app, reutiliza o mesmo `commandId` apenas para a
  mesma transação, alteração e motivo; uma nova intenção recebe outro comando.

## Validação desta fase

- A suíte unitária do ledger passou: 6/6.
- O Emulator isolado do projeto `demo-orbit-security` passou 22/22 cenários,
  incluindo valor, troca de origem, retry/conflito, legado, reconciliação
  pendente, motivo obrigatório e estorno após emenda.
- `flutter analyze` focalizado concluiu sem erros; os testes focados de modelo
  e manutenção de carteira passaram: 14/14.

## Pendente

- Implementar o reconciliador idempotente de acertos para que uma revisão
  compartilhada saia de `pending` para `applied` ou `failed`.
- Evoluir fluxos próprios de cartão/fatura, reabertura e crédito sem reutilizar
  este comando de carteira.
