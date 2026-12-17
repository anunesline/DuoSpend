# Regras v3 × função de remoção da casa (análise, 2026-12-16)

Somente análise: nada foi publicado, nenhuma regra ou função de produção foi
alterada, sem rollback. Produção continua na v2 (ruleset d61ce134,
`7c8c745f…`). Candidata: `firestore.rules.interim-v3` (`cbcba1ec…`).

## 1. Fatos verificados

**Código do app instalado (006f8aa0)**
- Entrar na casa (`acceptPartnerInvite`), remover o parceiro
  (`removeSharedMember`) e sair da casa (`leaveSharedWallet`) são todos
  callables. O app não grava `memberIds` da carteira direto: o
  `WalletRepository.addMember` existe, mas ninguém o chama, e o reset não
  mexe nos membros.
- Nenhuma função está publicada em produção. Hoje, no app instalado, essas
  três ações falham: ninguém consegue entrar, sair nem ser removido de uma
  casa pelo app.

**Função de remoção (`functions/membership.js`, `changeMembership`)**
- Faz uma única transação do Firestore. Nela, tira o membro de
  `wallets/{id}.memberIds` e grava `households/{casa}` com status `closed`
  (com merge, então cria o documento mesmo para casais antigos que não
  tinham). Quando há membros restantes, também grava a casa nova `active`.
- Tudo é atômico. Não existe instante em que a carteira já mudou e a casa
  ainda não fechou.
- A reconciliação do acesso aos cartões roda depois, em outra etapa, com
  checkpoint.

**Produção (só contagens, sem ler documentos)**
- 0 documentos em `households`.
- 5 carteiras, 2 delas `type == 'shared'`.
- 1 convite e 0 reconciliações.

**Deploy**
- As funções são Gen 1 (`firebase-functions/v1`), na região padrão
  us-central1, sem segredos nem variáveis de ambiente.
- O `firebase.json` de produção não tem seção `functions`. As configurações
  locais bloqueiam o deploy com `block-emulator-deploy.cjs`.
- Publicar funções exige o projeto no plano Blaze e uma configuração de
  release própria.

## 2. Impacto real de publicar a v3 antes da função

- Sem a função, ninguém consegue ser removido pelo app. Em produção também
  não existe nenhum documento `households`.
- Nessa situação, a parte de casas da v3 se comporta exatamente como a v2
  (cenário S3 e V3-04).
- A única mudança visível é a correção dos itens de lista: os 4 itens Solo
  voltam a carregar.
- A v3 sozinha não abre nem fecha nada a mais para casas.

## 3. Uma remoção legítima pode deixar o ex-membro com acesso?

| Caminho de remoção | Casa fecha? | Acesso do ex-membro aos dados da casa |
|---|---|---|
| Função `removeSharedMember` / `leaveSharedWallet` com a **v3** | Sim, atômico | **Negado** (S4; app instalado 14/14 negados) |
| Função com a **v2** (função publicada antes das regras) | Sim | **Continua** (S2: a v2 ignora `households`) |
| Edição direta de `memberIds` (console, SDK de um membro) | Não | Continua na v2 e na v3 (S5) |
| Conta excluída no Auth | — | Não consegue entrar |
| App instalado hoje | Não acontece | O callable não existe |

**Acessos que continuam mesmo com v3 + função**
- **Metas de economia (achado novo).** A meta guarda seus próprios
  `memberIds`, e a remoção não os altera. Pelas regras v2/v3, o ex-membro
  continua lendo e **alterando** a meta compartilhada direto pelo Firestore
  (S4: `goalGet` e `goalUpdate` permitidos). Pelo backend
  (`listV1SavingsGoals`) ele já é negado.
- **Cartões:** a leitura é aberta a todos (exceção A). Para escrever é
  preciso ser membro da carteira, então o ex-membro perde a escrita.
- **Eventos de consumo:** a leitura é aberta a todos (exceção B). Para
  escrever é preciso o escopo, então ele perde a escrita na v3.
- **Perfil:** a leitura é aberta a todos (exceção C).
- **Carteira e subcoleções** (transações, compras, orçamentos): negadas
  depois da remoção, tanto na v2 quanto na v3.
- **Limitações a) e b):** valem só enquanto a pessoa é membro.

## 4. Sequência segura (sem janela de exposição)

**Regra principal:** as regras v3 precisam estar no ar **antes** de qualquer
função que remova membros. Na ordem inversa (S2), cada remoção feita entre
os dois passos deixa o ex-membro com acesso à casa até a v3 entrar.

0. **Decisões e preparo** (sem tocar em produção)
   - Decidir se as metas entram na v3 (sugestão: uma meta de carteira
     compartilhada exigir que a pessoa ainda seja membro da carteira).
   - Confirmar o plano Blaze.
   - Opcional: criar um projeto de staging.
1. **Publicar as regras v3**, com as mesmas checagens da v2 (SHA, diff,
   projeto).
   - O que muda para o usuário: os itens de lista voltam a carregar. Nada
     mais muda.
   - Reversão: voltar à v2 (d61ce134). Isso é seguro enquanto não houver
     função publicada.
2. **Publicar só as funções de membros:** `removeSharedMember`,
   `leaveSharedWallet` e `acceptPartnerInvite`, mais as que essas três usam.
   Isso é feito com `--only functions:<nomes>` e uma configuração de
   release.
   - Na hora em que a função existir, toda remoção já fecha a casa.
   - O que muda para o usuário: entrar, sair e remover parceiro passam a
     funcionar no app instalado.
   - Reversão: apagar as funções. As casas já fechadas continuam fechadas
     enquanto a v3 estiver no ar. **Não voltar à v2 depois que houver
     remoções:** com a v2, o ex-membro recupera o acesso à casa.
3. **Opcional:** criar o documento `active` das 2 casas existentes com
   `ensureHouseholdDocument`. Não é necessário para a segurança, porque a
   remoção cria o documento `closed` de qualquer forma.
4. **Depois:** versão mínima do app e o caminho até a regra definitiva, que
   fecha a), b), as metas e as exceções A, B e C.

## 5. Como validar sem afetar a v2 de produção

- **No emulador** (já feito, projeto demo):
  - app instalado com remoção pelo próprio app: 65/65;
  - app atual completo contra a v3: aprovado;
  - suíte de regras: 87/87;
  - cenários de ordem S1–S5 (`v3_sequence_scenarios_20261216.txt`).
- **Projeto de staging** (recomendado antes do passo 2, porque testa o
  deploy de verdade):
  - Aline cria um projeto Firebase separado no plano Blaze, com Auth por
    e-mail.
  - Eu publico nele a v3 e as funções de membros e instalo o app de teste
    apontando para lá.
  - O roteiro é: convite → entrada → rotinas/listas → remoção → tentativa
    da conta removida → saída voluntária.
  - Nada disso toca o `saturnduospend`.
- **Produção, depois de cada passo:**
  - checklist nos celulares;
  - negações das regras no Cloud Monitoring;
  - contagem de `households` (só leitura).

## 6. Evidências
- `v3_sequence_scenarios_20261216.txt` (e o teste em
  `v3_sequence_scenarios.test.js.txt`).
- `installed_app_v3/run_20261216T1903Z.txt`: 65/65, remoção pelo app.
- `a02_full_variant_interim-v3_20261216T1847Z.txt`.
- `interim_v3_full_suite_20261216T184035Z.txt`: 87/87.
