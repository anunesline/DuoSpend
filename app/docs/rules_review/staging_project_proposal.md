# Proposta do projeto Firebase de teste (2026-12-17, NADA criado)

Pedido da Aline em 2026-12-17 01:56: opção A, um projeto Firebase separado
no Blaze. Antes de criar o projeto ou habilitar cobrança, ela quer ver o nome,
o ID, os serviços, o orçamento, os alertas, os custos e os riscos.

**Este documento é só proposta.** Não criei projeto, não reservei nem
consultei ID, não associei cartão e não habilitei cobrança. A produção
(`saturnduospend`) continua no Spark e não foi tocada.

## 1. Nome e ID

| Item | Proposta |
|---|---|
| Nome de exibição | `Orbit Staging` |
| ID do projeto | `orbit-staging-a02`. Se estiver ocupado: `orbit-staging-a02-2026` ou `orbit-stg-<4 letras>` |
| Conta de faturamento | Uma conta nova ou a mesma que a produção usará no futuro. Nunca ligar a produção agora |
| Dono | Só a conta Google da Aline (Owner). Ninguém mais |

- O ID tem de ser único no mundo, ter de 6 a 30 caracteres (letras minúsculas,
  números e hífen) e **não pode ser mudado depois**. Por isso não pus "test"
  sozinho nem dados pessoais nele.
- Não consultei se o ID está livre, porque isso já seria uma chamada ao
  console. A Aline vê na hora da criação.

## 2. Serviços e APIs

**Ativar (o mínimo para as 4 funções de 1ª geração):**

| Serviço | Para quê |
|---|---|
| Plano Blaze | Exigido para publicar Functions |
| Cloud Functions API (`cloudfunctions.googleapis.com`) | As 4 funções |
| Cloud Build API (`cloudbuild.googleapis.com`) | Monta o pacote no deploy |
| Artifact Registry API (`artifactregistry.googleapis.com`) | Guarda a imagem das funções |
| Cloud Firestore, modo nativo, em `southamerica-east1`, edição Standard | Igual à produção. **A região não pode ser trocada depois** |
| Firebase Authentication, só e-mail e senha | Usuários de teste (dona, membro e removido) |
| Cloud Logging (já vem ativo) | Ver os logs das funções |

- O Firebase CLI ativa sozinho as três APIs de Functions no primeiro deploy.
  A lista acima serve para conferir que nada além disso foi ligado.
- Região das funções: `us-central1`, a padrão. É a que o app instalado chama,
  igual ao que vai para a produção.

**NÃO ativar:**

- Eventarc, Cloud Run e Pub/Sub. São da 2ª geração e de gatilhos, e o pacote
  é 1ª geração, só com funções chamadas pelo app.
- Cloud Storage, Hosting, Realtime Database, Extensions, App Check,
  Analytics, Crashlytics, Messaging, Remote Config e Vertex AI ou Gemini.
- Login com Google, telefone ou SMS (o SMS cobra por mensagem).
- Contas de serviço ou chaves para fora. O deploy usa o login da Aline no CLI.

## 3. Orçamento e alertas

Configurar **antes** do primeiro deploy, em Google Cloud Console → Faturamento
→ Orçamentos e alertas:

| Item | Proposta |
|---|---|
| Orçamento mensal | US$ 5 (ou US$ 1, se preferir um aviso mais cedo) |
| Escopo | Só o projeto `orbit-staging-…` |
| Alertas | 50%, 80% e 100% do gasto real, mais 100% do **gasto previsto** |
| Quem recebe | E-mail da Aline (admins da conta de faturamento) |

- **O orçamento só avisa, não bloqueia.** O Google não tem um teto que
  desliga a cobrança sozinho. Para isso seria preciso uma função que desliga
  o faturamento ao receber o alerta, o que é mais complexo do que vale para
  um teste curto.
- O controle real é o próprio uso: o teste dura poucas horas, com dezenas de
  chamadas, e a limpeza é feita logo em seguida (item 5).
- Na criação, o Firebase pode oferecer um crédito de boas-vindas do Google
  Cloud. Isso não muda nada: o orçamento vale do mesmo jeito.

## 4. Custos estimados

| Item | Cota grátis por mês (Blaze) | Uso esperado no teste | Custo |
|---|---|---|---|
| Invocações de Functions | 2 milhões | Menos de 1.000 | US$ 0 |
| Tempo de execução das Functions | 400 mil GB-s | Muito abaixo | US$ 0 |
| Cloud Build | Cerca de 2.500 min (máquina padrão) | Cerca de 2 a 5 min por deploy | US$ 0 |
| Artifact Registry | 0,5 GB | Imagem de cerca de 0,1 a 0,3 GB por deploy | US$ 0, ou centavos se passar de 0,5 GB |
| Firestore | 50 mil leituras e 20 mil escritas por dia, 1 GB | Poucas centenas | US$ 0 |
| Auth (e-mail) | Até 50 mil usuários ativos por mês | 3 a 5 usuários | US$ 0 |
| Logging | 50 GB | Poucos MB | US$ 0 |

- **Total esperado: US$ 0 a poucos centavos por mês.**
- O que pode cobrar sem perceber são as imagens antigas no Artifact Registry
  (cerca de US$ 0,10 por GB por mês acima da cota), quando o deploy se repete.
  Por isso: política de limpeza das imagens (`firebase functions:artifacts:setpolicy`,
  que o CLI oferece no primeiro deploy) e limpeza ao final.
- Os preços são os publicados pelo Google em 2026. Conferir na hora, em
  firebase.google.com/pricing.

## 5. Limpeza ao final

1. Apagar as 4 funções: `firebase functions:delete … --project orbit-staging-…`.
2. Apagar as imagens no Artifact Registry (repositório `gcf-artifacts`).
3. Ou, mais simples: **excluir o projeto inteiro.** Ele fica 30 dias em
   exclusão pendente e depois some, junto com qualquer cobrança.
4. Se a conta de faturamento foi criada só para o teste: desvinculá-la do
   projeto ou fechá-la.

## 6. Riscos e como evitar

| Risco | Como evitar |
|---|---|
| Comando ir para a produção por engano | Usar `.firebaserc` com aliases separados (`staging` e `prod`) e **sempre** passar `--project orbit-staging-…` por extenso. Antes de cada deploy, rodar `firebase use` e conferir. Nunca `firebase use --add` apontando para `saturnduospend` nesta etapa |
| Publicar a pasta `functions/` original (com cartões e finanças) | Usar só `--config firebase.release-membership.json --only functions:membership`, que aponta para o pacote |
| Publicar regras junto | Nunca usar `--only firestore`, nem `firebase deploy` sem `--only`. As regras de teste no staging vão em outro passo, autorizado à parte |
| Cobrança no cartão | Orçamento e alertas antes do deploy; limpeza logo depois |
| Região errada do Firestore | Escolher `southamerica-east1` na criação; não dá para mudar depois |
| Acesso de terceiros | Só a Aline como Owner; nenhuma chave de serviço criada |
| Node 22 de 1ª geração tem prazo | Descontinuação em 2027-04-30 e desativação em 2027-10-31. Planejar a migração para a 2ª geração antes |
| Avisos do `npm audit` (1 crítico, 2 altos, 12 moderados) | São das mesmas dependências da `functions/` original. Decidir antes da produção se atualiza |
| O app instalado aponta para a produção | O app instalado e o APK de teste usam o `google-services.json` da produção. Para testar no staging com o app de verdade seria preciso registrar um app Android no staging e gerar um APK separado. A alternativa mais simples: validar as 4 funções no staging com um script Node que faz login com os usuários de teste e chama as funções (mesmos cenários dos testes ponta a ponta). Escolher antes de criar |

## 7. Ordem prevista (aprovada só como plano, nada autorizado)

1. Aline cria o projeto e liga o Blaze, com confirmação específica dessa
   etapa.
2. Orçamento e alertas configurados.
3. Firestore em `southamerica-east1`, Auth por e-mail, usuários de teste e
   regras v3 **no staging**.
4. Deploy só do pacote: `firebase deploy --config firebase.release-membership.json --project orbit-staging-… --only functions:membership`.
5. Testes reais: convite, remoção, saída e metas (desvínculo e transferência).
6. Limpeza.
7. Depois, decisão separada sobre a v3 e as 4 funções na produção.
