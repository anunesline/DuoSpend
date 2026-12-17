# Resumo dos 3 logs brutos grandes (fora do backup)

Pedido da Aline em 2026-12-17 01:56: os três logs brutos de cerca de 3,4 MB
ficam **só neste computador**, intactos, no mesmo lugar. No backup entra
este resumo com o SHA-256 de cada um, para provar depois que o arquivo local
é o mesmo.

Os três são a suíte completa de regras (`npm run test:proposed` em
`firestore-security-tests/`), rodada no emulador do Firestore com o projeto
demo `demo-orbit-security`, firebase-tools 15.33.0, com saída `--debug`.
Isso explica o tamanho.

| Arquivo (em `app/docs/rules_review/`) | Rodada (UTC) | Tamanho (bytes) | Testes | Passaram | Falharam | Cancelados / pulados | SHA-256 |
|---|---|---|---|---|---|---|---|
| `interim_v3_full_suite_20261216T184035Z.txt` | 2026-12-16 18:38 | 3343832 | 87 | 87 | 0 | 0 / 0 | `bedcb332bca12b256495ba81b8b3b615718ee08522c3ddf97121cdb70c45cb27` |
| `interim_v3_full_suite_20261216T2310Z.txt` | 2026-12-16 22:39 | 3410977 | 88 | 88 | 0 | 0 / 0 | `a9c3a99f64ba07edcaecbccfb9b10be5b79d75761dbe77ba7fa9e556e95b4827` |
| `final_20261217/rules_full.txt` | 2026-12-17 00:10 | 3397448 | 88 | 88 | 0 | 0 / 0 | `d0fcbedfbb8f5a2efa7d82d9721bb05bca1ff8a93e4b72aacd9fac4c0048a580` |

- A primeira é da v3 com a correção das listas e rotinas (antes das metas).
- A segunda é da v3 com a correção das metas.
- A terceira é a rodada consolidada final, depois da transferência de
  responsabilidade das metas.
- Os testes específicos da v3, a suíte da v2 rodada contra a v3 e o pacote de
  casos ficam em arquivos menores, que **entram** no backup:
  `interim_v3_rules_tests_*`, `interim_v2_suite_against_v3_*`,
  `interim_cases_against_interim-v3_*` e `final_20261217/`.

Para conferir um log local:

```
sha256sum app/docs/rules_review/final_20261217/rules_full.txt
```
