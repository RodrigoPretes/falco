# Falco

Plataforma de infraestrutura como código (Terraform) da empresa.

As superintendências (Financeiro, Crédito, Estratégia) declaram recursos em JSON nos seus repositórios
(`RodrigoPretes/<superintendencia>`) usando a CLI `falco`; o Falco valida, planeja e aplica via GitHub Actions
(workflow reutilizável).

- Arquitetura: [`docs/arquitetura.md`](docs/arquitetura.md)
- Setup (GitHub + Azure): [`docs/setup-github.md`](docs/setup-github.md)
- CLI: [`cli/README.md`](cli/README.md)
- **Tipos de recurso — padrão de criação e catálogo**: [`docs/novo-tipo-de-recurso.md`](docs/novo-tipo-de-recurso.md)

Recursos disponíveis: `solution` (resource group `rg-<superintendencia>-<solution>-<env>`), `keyvault`,
`managedidentity`, `nsg`, `roleassignment`, `storage`, `servicebus`, `containerregistry`, `appserviceplan`,
`webapp`, `functionapp`, `postgresql`, `mysql`, `vm`.

Para criar um tipo novo siga o checklist de [`docs/novo-tipo-de-recurso.md`](docs/novo-tipo-de-recurso.md)
(`modules/<tipo>`, `stacks/<tipo>`, `schemas/<tipo>.schema.json` com as anotações `x-falco-*`).
