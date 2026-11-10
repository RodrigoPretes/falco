<!-- falco-plan -->
<img src="https://github.com/RodrigoPretes/credito/raw/main/.github/falco.png" alt="Falco" width="64" height="64" align="left">

### Falco · plan ok, falta aprovação de PRD ⏳
@dev1, o plan deu certo e não há nada para corrigir. Como o PR altera **PRD**, falta a aprovação.
<br clear="left">

| Ambiente | Arquivo | Resultado |
|---|---|---|
| HML | `pix/hml/keyvault/kv-credito-pix-hml.json` | 🟢 +3 criar |
| PRD | `pix/prd/keyvault/kv-credito-pix-prd.json` | 🟢 +1 criar · ~1 alterar · ±1 recriar |

> [!WARNING]
> **Este plan destrói ou recria recursos.** Confira antes de aplicar:
> - PRD `pix/prd/keyvault/kv-credito-pix-prd.json`: `module.keyvault.azurerm_key_vault_secret.this["API-KEY"]`

<details><summary>🛡️ Avisos de política (Checkov) — não bloqueiam por enquanto</summary>

- HML `pix/hml/keyvault/kv-credito-pix-hml.json`
  - CKV_AZURE_189 Ensure that Azure Key Vault disables public network access (module.keyvault.azurerm_key_vault.this)
</details>

#### Próximo passo
1. Um aprovador de PRD aprova o PR (*Review changes → Approve*): @RodrigoPretes.
2. Você comenta `falco apply`.

O Falco aplica em HML e depois em PRD e, se tudo der certo, faz o merge sozinho. Se você fizer push de novo, o plan roda outra vez e esta mensagem é atualizada.

<details><summary>Plan completo · HML · <code>pix/hml/keyvault/kv-credito-pix-hml.json</code></summary>

```
Terraform will perform the following actions:

  # module.keyvault.azurerm_key_vault.this will be created
  + resource "azurerm_key_vault" "this" {
      + name = "kv-credito-pix-hml"
    }

Plan: 3 to add, 0 to change, 0 to destroy.
```
</details>

<details><summary>Plan completo · PRD · <code>pix/prd/keyvault/kv-credito-pix-prd.json</code></summary>

```
Plan: 1 to add, 1 to change, 1 to destroy.
```
</details>

---
<sub>commit `0123456` · [execução](https://github.com/RodrigoPretes/credito/actions/runs/123) · 🦅 Falco</sub>
