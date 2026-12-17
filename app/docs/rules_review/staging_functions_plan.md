# Projeto separado para testar a publicação das funções (avaliação, 2026-12-16)

Somente avaliação: nenhum projeto foi criado, nenhuma cobrança foi
habilitada e produção não foi alterada.

## 1. Plano atual do `saturnduospend` (verificado, só leitura)

- **Consulta feita:** Cloud Billing API
  `GET projects/saturnduospend/billingInfo`, com a conta logada no
  Firebase CLI.
- **Resposta:** HTTP 200, `billingEnabled: false`, sem conta de faturamento
  vinculada.
- **Conclusão:** o projeto está no plano **Spark (gratuito)**. Nesse plano
  não dá para publicar Cloud Functions. Para publicar funções em produção
  será preciso mudar o projeto para o **Blaze**. Essa decisão é sua e eu
  não alterei nada.
- **Onde conferir:**
  - Firebase console → `saturnduospend` → selo do plano no canto inferior
    esquerdo ("Spark"/"Blaze"), ou ⚙ Configurações do projeto →
    **Uso e faturamento** → Detalhes e configurações.
  - Ou: Google Cloud console → **Faturamento** → **Meus projetos**
    (a coluna "Conta de faturamento" do `saturnduospend`).
- **Também verificado (só leitura):** o Firestore de produção é nativo,
  edição Standard, em **southamerica-east1**.

## 2. Requisitos do projeto de teste

| Item | Detalhe |
|---|---|
| Plano | **Blaze** (cartão de crédito obrigatório). Funções não rodam no Spark. |
| Funções | Gen 1 (`firebase-functions/v1`), região **us-central1**. O app instalado chama a região padrão, então não dá para mudar a região sem quebrar o app instalado. |
| Runtime | **Atualizado em 2026-12-17:** o Google desativou o Node 20 em 2026-10-30, então o deploy em Node 20 seria recusado. O pacote `functions-release-membership/` passou para `engines.node = "22"` (aprovado pela Aline às 01:56) e foi testado de novo com Node 22.24.0 (31/31, 5/5, app no AVD 105/105). A pasta `functions/` original continua com "20". Node 22 na 1ª geração: descontinuação em 2027-04-30 e desativação em 2027-10-31; depois disso, será preciso migrar para a 2ª geração. |
| APIs | Cloud Functions, Cloud Build, Artifact Registry, Cloud Logging, Firestore, Identity Toolkit (Auth). O `firebase deploy` habilita a maioria sozinho quando o projeto está no Blaze. |
| Firestore | Modo nativo, em **southamerica-east1**, igual à produção. |
| Auth | Provedor e-mail/senha ativo. Contas só de teste. |
| Segredos e variáveis | Nenhum (o código não usa `process.env` nem `defineSecret`). |
| Permissões | Sua conta como Proprietária, a mesma que publica as regras hoje. |
| Índices | Os do `firestore.indexes.candidate.json` que as funções de membros usarem. Confirmar no primeiro deploy. |

## 3. Custos esperados (teste pequeno)

- **Free tier do Blaze:**
  - Functions: 2 milhões de invocações por mês;
  - Firestore: 50 mil leituras e 20 mil escritas por dia;
  - Cloud Build: minutos gratuitos por mês;
  - Artifact Registry: 0,5 GB gratuito.
- **Para dezenas de chamadas e alguns deploys:** custo esperado de
  **US$ 0**, ou centavos pelo armazenamento das imagens das funções.
- **Proteção:** criar um **alerta de orçamento de US$ 1 a 5** em Google Cloud
  console → Faturamento → **Orçamentos e alertas** → Criar orçamento,
  escolhendo só o projeto de teste e alertas em 50%, 90% e 100%.
  O alerta só avisa, não bloqueia o gasto. Por isso a limpeza do item 6 é
  importante.

## 4. Configuração (sem tocar em produção)

1. Você cria o projeto (por exemplo, `orbit-staging-<sufixo>`), ativa o
   Blaze e o alerta de orçamento, Firestore em southamerica-east1 e
   Auth por e-mail.
2. Eu crio, **fora dos arquivos de produção**:
   - `firebase.staging.json` com `firestore.rules.interim-v3` e a seção
     `functions` (source `functions`, sem o bloqueio de deploy);
   - um alias `staging` usado só com `--project <id-staging>`.

   O `.firebaserc` e o `firebase.json` de produção não mudam.
3. Um app de teste apontando para o staging. É preciso um app Android
   registrado no projeto de teste e um `google-services.json` próprio,
   **só no build de teste**. O app de produção não muda.

## 5. Publicação e roteiro de teste no projeto de teste

**Publicação, nesta ordem:**
1. Regras: `firebase deploy --only firestore:rules --config firebase.staging.json --project <staging>`.
2. Funções de membros:
   `--only functions:acceptPartnerInvite,removeSharedMember,leaveSharedWallet,ensureHouseholdDocument,bootstrapUserAccount`,
   mais as que essas chamarem, confirmadas no primeiro deploy.

**Roteiro, com o app instalado (006f8aa0) e o app atual:**
1. Duas contas de teste: dona e parceiro.
2. Convite → aceite (casa `active`) → rotinas, listas (4 itens), tarefas e
   metas Solo e Nós.
3. Remoção pelo app → casa `closed` → a conta removida tenta ler, criar,
   editar e excluir rotinas, listas, itens, tarefas e metas. Esperado:
   negado, sem travar.
4. Saída voluntária (`leaveSharedWallet`) num segundo casal.
5. A dona continua com acesso. Solo intacto.
6. Negações das regras no Cloud Monitoring do projeto de teste.

**Critério para levar à produção:** tudo acima passar, e o custo do
projeto de teste ficar em US$ 0,00 a alguns centavos.

## 6. Limpeza

- Apagar as funções: `firebase functions:delete <nomes> --project <staging>`.
- Apagar as imagens no Artifact Registry (repositório `gcf-artifacts`).
- Ou encerrar o projeto inteiro: Configurações → Excluir projeto. Ele
  fica 30 dias em exclusão e para de gerar custo.
- Conferir no Faturamento, no dia seguinte, que o custo ficou zerado.

## 7. Decisões que dependem da Aline

1. Criar o projeto de teste no Blaze, com cartão e alerta de orçamento.
2. Mais tarde, e só se for publicar funções em produção: mudar o
   `saturnduospend` para o Blaze.
3. Runtime: feito em 2026-12-17 só no pacote `functions-release-membership/`
   (Node 22, testado no emulador). A pasta `functions/` original não mudou.
