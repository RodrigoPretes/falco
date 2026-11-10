<!-- falco-apply -->
<img src="https://github.com/RodrigoPretes/credito/raw/main/.github/falco.png" alt="Falco" width="64" height="64" align="left">

### Falco apply falhou ❌
@dev1, o PR continua aberto e **não** foi mergeado.
<br clear="left">

⏭️ **HML** · não executado

#### O que corrigir

**1.** `pix/hml/keyvault/kv-credito-pix-hml.json` · HML
há segredos sem criptografia SOPS. Rode 'falco encrypt --credito pix/hml/keyvault/kv-credito-pix-hml.json' antes de commitar (e troque os valores: já estão no histórico).

#### Próximo passo
Corrija no branch (push) e, com o plan verde, comente `falco apply` de novo. O que já foi aplicado vai aparecer como *sem mudanças*. Não corrija pelo portal do Azure.

---
<sub>commit `0123456` · [execução](https://github.com/RodrigoPretes/credito/actions/runs/123) · 🦅 Falco</sub>
