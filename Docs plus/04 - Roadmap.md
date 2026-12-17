# 04 - Roadmap — DuoSpend

## Fase 0 — Organização e auditoria

- [x] Receber pacote do projeto.
- [x] Auditar estrutura atual.
- [x] Identificar estado real.
- [x] Criar pasta `Docs` com documentação organizada.
- [ ] Limpar arquivos gerados e desnecessários do repositório.
- [ ] Revisar `.gitignore`.

## Fase 1 — MVP individual

- [x] Criar projeto Flutter.
- [x] Configurar Firebase.
- [x] Criar login com Google.
- [x] Criar Home inicial.
- [x] Criar tela de nova transação.
- [x] Criar models básicos.
- [x] Criar repositories básicos.
- [ ] Corrigir erro do `TransactionsPreview` na Home.
- [ ] Criar carteira principal automaticamente.
- [ ] Remover duplicidades de models/repositories.
- [ ] Criar loading/empty/error states.
- [ ] Padronizar tema central.
- [ ] Validar build Android.

## Fase 2 — Organização técnica

- [ ] Definir arquitetura final das features.
- [ ] Remover arquivos vazios ou completar intenção deles.
- [ ] Criar router oficial.
- [ ] Criar camada shared/widgets.
- [ ] Padronizar nomes e imports.
- [ ] Criar tratamento de erro de auth.

## Fase 3 — Recursos financeiros base

- [ ] Listagem completa de transações.
- [ ] Detalhe da carteira.
- [ ] Categorias.
- [ ] Edição de transação.
- [ ] Exclusão de transação.
- [ ] Filtro por mês.
- [ ] Resumo mensal.

## Fase 4 — Área compartilhada

- [ ] Criar modelo de espaço compartilhado.
- [ ] Criar convite por e-mail/código/link.
- [ ] Vincular dois usuários ao mesmo espaço.
- [ ] Separar transação pessoal de compartilhada.
- [ ] Criar dashboard do casal.
- [ ] Metas compartilhadas: mostrar na tela o responsável atual e o criador original quando a responsabilidade passou para a dona da carteira (membro removido ou que saiu). Dados já gravados na meta: `createdByUserId` (responsável atual), `originalCreatedByUserId`, `responsibilityTransferredFrom/To/At/Reason`; cada movimento guarda o próprio `createdByUserId`. Pendente desde 2026-12-17; a regra de transferência foi aprovada, a tela não muda agora.

## Fase 5 — Lista de compras

- [ ] Lista de compras individual.
- [ ] Lista de compras compartilhada.
- [ ] Itens com quantidade, valor, data e status.
- [ ] Histórico de compras.
- [ ] Controle futuro de duração dos itens.

## Fase 6 — Inteligência e relatórios

- [ ] Gráficos.
- [ ] Relatórios por categoria.
- [ ] Alertas de gastos.
- [ ] Modos de feedback: Julgador, Analista, Sincerão e Motivador.
