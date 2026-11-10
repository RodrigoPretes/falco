<!-- falco-apply -->
<img src="https://github.com/RodrigoPretes/credito/raw/main/.github/falco.png" alt="Falco" width="64" height="64" align="left">

### Falco apply falhou ❌
@dev1, o PR continua aberto e **não** foi mergeado.
<br clear="left">

✅ **HML** · aplicado  
❌ **PRD** · falhou

| Ambiente | Arquivo | Resultado |
|---|---|---|
| HML | `pix/hml/keyvault/kv-credito-pix-hml.json` | ✅ aplicado: +3 criar |

#### O que corrigir

**1.** `pix/prd/keyvault/kv-credito-pix-prd.json` · PRD
terraform apply falhou

```
Error: creating Key Vault: keyvault.VaultsClient#CreateOrUpdate: Failure sending request: StatusCode=409 -- Original Error: Code="VaultAlreadyExists" Message="The vault name 'kv-credito-pix-prd' is already in use."
```

#### Próximo passo
Corrija no branch (push) e, com o plan verde, comente `falco apply` de novo. O que já foi aplicado vai aparecer como *sem mudanças*. Não corrija pelo portal do Azure.

---
<sub>commit `0123456` · [execução](https://github.com/RodrigoPretes/credito/actions/runs/123) · 🦅 Falco</sub>
