#!/usr/bin/env bash
# Onboarding de uma squad no Falco (GitHub Actions + Azure). Idempotente.
#
# Uso: onboard-squad.sh <squad> <etapa>
#   key       chave SOPS "squad-<squad>" no kv-falco-keys (imprime a URL para o .sops.yaml da squad)
#   github    libera o uso do workflow/action do Falco pelos repos do dono e customiza o "sub" do OIDC
#             no repo squad-<squad> (inclui job_workflow_ref). Os dois repositórios precisam existir.
#   identity  managed identity por ambiente (id-falco-<squad>-<env>), RBAC e credenciais federadas
#             presas ao workflow do Falco na versão FALCO_REF; grava config/squads/<squad>.json.
#             Roda DEPOIS do github: o subject usa o prefixo imutável do repo (repo:<owner>@<id>/<repo>@<id>).
#   all       as três, nessa ordem (key, github, identity)
#
# Variáveis:
#   FALCO_GH_OWNER       (padrão RodrigoPretes)     dono dos repositórios no GitHub
#   FALCO_REF            (padrão refs/tags/v0.1.0)  versão do Falco aceita pelas credenciais federadas
#   FALCO_PRD_APPROVERS  (padrão: usuário do gh)    logins (separados por vírgula) que aprovam PRD
#   FALCO_ENVS           (padrão "hml prd")
#
# Ao lançar uma versão nova do Falco: FALCO_REF=refs/tags/vX.Y.Z onboard-squad.sh <squad> identity
# (adiciona as credenciais da nova tag; remova as antigas quando nenhuma squad usar mais — limite de 20 por identidade).
set -euo pipefail

SQUAD="${1:?uso: onboard-squad.sh <squad> <key|identity|github|all>}"
STEP="${2:?uso: onboard-squad.sh <squad> <key|identity|github|all>}"
[[ "$SQUAD" =~ ^[a-z0-9-]+$ ]] || { echo "squad inválida: $SQUAD (use a-z, 0-9, -)"; exit 2; }

FALCO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
OWNER="${FALCO_GH_OWNER:-RodrigoPretes}"
FALCO_REF="${FALCO_REF:-refs/tags/v0.1.0}"
read -r -a ENVS <<< "${FALCO_ENVS:-hml prd}"
CORE_RG="rg-falco-core"
KEYS_KV="kv-falco-keys"
KEY_NAME="squad-$SQUAD"
SQUAD_REPO="$OWNER/squad-$SQUAD"
WORKFLOW="$OWNER/falco/.github/workflows/falco.yml"
ISSUER="https://token.actions.githubusercontent.com"
CFG="$FALCO_DIR/config/squads/$SQUAD.json"

# IDs de roles built-in usados na condição do RBAC Administrator
ROLE_KV_SECRETS_OFFICER="b86a8fe4-44ce-4948-aee5-eccb2c155cd7"
ROLE_KV_SECRETS_USER="4633458b-17de-408a-b874-0445c86b69e6"

# shellcheck source=lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

SUB_ID="$(az account show --query id -o tsv)"
TENANT_ID="$(az account show --query tenantId -o tsv)"
LOCATION="$(az group show -n "$CORE_RG" --query location -o tsv)"

norm() { tr -d ' \n\r\t' <<< "$1"; }   # compara condições ignorando espaços/quebras

assign() { # $1 = role, $2 = scope, $3 = principal object id, [$4 = condição]
  local existing id current
  existing="$(az role assignment list --assignee-object-id "$3" --role "$1" --scope "$2" \
    --query '[0].{id:id, condition:condition}' -o json)"
  id="$(jq -r '.id // empty' <<< "${existing:-null}")"
  if [[ -n "$id" ]]; then
    current="$(jq -r '.condition // empty' <<< "$existing")"
    # Fail-closed: se a condição existente não for exatamente a desejada (inclusive ausente), recria.
    if [[ "$(norm "$current")" == "$(norm "${4:-}")" ]]; then
      echo "  = $1"
      return
    fi
    echo "  ~ $1: condição diferente da desejada, recriando"
    az role assignment delete --ids "$id" -o none
  fi
  local extra=()
  [[ -n "${4:-}" ]] && extra=(--condition "$4" --condition-version 2.0)
  az role assignment create --assignee-object-id "$3" --assignee-principal-type ServicePrincipal \
    --role "$1" --scope "$2" "${extra[@]}" -o none
  echo "  + $1"
}

# Condição ABAC: leitura/escrita/remoção de blob só sob tfstate/<squad>/.
# Listar blobs fica liberado (o `terraform init` lista workspaces; List não tem atributo de path) — expõe só nomes.
state_condition() {
  local blobs="Microsoft.Storage/storageAccounts/blobServices/containers/blobs"
  cat <<COND | tr -s ' \n' ' '
((
  !(ActionMatches{'$blobs/read'} AND NOT SubOperationMatches{'Blob.List'})
  AND !(ActionMatches{'$blobs/write'})
  AND !(ActionMatches{'$blobs/delete'})
  AND !(ActionMatches{'$blobs/add/action'})
  AND !(ActionMatches{'$blobs/deleteBlobVersion/action'})
 ) OR (
  @Resource[Microsoft.Storage/storageAccounts/blobServices/containers:name] StringEquals 'tfstate'
  AND @Resource[$blobs:path] StringStartsWith '$SQUAD/'
))
COND
}

# ------------------------------------------------------------------ key
do_key() {
  echo "== chave SOPS $KEY_NAME"
  if ! az keyvault key show --vault-name "$KEYS_KV" -n "$KEY_NAME" -o none 2>/dev/null; then
    az keyvault key create --vault-name "$KEYS_KV" -n "$KEY_NAME" --kty RSA --size 4096 \
      --ops encrypt decrypt --tags squad="$SQUAD" managed_by=falco-bootstrap -o none
    echo "  + criada"
  fi
  echo "  .sops.yaml -> azure_keyvault: $(az keyvault key show --vault-name "$KEYS_KV" -n "$KEY_NAME" --query key.kid -o tsv)"
}

# ------------------------------------------------------------------ identity
do_identity() {
  local kv_id key_scope ref_slug
  platform_unlock
  trap platform_lock EXIT   # identidades e role assignments ficam nos RGs travados
  kv_id="$(az keyvault show -n "$KEYS_KV" --query id -o tsv)"
  key_scope="$kv_id/keys/$KEY_NAME"
  ref_slug="$(sed 's#^refs/tags/##; s#^refs/heads/##; s#[^A-Za-z0-9]#-#g' <<< "$FALCO_REF")"
  # Só pode criar/remover atribuições das roles de segredo do Key Vault (o módulo keyvault usa essas duas).
  local cond="((!(ActionMatches{'Microsoft.Authorization/roleAssignments/write'})) OR (@Request[Microsoft.Authorization/roleAssignments:RoleDefinitionId] ForAnyOfAnyValues:GuidEquals {$ROLE_KV_SECRETS_OFFICER, $ROLE_KV_SECRETS_USER})) AND ((!(ActionMatches{'Microsoft.Authorization/roleAssignments/delete'})) OR (@Resource[Microsoft.Authorization/roleAssignments:RoleDefinitionId] ForAnyOfAnyValues:GuidEquals {$ROLE_KV_SECRETS_OFFICER, $ROLE_KV_SECRETS_USER}))"

  # Prefixo do "sub" definido pelo GitHub para o repo (formato imutável, com IDs: sobrevive a rename
  # e não é reaproveitado se alguém recriar um repo com o mesmo nome).
  local sub_prefix
  sub_prefix="$(gh api "repos/$SQUAD_REPO/actions/oidc/customization/sub" --jq '.sub_claim_prefix // empty')"
  [[ -n "$sub_prefix" ]] || sub_prefix="repo:$SQUAD_REPO"
  echo "== prefixo do sub OIDC: $sub_prefix"

  local env_json="{}"
  for env in "${ENVS[@]}"; do
    local id_name="id-falco-$SQUAD-$env" client_id principal_id sa_id
    echo "== identidade $id_name"
    if ! az identity show -n "$id_name" -g "$CORE_RG" -o none 2>/dev/null; then
      az identity create -n "$id_name" -g "$CORE_RG" -l "$LOCATION" \
        --tags squad="$SQUAD" environment="$env" managed_by=falco-bootstrap -o none
      echo "  + criada"
      sleep 20   # replicação no Entra ID antes do role assignment
    fi
    client_id="$(az identity show -n "$id_name" -g "$CORE_RG" --query clientId -o tsv)"
    principal_id="$(az identity show -n "$id_name" -g "$CORE_RG" --query principalId -o tsv)"

    # Cria resource groups e recursos das squads. (Escopo amplo: pendência registrada no CLAUDE.md.)
    assign "Contributor" "/subscriptions/$SUB_ID" "$principal_id"
    assign "Role Based Access Control Administrator" "/subscriptions/$SUB_ID" "$principal_id" "$cond"
    sa_id="$(az storage account show -n "stfalcotfstate$env" -g "rg-falco-tfstate-$env" --query id -o tsv)"
    # Só os blobs da própria squad (o state de outra squad tem os segredos dela em texto puro).
    assign "Storage Blob Data Contributor" "$sa_id" "$principal_id" "$(state_condition)"
    assign "Key Vault Crypto User" "$key_scope" "$principal_id"

    # Credenciais federadas: só o workflow do Falco nesta versão, chamado pelo repo da squad, em PR ou na main.
    local ctx name subject
    for ctx in pull_request "ref:refs/heads/main"; do
      if [[ "$ctx" == "pull_request" ]]; then name="pr-$ref_slug"; else name="main-$ref_slug"; fi
      subject="$sub_prefix:$ctx:job_workflow_ref:$WORKFLOW@$FALCO_REF"
      if ! az identity federated-credential show -n "$name" --identity-name "$id_name" -g "$CORE_RG" -o none 2>/dev/null; then
        az identity federated-credential create -n "$name" --identity-name "$id_name" -g "$CORE_RG" \
          --issuer "$ISSUER" --subject "$subject" --audiences api://AzureADTokenExchange -o none
        echo "  + federada $name -> $subject"
      else
        echo "  = federada $name"
      fi
    done
    env_json="$(jq -c --arg e "$env" --arg c "$client_id" '.[$e] = {client_id: $c}' <<< "$env_json")"
  done

  local approvers
  approvers="${FALCO_PRD_APPROVERS:-$(gh api user --jq .login)}"
  mkdir -p "$(dirname "$CFG")"
  jq -n --arg repo "$SQUAD_REPO" --arg t "$TENANT_ID" --arg s "$SUB_ID" --argjson envs "$env_json" \
    --arg appr "$approvers" '{
      github_repository: $repo,
      tenant_id: $t,
      subscription_id: $s,
      environments: $envs,
      approvers: {prd: ($appr | split(",") | map(select(length > 0)))}
    }' > "$CFG"
  echo "== gravado ${CFG#"$FALCO_DIR"/} (commitar no repo falco)"
}

# ------------------------------------------------------------------ github
do_github() {
  echo "== GitHub"
  # Repositórios privados do mesmo dono podem usar o workflow reutilizável e a action do Falco.
  gh api -X PUT "repos/$OWNER/falco/actions/permissions/access" -f access_level=user >/dev/null
  echo "  + $OWNER/falco acessível pelos repositórios de $OWNER"
  # O "sub" do token OIDC passa a incluir o workflow chamado — é isso que as credenciais federadas exigem.
  gh api -X PUT "repos/$SQUAD_REPO/actions/oidc/customization/sub" --input - >/dev/null <<'JSON'
{"use_default": false, "include_claim_keys": ["repo", "context", "job_workflow_ref"]}
JSON
  echo "  + $SQUAD_REPO: sub do OIDC = repo + context + job_workflow_ref"
}

case "$STEP" in
  key)      do_key ;;
  identity) do_identity ;;
  github)   do_github ;;
  all)      do_key; do_github; do_identity ;;
  *) echo "etapa inválida: $STEP"; exit 2 ;;
esac
