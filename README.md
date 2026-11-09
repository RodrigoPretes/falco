# Falco

Plataforma de infraestrutura como código (Terraform) da empresa.

As superintendências (Financeiro, Crédito, Estratégia) declaram recursos em JSON nos seus repositórios
(`RodrigoPretes/<superintendencia>`) usando a CLI `falco`; o Falco valida, planeja e aplica via GitHub Actions
(workflow reutilizável).

- Arquitetura: [`docs/arquitetura.md`](docs/arquitetura.md)
- Setup (GitHub + Azure): [`docs/setup-github.md`](docs/setup-github.md)
- CLI: [`cli/README.md`](cli/README.md)

Recursos disponíveis: `solution` (resource group `rg-<superintendencia>-<solution>-<env>`), `keyvault`.

Para criar um tipo novo: `modules/<tipo>`, `stacks/<tipo>` e `schemas/<tipo>.schema.json` (com as anotações
`x-falco-*` para a CLI perguntar direito).
