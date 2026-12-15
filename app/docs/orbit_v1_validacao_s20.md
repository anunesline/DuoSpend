# Orbit V1 — roteiro de validação no Galaxy S20

A planilha oficial `Orbit_V1_QA_Galaxy_S20` não foi localizada no checkout
nem nas integrações de arquivos disponíveis nesta sessão. Os IDs abaixo são
referências históricas da missão. Seu estado oficial continua não verificado.
Nenhum cenário foi executado no S20 nesta rodada.

Use dois usuários de teste, um em cada aparelho, e um ambiente não produtivo.
Prepare uma carteira individual para cada usuário e uma carteira compartilhada
com ambos. Use valores conhecidos e registre o estado anterior antes de cada
operação financeira. Preserve a identificação da versão testada.

| Área e referências históricas | Criticidade | Pré-condição e passos | Resultado esperado | Evidência |
|---|---|---|---|---|
| Obrigações e recorrências — AG02, AG03, CP03 | Alta | Prepare uma obrigação e uma ocorrência pagável para o dia. Efetive cada uma e reabra a tela. | A operação devida é efetivada uma vez. O saldo, a ocorrência e o histórico concordam. | Antes/depois dos saldos, ocorrência e histórico. |
| Carteiras, pagador e divisão — BG03/04/07/09/10/11, AC01/02 | Alta | Transfira entre contas próprias. Registre uma compra compartilhada com responsabilidades já definidas. Reabra nos dois aparelhos. | A transferência conserva o total. Pagador, origem e responsabilidades persistem e permanecem no escopo correto. | Saldos e detalhes da compra em ambos os aparelhos. |
| Cartões e faturas — CC01B/03/09/12/13/15/16/18/19 | Alta | Prepare compra parcelada e fatura paga em conta de teste. Execute o fluxo de correção autorizado e consulte o histórico. | Preserva o pagamento anterior. Exibe somente o residual e os efeitos previstos pelo contrato, sem duplicar cobranças. | Fatura, parcelas, pagamentos e histórico antes/depois. |
| Orçamento e Home Nós — ORC09/10, H03 e Acerto | Alta | Compare orçamento Solo e Nós. Alterne `Dividir Despesas` em cenário próprio e revise a Home de cada participante. | Cada Home reflete o contexto selecionado. O card Acerto fica oculto quando a divisão é desativada. | Capturas de ambas as Homes e configuração ativa. |
| Compras e consumo — TX05 | Média | Registre compra de teste e edite campos permitidos. Consulte preço, estabelecimento e consumo. Use documento sintético se validar OCR. | Dados permitidos persistem. O consumo permanece no escopo correto e a integração com lista só associa correspondência inequívoca. | Detalhe antes/depois, resultado do OCR e lista. |
| Tarefas, rotinas e listas — TA02/03/06/08/09, RT01/03/07/08, LC01/06 | Alta | Crie itens Solo e Nós, edite os permitidos e reabra nos dois aparelhos. Conclua ou desmarque um item de compra. | Persistência e visibilidade seguem o escopo. Desmarcar preserva o histórico de compra. | Capturas dos dois perfis, lista e histórico. |
| Lembretes — LC09, OS04 | Alta | Atribua tarefa Nós ao outro participante. Envie lembrete autorizado e repita a tentativa após revogação. Teste tarefa Solo separadamente. | Um push chega ao destinatário correto no caso legítimo. Nenhum push para tarefa Solo, escopo incompatível ou acesso revogado. | Resultado no remetente e registros do aparelho destinatário. |
| Metas e calendário — ME02/MT01, RS01 | Alta | Movimente uma meta de teste com ator autorizado e confira os saldos e entradas de calendário aplicáveis. | Movimento e histórico concordam. Rejeições preservam estado e saldo. | Extratos, meta e calendário antes/depois. |
| VR do Matheus e polimento PL01–PL12 | A classificar | Recuperar a definição oficial de cada item antes de testar. Usar contas e dados sintéticos equivalentes. | Critério da planilha oficial ou decisão de produto já registrada. | Linha da planilha, versão e captura de cada caso. |

Antes de consolidar o QA, vincule cada ID à linha vigente da planilha e registre
resultado observado, versão, aparelho, usuário e evidência. Os testes
automatizados de cada módulo servem como regressão técnica. O aceite manual
permanece pendente.

Nesta rodada, a regressão focalizada passou 80/80, incluindo contas, listas,
rotinas, orçamento, reabertura de faturas, detalhes de compras e acesso a metas.
O código da Home condiciona o card Acerto a `divideExpensesEnabled`. Essas
evidências não determinam o estado individual dos IDs históricos sem a fonte QA.

### Cenários complementares desta continuidade

- **Alta — acerto e lote imediato.** Em ambiente de teste, confirme um acerto
  entre duas carteiras privadas chamadas Principal. Depois, registre um lote
  legítimo com o ator como pagador efetivo. Confirme saldos, autoria e histórico
  nos dois aparelhos. Guarde capturas antes e depois e os IDs das operações.
- **Alta — meta.** Com saldo conhecido, tente uma contribuição de zero e uma
  acima do saldo. Depois contribua com um valor válido em centavos. As
  rejeições não podem alterar saldo ou histórico, e o sucesso deve aparecer
  uma única vez. Registre a versão do aplicativo e o estado persistido.
- **Alta — remoção e cartão.** Em dois perfis, abra o histórico de um cartão
  compartilhado. Remova o participante e reabra as telas. O titular deve
  conservar o histórico e o ex-membro deve perder acesso. Registre ambos os
  resultados em separado e não considere um cache visual como autorização.

Esses cenários ainda não foram executados no Galaxy S20.

- **Alta — Q-05, vínculo não comprovado.** Em ambiente sintético, prepare uma
  fatura com uma compra cujo vínculo tem prova e outra cujo caminho é
  desconhecido. Abra o cartão e a fatura como titular. A compra comprovada
  deve abrir normalmente e a outra deve gerar aviso, sem preencher valor ou
  detalhes por aproximação. Registre a captura e os IDs sintéticos.
- **Alta — Q-05, revogação.** Abra o histórico como membro autorizado e repita
  após remoção, com a projeção antiga ainda presente. O backend deve negar
  histórico ao ex-membro. Registre o resultado nos dois aparelhos. A validação
  manual permanece pendente.

- **Alta — Q-05, tentativa de exclusão.** Use cartão sintético com fatura
  ou histórico incompleto. Tente excluí-lo nos perfis de titular e ex-membro.
  Registre a resposta e confirme que cartão, fatura, compras e transações
  permanecem no mesmo estado. Um cartão aparentemente vazio não comprova
  ausência de histórico legado. Pendente de execução no aparelho.

- **Alta — Q-05, histórico volumoso.** Use uma fatura sintética com mais de
  50 cobranças. Compare a lista e a ordem de transações comprovadas com o
  histórico conhecido. Registre latência percebida, erros, omissões e
  duplicações. O Flutter ainda usa a leitura integral. A paginação está
  disponível para validação pelo backend. Pendente no aparelho.

- **Alta — Q-05, retomada de projeção.** Em ambiente sintético, interrompa o
  processamento após confirmar a remoção e antes de atualizar a projeção.
  Verifique a negação para o ex-membro. Execute a recuperação como titular em
  outro processo, confira o acesso do titular e repita a recuperação. Registre
  os resultados antes e depois. Não há acionamento automático pelo Flutter.

- **Alta — Q-05, cadastro backend.** Em ambiente sintético, cadastre cartão de
  crédito e de saldo. Reabra o app, confira titular, modalidade, vínculo
  opcional com carteira e dados do ciclo ou saldo. Tente excluir e confirme
  a mensagem de bloqueio. Desative e confira o histórico. Pendente no S20.

- **Alta — Q-05, estado do cartão.** Em ambiente sintético, marque o estado
  privado como em exclusão e tente compra e inicialização de fatura.
  Confirme a rejeição e a ausência de alteração em saldo, cobrança, fatura,
  transação e operação. A exclusão real e o reset concorrente seguem fora
  do roteiro executável até que todos os escritores respeitem a barreira.

- **Alta — Q-05, trava por titular.** Com checkpoint de reset sintético em
  execução, tente comprar como membro autorizado no cartão compartilhado
  do titular. Confirme que compra, cobrança, fatura e saldo não mudam.
  Valide que um titular independente continua apto a cadastrar cartão.
  Com o mesmo marcador, uma nova concessão de acesso ao cartão e um lote
  debitando a carteira pessoal devem ser rejeitados; revogar continua permitido.
  Na reconstrução de acesso, confira que uma projeção antiga é revogada e
  que um novo membro só recebe projeção após liberar o marcador e repetir
  a reconciliação.
  Confirme também que editar os dados cadastrais ou vincular o cartão a
  uma conta não altera o cartão durante o marcador ativo.
  No lote sem impacto imediato, confira que a repetição não cria duplicatas
  e que o marcador de um membro impede uma nova escrita no escopo Nós.
  Para comprovantes, repita o mesmo payload e confira que não há duplicata;
  mude o valor com o mesmo ID e confirme recusa. Uma exclusão sem prova de
  independência deve informar o bloqueio e manter o comprovante na lista.
  No Emulator, crie uma compra simples de cartão com itens e valide a edição
  subsequente, sem semear a prova. Um comprovante legado sem prova deve
  recusar a edição sem alterar itens. Não valide reset ou backfill em dados reais.
  O teste manual não deve disparar reset real; o executor retomável segue
  pendente.

- **Bloqueado — RESET-01 pessoal.** O roteiro não deve acionar exclusão.
  Existe um piloto backend somente no Emulator demo, para tarefas Solo
  avulsas. Os testes encerram o processo executor após persistir o plano e
  depois de um lote, retomando pelo mesmo comando. Isso não libera a tela
  de reset no S20 nem cobre dados financeiros ou todo o escopo pessoal.
  A versão v2 inclui rotinas Solo sem vínculos e suspende o próximo lote
  se encontrar nova referência ou dado financeiro. Validar apenas no demo.
  A v3 também exercita listas gerais Solo vazias. Se houver item, tarefa,
  evento ou referência financeira, a lista não deve ser excluída.
  Quando houver executor validado, usar dados sintéticos para verificar que
  somente dados Solo comprovadamente independentes são removidos, que o
  histórico e os dados compartilhados permanecem íntegros e que um vínculo
  inconclusivo recusa o comando antes da primeira exclusão. Não usar
  `walletId` isolado como prova. O reset compartilhado não muda.
