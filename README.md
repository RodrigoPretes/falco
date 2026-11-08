# Falco

Plataforma de infraestrutura como código (Terraform) da empresa.

As squads declaram recursos em JSON nos seus repositórios (`squad-<nome>`); o Falco valida,
planeja e aplica via GitHub Actions (workflow reutilizável).

- Arquitetura: [`docs/arquitetura.md`](docs/arquitetura.md)
- Setup (GitHub + Azure): [`docs/setup-github.md`](docs/setup-github.md)
- CLI: [`cli/README.md`](cli/README.md)

Recursos disponíveis: `solution` (resource group), `keyvault`.

Para criar um tipo novo: `modules/<tipo>`, `stacks/<tipo>` e `schemas/<tipo>.schema.json`.
