# Design QA — Rotinas / PL12

Data: 03/10/2026. Este resultado se limita à comparação visual local e às interações de widgets. **Não é aprovação de Rotinas/PL12 no Galaxy S20.**

## Referência, implementação e normalização

- Fonte visual: [mockup aprovado](C:/Users/anune/Downloads/c4e7cc81-6459-4a32-8b88-11b64e23f2fd.png), prancha de 1172 × 1342 px com duas telas de celular, sheet e exemplos externos.
- Implementação Flutter nativa, não site/protótipo web. Não foi executada verificação por navegador.
- Capturas: [hub](C:/Users/anune/Desktop/ALINE/ANUNES/Saturn/APP/DuoSpend/app/build/rotinas-qa/hub.png), [criação](C:/Users/anune/Desktop/ALINE/ANUNES/Saturn/APP/DuoSpend/app/build/rotinas-qa/creation.png), [detalhe Solo](C:/Users/anune/Desktop/ALINE/ANUNES/Saturn/APP/DuoSpend/app/build/rotinas-qa/detail.png), [menu do detalhe](C:/Users/anune/Desktop/ALINE/ANUNES/Saturn/APP/DuoSpend/app/build/rotinas-qa/detail-menu.png), [menu da rotina](C:/Users/anune/Desktop/ALINE/ANUNES/Saturn/APP/DuoSpend/app/build/rotinas-qa/routine-menu.png), [Compartilhadas](C:/Users/anune/Desktop/ALINE/ANUNES/Saturn/APP/DuoSpend/app/build/rotinas-qa/shared.png), [detalhe Nós](C:/Users/anune/Desktop/ALINE/ANUNES/Saturn/APP/DuoSpend/app/build/rotinas-qa/shared-detail.png).
- Viewport Flutter: 360 × 800 pixels lógicos; widget-test DPR 1; exportação da imagem em pixelRatio 2, produzindo 720 × 1600 px. CSS não se aplica.
- Normalização: comparação da região de conteúdo dentro do celular da prancha com a captura a metade da densidade de exportação. Moldura, barra de status iOS e painel promocional externo não são conteúdo a reproduzir.
- A prancha não fornece viewport lógico/densidade originais; portanto não há alegação de comparação pixel-perfect ou medição numérica de similaridade.
- Mesmo estado conceitual: tema escuro, lista de tarefas com atrasadas/concluídas, criação aberta e detalhe. Dados diferem intencionalmente: referência fictícia versus fixtures dos modelos reais em FakeFirestore. Comparação adicional do detalhe compartilhado cobre o CTA de lembrete.
- Não há Firebase real nem imagens de usuários reais nos testes. Na ausência de perfil/foto, usa-se o fallback existente “Outro membro”/inicial, não avatar inventado.
- O mockup e as capturas foram abertos juntos em cada chamada de comparação; não foi inferida aparência apenas pelo código.

## Comparação geral e regiões de foco

O hub agora reproduz a hierarquia principal da referência: título, abas, três números, agrupamento por dia/status, conteúdo em cards e navegação inferior. O card grande de criação foi retirado da primeira dobra. O sheet organiza as ações existentes em ícones e labels, sem opção fictícia “Outra”.

Os focos inspecionados nas capturas em resolução integral foram header/abas/resumo, linha compartilhada com horário, menus, navegação/FAB, atributos e acompanhamento do detalhe. Não foi necessário gerar crops adicionais: essas regiões estão legíveis nos PNGs 720 × 1600.

No detalhe, a estrutura ícone/contexto/título → atributos → acompanhamento → ação preserva a composição aprovada. A ausência de notas, fotos, conclusão ou último lembrete no fixture produz estados vazios reais, em vez de copiar os nomes e eventos do mockup.

## Superfícies obrigatórias

| Superfície | Avaliação |
| --- | --- |
| Fontes/tipografia | Roboto carregada explicitamente para captura; MaterialIcons real. Header 24, títulos de itens 14 e metadata 11 lógicos. Hierarquia e contraste visíveis; linhas compartilhadas podem ocupar duas linhas para não cortar o horário do fixture. Não se afirma identidade com a fonte desconhecida da prancha. |
| Espaçamento/layout | Margem lateral 16, resumo em três colunas, linhas com controles separados e cards agrupados. Criação secundária; sequências na rolagem. Sem conteúdo sob a navegação no estado revisado. Layout responsivo, sem coordenadas S20. |
| Cores/tokens | Tokens existentes do Orbit preservados: fundo escuro levemente azulado, roxo para área/recorrência, vermelho atraso/destrutivo, verde concluídas, ciano listas e amarelo lembretes. Diferença para o preto e glow do mockup é intencional para aderir à Home real. |
| Imagens/ícones | Ícones da biblioteca Material, não desenhos artificiais. Nenhuma imagem decorativa ou foto fictícia foi introduzida. Avatares continuam usando perfil real quando disponível e fallback do produto quando ausente. |
| Texto/conteúdo | Rotinas como hub; Minhas/Compartilhadas baseadas em escopo; contagens calculadas; labels de ações reais. Não há “Ordenar” fingindo oferecer ordenação nem estados fictícios de sequência. |

## Histórico de comparação e ajustes

1. A primeira captura não tinha a fonte MaterialIcons e mostrava quadrados. Evidência de captura inválida para iconografia; foi corrigido somente o carregamento da fonte no harness. Recaptura confirmou os ícones reais em hub, sheet e detalhe.
2. **P2 — metadata da tarefa compartilhada cortava o horário.** Em `shared.png`, “Outro membro • Casa • 23:59” terminava em reticências com maxLines 1. Ajuste: permitir duas linhas no subtítulo da linha. Recaptura mostra 23:59 completo; teste verifica `RenderParagraph.didExceedMaxLines == false`.
3. Revisão final após o ajuste: sem novo P0/P1/P2 visual acionável dentro do escopo autorizado. Menu de rotina ancorado e limitado à tela; detalhe e CTA compartilhado legíveis; seleção de Rotinas distinta de Início.

Durante testes anteriores também foram corrigidos, no escopo da reconstrução, material de suporte ao InkWell, overflow do rodapé do editor e notificação de controller durante build na troca de abas. Esses ajustes técnicos não são contados como iterações de comparação visual.

## Interações e acessibilidade verificadas

- Menus de tarefa/rotina em 320 e 360 lógicos, texto 1,0 e 1,6; itens contidos na viewport.
- Menu do detalhe em 320/360 com texto 1,6; editar preservado.
- Cancelar/confirmar exclusão, falha de exclusão, autorização, lembretes e preservação de outros escopos.
- Abas, criação, troca Pessoal/Compartilhada e bloqueio de criação compartilhada sem parceiro.
- Navegação Home/Finanças/Rotinas; componente canônico de criação em 58 × 58 e toques nas bordas/centro; callback global preservado.
- Captura adicional do detalhe Nós confirma CTA “Lembrar parceiro”.
- Resultado final dos quatro arquivos novos: **31 testes passaram**.
- Sem validação de TalkBack, teclado Android real, permissões de notificações, regras remotas ou densidade física do S20.

## Diferenças intencionais e limites

- O FAB não copia o roxo do mockup: usa literalmente o componente canônico verde da Home, conforme pedido.
- Não foram adicionados busca, ordenação, agenda, nova política de responsáveis, valores financeiros em tarefas ou cronômetro.
- Os cards de sequência mostram informação disponível, sem fabricar estados concluído/bloqueado ou próximos eventos.
- O fundo/superfícies seguem o Orbit real; não houve modificação da Home para aproximá-la da prancha.
- O segundo print de Galaxy S20 mencionado no briefing não foi identificado entre os anexos disponíveis.
- Suíte ampliada: 78 passaram e 1 falhou por bug preexistente de agendamento da primeira ocorrência. O resultado visual local não transforma essa suíte em aprovação.
- Exclusão de rotina compartilhada continua sem política autorizada; não foi implementada.

## Checklist de entrega

- [x] Referência e implementação abertas e comparadas.
- [x] Fontes, layout, tokens, ícones e conteúdo verificados.
- [x] P2 de horário truncado corrigido e recapturado.
- [x] Menus, navegação, criação e exclusão com regressão automatizada.
- [x] Limites de cobertura e falha preexistente registrados.
- [ ] Executar flutter run e QA no Galaxy S20.
- [ ] Aprovação final do usuário.

## Follow-up

Validar no aparelho nomes longos, fotos reais, safe areas, fonte ampliada e menus perto das bordas. Refinamentos adicionais dependem desse QA; não há alegação de equivalência pixel-perfect.

final result: passed

