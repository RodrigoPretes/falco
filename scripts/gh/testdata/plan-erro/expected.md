<!-- falco-plan -->
<img src="https://github.com/RodrigoPretes/credito/raw/main/.github/falco.png" alt="Falco" width="64" height="64" align="left">

### Falco · precisa de ajuste ❌
@dev1, o plan não passou. Corrija os itens abaixo e faça push no mesmo branch: o Falco roda de novo e atualiza esta mensagem.
<br clear="left">

#### O que corrigir

**1.** `pix/hml/keyvault/kv-credito-pix-hml.json` · HML
não respeita o schema keyvault.schema.json: corrija os campos abaixo (ou gere de novo com a CLI falco)

```
Schema validation errors were encountered.
  pix/hml/keyvault/kv-credito-pix-hml.json::$.parameters.sku_name: 'gold' is not one of ['standard', 'premium']
```

**2.** `pix/prd/solution/pix.json` · PRD
foi removido. Remover o JSON NÃO destrói o recurso: restaure o arquivo (o destroy é um fluxo à parte do Falco).

---
<sub>commit `0123456` · [execução](https://github.com/RodrigoPretes/credito/actions/runs/123) · 🦅 Falco</sub>
