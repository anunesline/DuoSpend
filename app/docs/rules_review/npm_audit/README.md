# Evidências da análise do npm audit (2026-12-17)

Análise: `../npm_audit_analysis.md`. Tudo foi gerado com Node 22.24.0, em
cópias do pacote fora do repositório.

- `audit_before_node22.json`: `npm audit --json` do pacote como está (lock do 006f8aa0).
- `sim1_audit.json` e `sim1_tests_summary.txt`: opção 1, só o lock (`npm audit fix` sem `--force`).
- `sim2_audit.json` e `sim2_tests_summary.txt`: opção 2, firebase-functions 6.6.0 + firebase-admin 13.10.0.
- `sim3_audit.json` e `sim3_tests_summary.txt`: opção 3, firebase-functions 7.4.1 + firebase-admin 14.7.0 (quebra).
- `loadprobe.cjs.txt` e `loadprobe_output.txt`: módulos realmente carregados ao chamar as funções no emulador.
