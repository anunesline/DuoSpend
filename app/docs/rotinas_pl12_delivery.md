# Rotinas / PL12 — entrega para reteste

Data: 03/10/2026. Implementação local, sem commit/push/merge. **Não aprovado: depende de QA no Galaxy S20.**

O escopo desta execução é o último briefing de reconstrução de Rotinas. Reset Solo e PL11 não foram retomados. O worktree já continha muitas alterações; elas foram preservadas. O diff contra HEAD inclui trabalho anterior e não deve ser interpretado como a lista desta entrega.

## 1. Arquitetura encontrada

- `HouseholdRoutinesHubPage`: entrada principal, navegação global, acesso a tarefas/rotinas e listas.
- `HouseholdRoutinesPage`: apresentação das ocorrências, editor de tarefa, acesso ao editor de rotina, ações e agrupamentos.
- `HouseholdTaskDetailPage`: atributos e acompanhamento da tarefa, editar/cancelar/lembrete.
- `CreateHouseholdRoutinePage`, `HouseholdListsPage` e `HouseholdListDetailPage`: fluxos existentes, reutilizados.
- `HouseholdRoutinesController`: carrega escopos, consulta perfis e coordena repositories, serviço de sequência e lembretes.
- `HouseholdTask`: contexto, responsável opcional, prazo, status, recorrência em dias, lista/categoria, lembrete e vínculos de sequência. `HouseholdRoutine`: definição de etapas, intervalos e repetição.
- Repositories Firestore separados para tarefas, rotinas e listas; serviço de sequência já cria a próxima etapa ao concluir a anterior. Lembretes usam repository híbrido/local e fluxo remoto existente.
- Solo é `user:<uid>`; Nós é o escopo canônico dos membros, independente da carteira financeira. Responsável não equivale a autor. Não há campo de autoria/permissão de exclusão compartilhada na definição da rotina.

## 2. Diferenças principais em relação ao mockup

A tela anterior se apresentava como Tarefas, com um grande card de criação e pouca prioridade para o conteúdo. O controle “Ordenar” abria conteúdo adicional, não uma ordenação real. A navegação destacava Início.

A referência oferece um hub compacto, abas, resumo em três cards, listas agrupadas, criação secundária e detalhe legível. Essas relações foram usadas como direção, preservando os tokens reais do Orbit. O FAB verde da Home foi mantido, embora o mockup o desenhe roxo.

Somente o mockup anexado pôde ser identificado nesta execução; não foi possível fazer comparação direta com o segundo print real do Galaxy S20 mencionado no briefing. As evidências de implementação são capturas de widgets Flutter, não capturas do aparelho.

## 3–4. Reapresentação e decisões estruturais

- Header “Rotinas”; ação compacta “Nova”.
- Abas “Minhas”, “Compartilhadas” e “Listas”. Minhas significa espaço pessoal por `scopeId`, não “qualquer tarefa atribuída a mim”. Compartilhadas inclui o contexto conjunto, inclusive tarefas atribuídas ao outro membro.
- Listas mantém a visão existente dos escopos carregados, sem novo filtro de autoria.
- Resumo Hoje/Atrasadas/Concluídas preserva os critérios existentes, aplicado ao escopo exibido.
- Conteúdo do dia, atrasadas, próximas/sem horário, sequências e conclusões recentes ficam na rolagem principal.
- Sequências exibem as etapas reais e a ocorrência pendente disponível. Nenhuma etapa fictícia é criada para preencher a UI.
- Linhas compactas com categoria/horário, status, indicadores reais de recorrência/lista/sequência, menu e conclusão.
- Detalhe com header de bounds válidos, tipografia e agrupamentos consistentes.
- Tela de tarefas permanece montada ao abrir Listas. Trocas de aba não recarregam o mesmo conjunto de escopos durante o build.
- Trocar para Pessoal no editor usa o escopo pessoal canônico, mesmo vindo de Compartilhadas. Sem parceiro, criar na aba Compartilhadas informa a indisponibilidade, sem gravar silenciosamente em Solo.

## 5. PL12 — causa e correção

O `PopupMenuButton.constraints` da linha recebia dimensões de um trigger estreito (27 × 40), mas essa propriedade restringe o **menu**, não o botão. O detalhe também posicionava um controle de 48 px em um header que não continha completamente seus bounds.

Foi introduzido `RoutinesContextMenu`: ancoragem nativa, posição abaixo do trigger, largura do popup limitada pela viewport e área padrão de toque de 48 px. A mesma solução atende tarefas e rotinas. No detalhe, um Row substitui o posicionamento que extrapolava o header. Não há coordenada específica para Galaxy S20.

## 6–7. Exclusão: contrato e comportamento Solo/Nós

| Entidade | Autorização aplicada | Efeito |
| --- | --- | --- |
| Tarefa Solo | Proprietário do escopo pessoal | Confirmação; cancela lembretes locais da tarefa; remove seu registro pelo mecanismo existente. |
| Tarefa Nós | Membro do escopo compartilhado, conforme política cliente preexistente | Confirmação; remove a tarefa compartilhada para os membros. Não depende de ser seu responsável. |
| Rotina Solo | Proprietário exato do escopo pessoal | Confirmação; cancela lembretes locais das ocorrências vinculadas ao mesmo escopo; cancela pendências pelo serviço existente; remove a definição; preserva registros históricos. |
| Rotina Nós | Não há contrato de autoria/autorização suficiente | Exclusão não oferecida nem autorizada pelo controller. Edição/início existentes permanecem. |

Não havia método de exclusão de definição de rotina no repository. Foi acrescentada uma única operação específica e coordenada pelo controller; nenhum segundo mecanismo de exclusão de tarefa foi criado.

A autorização é revalidada no registro persistido antes de excluir, inclusive diante de uma UI desatualizada. Retry sequencial é seguro. A operação de rotina não é uma transação atômica: uma falha intermediária pode deixar algumas ocorrências/lembretes já cancelados e a definição ainda existente; há erro visível e possibilidade de repetir, sem rollback.

O cancelamento local cobre tanto o ID automático quanto lembretes manuais identificados pelo payload exato `household_task:<id>`, sem cancelar outras tarefas. Vale para o aparelho atual. Não revoga push já entregue nem agendamento local de outro aparelho. O Worker existente não oferece revogação.

FakeFirestore valida lógica cliente, não regras Firestore implantadas; estas não foram alteradas nem validadas remotamente. Preservar histórico refere-se à exclusão da rotina; excluir explicitamente uma tarefa continua removendo o registro dela.

## 8–9. Navegação e FAB

A navegação só distinguia `financeActive`; Início ficava ativo quando Finanças não estava. Foi adicionado o sinal opcional `routinesActive`, habilitado pelo hub. Início deixa de estar ativo nesse caso. Os defaults usados por Home/Finanças permanecem.

Rotinas usa `OrbitHomeNavigation`, que instancia literalmente `OrbitHomeCreateButton`. Não há FAB duplicado ou redesenhado: geometria 58 × 58, gradiente, ícone, Material/InkWell, semântica, encaixe e callback global foram preservados. **+ continua Nova Transação.**

## 10. Localização das ações

- Rotinas → **Nova**, ou ⋮ do header → **Criar em Rotinas**.
- Sheet: **Nova tarefa**, **Nova lista**, **Criar rotina**, **Lembrar parceiro**, **Lista de compras** (atalho para tipo já existente).
- Lembrar parceiro leva às compartilhadas e orienta abrir a tarefa; o envio continua no fluxo existente do item/detalhe, com suas regras.
- Item tarefa → ⋮ → editar, cancelar, lembrete e excluir conforme estado/permissão; toque na linha abre detalhe; controle lateral conclui.
- Sequência → ⋮ → editar, iniciar e excluir quando Solo autorizado.
- Listas → detalhe/edição/itens pelos fluxos existentes.
- Header ⋮ → Atualizar; pull-to-refresh mantido.

## 11. Deliberadamente não implementado

Busca nova, ordenação nova, agenda/Google Calendar, entidades financeiras novas, valores financeiros fictícios nas tarefas, estados/contadores fictícios, recorrência mensal/anual nova, política “todos precisam concluir”, responsável coletivo com nova regra, cronômetro de sequência, permissões novas para apagar rotina compartilhada e avatares inventados. Vínculos financeiros existentes das listas e comportamento de recorrência/sequência foram preservados, não expandidos.

## 12. Arquivos tocados nesta execução

### Produção

- [household_routines_hub_page.dart](C:/Users/anune/Desktop/ALINE/ANUNES/Saturn/APP/DuoSpend/app/lib/features/household_routines/presentation/pages/household_routines_hub_page.dart): hub, abas e ações.
- [household_routines_page.dart](C:/Users/anune/Desktop/ALINE/ANUNES/Saturn/APP/DuoSpend/app/lib/features/household_routines/presentation/pages/household_routines_page.dart): hierarquia, agrupamentos, menus e confirmações.
- [household_task_detail_page.dart](C:/Users/anune/Desktop/ALINE/ANUNES/Saturn/APP/DuoSpend/app/lib/features/household_routines/presentation/pages/household_task_detail_page.dart): detalhe, menu e exclusão.
- [routines_context_menu.dart](C:/Users/anune/Desktop/ALINE/ANUNES/Saturn/APP/DuoSpend/app/lib/features/household_routines/presentation/widgets/routines_context_menu.dart): novo popup responsivo reutilizado.
- [household_routines_controller.dart](C:/Users/anune/Desktop/ALINE/ANUNES/Saturn/APP/DuoSpend/app/lib/features/household_routines/presentation/controllers/household_routines_controller.dart): permissões/revalidação e exclusão.
- [household_routine_repository.dart](C:/Users/anune/Desktop/ALINE/ANUNES/Saturn/APP/DuoSpend/app/lib/features/household_routines/domain/repositories/household_routine_repository.dart): contrato de remoção de definição.
- [firestore_household_routine_repository.dart](C:/Users/anune/Desktop/ALINE/ANUNES/Saturn/APP/DuoSpend/app/lib/features/household_routines/data/repositories/firestore_household_routine_repository.dart): remoção de um documento de rotina.
- [hybrid_household_task_reminder_repository.dart](C:/Users/anune/Desktop/ALINE/ANUNES/Saturn/APP/DuoSpend/app/lib/features/household_routines/data/repositories/hybrid_household_task_reminder_repository.dart): delegação do cancelamento local.
- [local_reminder_notification_service.dart](C:/Users/anune/Desktop/ALINE/ANUNES/Saturn/APP/DuoSpend/app/lib/core/notifications/local_reminder_notification_service.dart): cancelamento por payload exato.
- [orbit_home_chrome.dart](C:/Users/anune/Desktop/ALINE/ANUNES/Saturn/APP/DuoSpend/app/lib/features/home/presentation/widgets/orbit_home_chrome.dart): somente selected state opcional para Rotinas; FAB preservado.

### Testes

- [household_routines_hub_test.dart](C:/Users/anune/Desktop/ALINE/ANUNES/Saturn/APP/DuoSpend/app/test/household_routines_hub_test.dart)
- [household_task_detail_page_test.dart](C:/Users/anune/Desktop/ALINE/ANUNES/Saturn/APP/DuoSpend/app/test/household_task_detail_page_test.dart)
- [household_deletion_test.dart](C:/Users/anune/Desktop/ALINE/ANUNES/Saturn/APP/DuoSpend/app/test/household_deletion_test.dart)
- [orbit_navigation_routines_test.dart](C:/Users/anune/Desktop/ALINE/ANUNES/Saturn/APP/DuoSpend/app/test/orbit_navigation_routines_test.dart)
- [household_routine_service_test.dart](C:/Users/anune/Desktop/ALINE/ANUNES/Saturn/APP/DuoSpend/app/test/household_routine_service_test.dart)
- [household_closeout_test.dart](C:/Users/anune/Desktop/ALINE/ANUNES/Saturn/APP/DuoSpend/app/test/household_closeout_test.dart)

Os quatro primeiros são novos. Nos dois existentes, fakes foram adaptados ao método de repository; o closeout recebeu injeção de UserRepository com FakeFirestore para não depender de Firebase real. Formatação restrita aos arquivos tocados.

Relatórios novos: este arquivo e [design-qa.md](C:/Users/anune/Desktop/ALINE/ANUNES/Saturn/APP/DuoSpend/app/design-qa.md). Capturas locais geradas em `build/rotinas-qa/` (artefatos de teste).

## 13. Validação

- `dart format`: executado em 16 arquivos Dart do escopo.
- `git diff --check`: passou (avisos de conversão LF/CRLF no worktree, sem erro de whitespace).
- Análise estática focada: saída 0, sem erros/warnings. Dois infos preexistentes: cascade no controller e chaves de if no teste do serviço. A primeira tentativa usou uma opção não suportada pelo SDK; foi repetida sem a opção e concluída.
- Suíte ampliada: **78 passaram / 1 falhou** em 10 arquivos. A falha é o agendamento da primeira ocorrência, detalhado abaixo. Não foi removida, ignorada ou convertida em sucesso.
- Suíte nova de regressão: **31 testes passaram**, incluindo a última correção de legibilidade e novas capturas.
- Capturas Flutter 360 × 800 lógicos, saída 720 × 1600, e testes de menus em 320/360 com escala de texto 1,0/1,6. Sem teste no aparelho nesta execução.
- Não houve execução da suíte global, build APK, implantação Firestore/Worker ou `flutter run` em dispositivo.

Cobertura nova: isolamento das abas por scope; criação e troca de contexto; indisponibilidade compartilhada sem parceiro; menus de tarefa/rotina/detalhe dentro da viewport; cancelamento/confirmar exclusão; erros; autorização Solo/Nós e revalidação; histórico e preservação de outras rotinas/escopos; idempotência; cancelamento preciso dos lembretes; selected state e geometria/toques/callbacks do FAB.

A suíte ampliada incluiu também `household_routine_service_test`, `household_closeout_test`, `household_task_reminder_service_test`, `hybrid_household_task_reminder_repository_test`, `household_lists_test` e `household_list_authorship_test`.

## 14. Achados fora do escopo, não corrigidos

1. **Primeira ocorrência sem lembrete automático:** o teste existente “primeira ocorrência da rotina usa o horário escolhido e agenda lembrete” falha em `reminders.scheduled.single`. `createRoutine/startRoutine` cria/persiste a ocorrência mas não chama o agendamento. Confirmado também no HEAD; não causado pela reconstrução. Não foi alterada a regra para fazer o teste passar.
2. **IA com Início selecionado:** usa defaults da navegação e compartilha a causa encontrada em Rotinas. Nenhuma correção em IA.
3. **Sobreposição entre agrupamentos ao navegar dias:** ocorrência pode aparecer no bloco do dia selecionado e em Próximas/Atrasadas/Concluídas, porque os grupos secundários seguem “hoje”. A mesma lógica já existia; critérios não foram reescritos.

## Reteste Galaxy S20

Executar `flutter run` a partir do diretório app. Verificar:

1. Entrar em Rotinas; conferir selected state e + abrindo Nova Transação.
2. Minhas/Compartilhadas/Listas com dados reais, inclusive tarefas do parceiro.
3. Abrir menus no último item à direita, no detalhe e na sequência; repetir com fonte ampliada.
4. Abrir todos os atalhos de Nova; voltar sem perda de navegação.
5. Criar/editar/concluir tarefa e iniciar sequência, sem misturar escopos.
6. Cancelar e confirmar exclusão de tarefa; conferir o outro membro quando compartilhada.
7. Excluir rotina Solo com pendências, concluídas e lembretes locais; conferir histórico, outras rotinas e ausência da definição após reload.
8. Confirmar que rotina compartilhada não oferece exclusão; editar/iniciar permanecem.
9. Conferir teclado, rolagem, safe areas e dimensões físicas do S20.

O bug de agendamento inicial permanece explicitamente pendente. **Rotinas/PL12 só pode ser aprovado após novo QA no aparelho.**
