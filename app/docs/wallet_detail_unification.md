# Unificação do detalhe de conta/carteira

## Auditoria da navegação

Referência da auditoria: branch `orbit-fixes-ui-audit`, HEAD
`95878a4f02023eabe85194e4ba8aba3ddd517305`. Os números abaixo referem-se a
esse estado anterior à implementação.

| Entrada | Caminho existente | Contexto financeiro |
| --- | --- | --- |
| Home → Saldo disponível | `orbit_home_content.dart:223` → `HomePage._openSelectedWallet` (`home_page.dart:543`) → `WalletDetailsPage` (`home_page.dart:555`) | `HomeController.wallet`, obtido de `WalletContext.selectedWallet` |
| Home → seletor de carteiras | `HomePage._openWalletSelector` → seleção → `WalletDetailsPage` (`home_page.dart:781`) | Carteira escolhida no seletor |
| Finanças → Contas e carteiras → conta | `FinancesPage._accounts` (`finances_page.dart:70`) → `AccountsPage._detail` (`accounts_page.dart:75`) → `AccountDetailPage` | A própria conta tocada na lista |

Os caminhos de apresentação ficam em `lib/features/home/presentation`,
`lib/features/finances/presentation` e `lib/features/wallet/presentation`.

A tela rica é `WalletDetailsPage`. Seu construtor já exige `WalletModel wallet`
(`wallet_details_page.dart:30-46`), e o estado lê a carteira do seu
`WalletDetailsController` (`:58-71`). Portanto, a divergência de navegação não
exige uma terceira tela nem alteração dos IDs financeiros.

### Como a Home escolhe a principal

`HomeController.loadHome` carrega as carteiras e chama
`WalletRepository.getHomeWallet` (`home_controller.dart:258-278`). Esse método
consulta `users/{uid}.primaryWalletId` e restringe a seleção às carteiras do
proprietário (`wallet_repository.dart:73-84`).

`resolvePrimaryAccount` (`wallet_model.dart:321-333`) considera somente
carteiras individuais ativas. A preferência válida vence; o fallback é a mais
antiga, com desempate pelo ID. Em Solo, `_resolveSelectedWallet` retoma essa
principal; no modo Nós, preserva o escopo compartilhado existente
(`home_controller.dart:692-725`). O saldo da Home abre esse contexto já
resolvido, sem reinterpretar o ID legado `principal`.

### Dependências da tela antiga

A busca em `lib` e `test` encontrou apenas `AccountsPage._detail` como chamador
de `AccountDetailPage`. O arquivo também declara `AccountMovement` e
`AccountOperationPage`, usados internamente pela tela antiga. A página de
formulário e vínculo (`AccountFormPage` e `LinkAccountCardsPage`) fica em outro
arquivo; o fluxo de criação de conta também usa o vínculo de cartões.

O teste `test/features/finances/finances_navigation_test.dart` espera a tela
antiga, abre seu botão Editar e verifica a volta ao hub pela navegação
persistente. Essa expectativa precisa acompanhar a decisão de superfície
canônica; não prova a inexistência de diferenças funcionais entre as telas.

## Funcionalidades exclusivas encontradas antes da decisão de migração

| Funcionalidade da tela antiga | Evidência no estado auditado | Situação na tela rica auditada |
| --- | --- | --- |
| Transferência entre contas próprias e registro de depósito | `account_detail_page.dart:217-231`, `:582-603`, com `FinancialAccountsRepository.transfer/deposit` | Transferir e Depositar apenas exibem mensagem de indisponibilidade (`wallet_details_page.dart:594-604`) |
| Editar cadastro e arquivar conta | `account_detail_page.dart:131-143`; arquivamento em `account_form_page.dart:131-158` | Sem ação de edição do cadastro |
| Usar como principal | `account_detail_page.dart:160-165`, `:201` | Ausente |
| Reativar conta arquivada | `account_detail_page.dart:171-175`, `:202-203` | Ausente |
| Vincular cartão existente à conta | `account_detail_page.dart:166-169`, `:186-197` | Abre gerenciamento de cartões; não oferece a mesma ação específica |
| Banco, titular, chave PIX e status da conta | `account_detail_page.dart:473-481` | Informações da carteira mostram nome, escopo individual/compartilhado e participantes (`wallet_details_page.dart:200-230`) |
| Transferências e pagamentos de fatura no extrato antigo | `account_detail_page.dart:69-110` | A carga rica auditada contém transações, cartões vinculados, suas faturas e metas; não carrega `loadTransfers` |

Na tela antiga, os pagamentos de fatura são incluídos quando
`invoice.paymentWalletId == account.id`, mesmo se o cartão tiver sido
desvinculado depois (`account_detail_page.dart:92-107`). Essa diferença não
deve ser confundida com uma autorização para reformular o histórico global.

## Decisão de escopo desta execução

- Usar a experiência rica como destino do item de conta/carteira em Finanças,
  com a entidade selecionada como contexto explícito.
- Preservar a resolução da principal e o comportamento existente da Home.
- Preservar o arquivo antigo. Não copiar nem migrar automaticamente as
  funcionalidades exclusivas acima. Com o redirecionamento, elas deixam de
  ser acessíveis por esse antigo detalhe; o código permanece disponível para
  uma decisão de migração específica.
- Não migrar, duplicar ou reinterpretar dados, IDs e vínculos financeiros.
- Manter a aba Transações da carteira limitada àquela carteira.
- Manter fora deste trabalho o histórico global de Finanças, PIX/agendamento,
  datas de efetivação, edição de transações, rotinas, criação/vínculo de
  cartões e ajustes visuais gerais.

## Implementação

- `openWalletDetails` centraliza somente a navegação para `WalletDetailsPage`.
  Home, seletor da Home e lista de contas usam a mesma função. Não é outra tela.
- A lista envia a conta tocada, a privacidade de valores e a sessão/repositório
  de origem. `WalletDetailsData.load` mantém as consultas por `wallet.id`,
  cartões por `card.walletId`, faturas desses cartões e metas daquela carteira.
  A resolução da principal e as regras financeiras não foram alteradas.
- Os retornos Início/Finanças respeitam a origem da navegação; a seta Voltar
  retorna à lista. Os comportamentos anteriores da entrada pela Home permanecem.
- Nova transação recebe a carteira aberta em um `WalletContext` temporário,
  com essa carteira primeiro na lista de origem financeira e um
  `ConsumerController` independente que reutiliza a persistência existente.
  Isso evita usar o consumidor da principal ou trocar a seleção da Home.
  A inicialização do consumidor ignora respostas após o descarte da rota.
- O resumo recebeu uma correção localizada: os dois percentuais podem quebrar
  linha quando a fonte está ampliada. A falha de overflow já existia na tela
  rica e impedia a cobertura responsiva do novo destino. Não houve redesign.

## Validação

111 casos relevantes aprovados: a execução conjunta teve 108 aprovações e três
falhas de rolagem no teste de navegação; após corrigir o harness para construir
o botão fora da área visível, os seis casos desse arquivo passaram novamente.
Os demais 105 casos da regressão não sofreram alterações posteriores.

Cobertura executada:

```text
test/features/finances
test/features/wallet
test/home_wallet_navigation_test.dart
test/consumer_controller_context_test.dart
test/orbit_home_loading_test.dart
test/orbit_home_overview_test.dart
test/orbit_home_widgets_test.dart
test/shared_home_spending_navigation_test.dart
test/wallet_context_test.dart
test/financial_operations_repository_test.dart
test/financial_calendar_today_projection_test.dart
test/credit_card_detail_test.dart
test/credit_cards_page_test.dart
```

Os testes novos usam documentos no FakeFirestore e os repositórios/loader reais:
principal moderna e legada; abertura A/B pela lista; isolamento de transações,
saldos, projeções, categorias, cartões/faturas, metas e próximas movimentações;
refresh sem trocar a carteira; ausência de migração/duplicação; consumidor
contextual e descarte durante carregamento. A navegação foi testada em larguras
320/360/412 e fontes 1.0/1.6, além da cobertura existente da carteira.

Limite da prova da Home: o teste compõe `HomeController.loadHome`,
`OrbitHomeContent` e a mesma função de navegação usada em produção. Não monta
toda a `HomePage` nem representa QA em aparelho físico. A captura visual
`wallet_visual_capture_test.dart` não foi executada nesta validação.

A análise estática dos 11 arquivos Dart envolvidos não encontrou erros.
Reportou dois warnings preexistentes na Home (`_openCoupleSettings` e `scopeId`
sem uso) e sete infos de estilo em linhas preexistentes. `git diff --check`
passou. O SDK exigiu acesso à configuração local de Dart fora do sandbox.

O HEAD permanece `95878a4f02023eabe85194e4ba8aba3ddd517305`, na branch
`orbit-fixes-ui-audit`. Sem commit, push, merge, restauração de stash ou alteração
de dados reais.
