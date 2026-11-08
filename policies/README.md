# Policies

O `falco-run.sh plan` roda o Checkov sobre o JSON do plan de cada recurso alterado.
A configuração está em `.checkov.yaml`.

Por que no plan e não na pasta: uma permissão (`azurerm_role_assignment`) pode aparecer em
qualquer tipo de recurso (ex.: `secret_readers` do Key Vault). Olhar o plan pega isso
independentemente de onde o JSON está.

Próximos passos:
- Sair do `soft-fail` quando as regras estiverem calibradas.
- Regra própria (OPA/Conftest ou custom check do Checkov) que detecte `azurerm_role_assignment`
  no plan e adicione Segurança como reviewer obrigatório do PR (via API do GitHub).
  Branch policy por path sozinha não resolve, porque ela não enxerga o conteúdo do JSON.
