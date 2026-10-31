# Detalhe Rico — fechamento da correção

Data: 05/10/2026. Worktree preservado; sem commit, push, merge, reset, clean, stash ou descarte. Este relatório cobre a correção de navegação/apresentação e seu fechamento, não as demais alterações locais anteriores.

## Resultado consolidado

| Grupo | Aprovados / executados |
| --- | --- |
| Testes anteriores do bloco | 61/61 |
| Novas regressões desta correção | 16/16 |
| Regressões relacionadas à extração das ações | 7/8 |
| Total, sem contar repetições | **84/85** |

Nenhum teste ignorado. A suíte completa terminou com código 1 por uma falha real na cobertura adicional de recorrência. Não é uma aprovação integral da suíte.

Distribuição dos 61 anteriores: controller 17, loader 11, persistência 8, página de consumo 7, detalhe rico 6, handoff 8 e isolamento de consumo 4. Os 16 novos estão em `test/purchase_detail_navigation_test.dart`. As oito regressões relacionadas são cinco de edição recorrente e três de apresentação do estado financeiro.

Evidência por teste: `build/purchase-detail-qa/final-tests.jsonl`. Contagens: `build/purchase-detail-qa/test-counts.json`. O log intermediário `$null`, criado na primeira execução, permanece preservado no worktree.

## Falha restante

`test/recurring_edit_scope_test.dart`: **ocorrência posterior já efetivada não é duplicada pela nova série**.

Após editar outubro com “Esta e as próximas”, o fixture encontra dois registros datados de novembro, quando espera somente a ocorrência já efetivada. Esperado: comprimento 1; encontrado: comprimento 2. O caminho pertence a `TransactionMaintenanceService.updateRecurringOccurrence`, que não foi alterado por esta correção. A montagem do fixture foi corrigida para injetar os repositórios falsos também no `BalanceSettlementSynchronizer`; assim quatro testes passaram e a falha funcional restante ficou exposta.

Não foi alterada a regra de recorrência nem a expectativa do teste para forçar aprovação, respeitando o limite de não mudar regras financeiras.

## Navegação final

- Histórico → Purchase válida, autorizada e com itens → **Detalhes da compra**, diretamente, sem `TransactionDetailPage` intermediária. Voltar retorna ao Histórico em um passo.
- Receita, compra ausente/inválida, escopo divergente, parcela sem grupo identificável e compra sem itens → detalhe comum.
- Menu ⋮ do detalhe rico expõe Editar transação e Excluir transação. Os diálogos, confirmações, escolha de escopo recorrente e chamadas financeiras existentes foram extraídos para uma implementação compartilhada; nenhuma regra financeira foi reimplementada.
- Resumo, Consumo por item e Visão total continuam disponíveis. O rascunho e os 26 itens permanecem acessíveis; salvar mantém a persistência existente.

## Bugs e correções deste trabalho

1. Abertura obrigatória da tela antiga: resolução da Purchase antes de navegar no Histórico.
2. Exposição do ID da carteira: apresentação recebe o nome amigável resolvido pelo loader; omite dado indisponível.
3. Compra legada atual omitida da consulta geral: se ausente, releitura autorizada da compra pelo ID/carteira/escopo exatos; inclusão somente com escopo persistido compatível, seguida do filtro de período. Sem inserir rascunho, duplicar a compra ou modificar a persistência.
4. Dashboard desatualizado após salvar consumo: consulta recarregada após sucesso da gravação, mantendo os cálculos e o período selecionado.
5. Header retirando espaço da lista em largura pequena/texto ampliado: header e abas integrados à rolagem do conteúdo; a cobertura acessa e salva o item 26.
6. Tipografia sem herança explícita do tema em partes do consumo/seletor/período: aplicação da tipografia existente do tema. As capturas atualizadas mostram os textos legíveis.
7. Fechamento: injeção incompleta de dependências no fixture de recorrência corrigida; erro de sintaxe deixado no ajuste de lint do teste novo corrigido. Nenhuma alteração adicional de design nesta retomada.

## Arquivos desta correção

Alterados, incluindo arquivos que já estavam não rastreados antes deste trabalho:

- `lib/features/transactions/presentation/pages/history_page.dart`
- `lib/features/transactions/presentation/pages/transaction_detail_page.dart`
- `lib/features/transactions/presentation/pages/purchase_detail_page.dart`
- `lib/features/consumption/application/purchase_consumption_loader.dart`
- `lib/features/consumption/presentation/pages/purchase_consumption_page.dart`
- `test/purchase_detail_rich_test.dart`
- `test/recurring_edit_scope_test.dart` — somente dependências do fixture e formatação.

Criados neste trabalho:

- `lib/features/transactions/presentation/pages/transaction_detail_actions.dart`
- `test/purchase_detail_navigation_test.dart`
- `docs/purchase_detail_closure.md`

Não foram alterados SEC01/Firestore Rules, QR/OCR/NFC-e, repositório de Purchase, controller de consumo, cálculos financeiros ou outros módulos nesta correção.

## Validação estática e visual

- Análise focada nos nove arquivos Dart: **zero erros e zero warnings**; um aviso informativo preexistente `unnecessary_underscores` em `history_page.dart`, preservado. Execução com `--no-fatal-infos`, código 0.
- Verificação final de formatação: nove arquivos, **zero mudanças pendentes**. Formatação aplicada somente aos três arquivos que precisavam dela no fechamento.
- `git diff --check`: código 0.
- Capturas de widget-test em 360×800 lógicos, exportadas em 720×1600, com fixtures e fontes Roboto/MaterialIcons. Resumo, consumo, seletor e dashboard revistos; sem nova regressão evidente de sobreposição ou texto ilegível nas capturas atualizadas. As capturas antigas dos estados vazios ainda contêm a fonte de teste em parte do seletor de período; seu comportamento passou nos testes e a mesma tipografia foi verificada na captura atualizada do dashboard.
- Capturas em `C:/Users/anune/.codex/visualizations/2026/10/05/01a10a26-933b-7432-b925-faedd267374d/purchase-detail/`: `summary.png`, `consumption.png`, `selector.png`, `total.png`, `total-empty.png` e `total-unassigned.png`.
- O fixture visual abre a página como rota inicial e por isso não exibe o botão Voltar. O caminho real pelo Histórico e o retorno em um passo foram verificados no teste de navegação.
- As capturas usam fixtures; não comprovam o estado persistido da compra “Teste” do aparelho. O caso de omissão foi reproduzido com armazenamento falso, sem acesso ou modificação dos dados reais.

**Fidelidade visual não aprovada. O próximo passo continua sendo QA manual da Aline no Galaxy S20.** Não foi realizada nova rodada de redesign no fechamento.
