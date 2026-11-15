# shellcheck shell=bash disable=SC2034  # SC2034: variáveis usadas pelos scripts que fazem source
# Funções comuns dos scripts de bootstrap (source).
#
# Locks ReadOnly nos resource groups da plataforma.
# Defesa em profundidade: hoje as identidades das superintendências só têm Reader na subscription e Contributor
# nos RGs das próprias solutions; o lock garante que, mesmo com permissão a mais por engano, ninguém religue
# shared key no storage de state (lendo os segredos de TODAS as superintendências), troque o kv-falco-keys
# para access policy ou adicione credencial federada na identidade de outra superintendência.
# O lock não atrapalha o plano de dados via Entra ID (state do Terraform, decrypt do SOPS) e
# Contributor não consegue removê-lo. Só a plataforma (Owner) destrava, e os scripts religam ao sair.

FALCO_LOCK_NAME="falco-platform-readonly"

platform_rgs() {
  echo rg-falco-core
  local env
  for env in ${FALCO_ENVS:-hml prd}; do echo "rg-falco-tfstate-$env"; done
}

platform_unlock() {
  local rg
  for rg in $(platform_rgs); do
    if az lock show -n "$FALCO_LOCK_NAME" -g "$rg" -o none 2>/dev/null; then
      az lock delete -n "$FALCO_LOCK_NAME" -g "$rg" -o none
      echo "  (lock removido de $rg)"
    fi
  done
  # Confirma que não sobrou lock (sem isso, as escritas seguintes falham com ScopeLocked).
  for rg in $(platform_rgs); do
    if [[ -n "$(az lock list -g "$rg" --query '[0].name' -o tsv 2>/dev/null)" ]]; then
      echo "ERRO: $rg ainda tem lock ($(az lock list -g "$rg" --query '[].name' -o tsv | tr '\n' ' ')). Remova e rode de novo." >&2
      exit 1
    fi
  done
  sleep 15   # propagação da remoção do lock no ARM
}

platform_lock() {
  local rg
  # Religar os locks não pode ser interrompido por um segundo Ctrl+C (o 1º já disparou este trap de saída):
  # sem isso, um RG da plataforma pode ficar destravado.
  trap '' INT TERM
  for rg in $(platform_rgs); do
    az group show -n "$rg" -o none 2>/dev/null || continue
    az lock create -n "$FALCO_LOCK_NAME" -g "$rg" --lock-type ReadOnly \
      --notes "Plataforma Falco: só os scripts de bootstrap alteram (ver scripts/bootstrap/lib.sh)" -o none
    echo "  (lock ReadOnly em $rg)"
  done
}

# ------------------------------------------------------------------ nomes e IDs comuns
CORE_RG="rg-falco-core"
KEYS_KV="kv-falco-keys"
PLATFORM_ID_PREFIX="id-falco-platform"          # id-falco-platform-<env>: cria os RGs das solutions
PLATFORM_ROLE_NAME="Falco Solution Creator"     # custom role: criar/ler resource groups

# Rede compartilhada (catálogo config/networks.json): o Falco só faz "join" nas subnets, nunca altera a VNet.
NETWORK_RG_PREFIX="rg-falco-network"            # rg-falco-network-<env>: VNet de teste + zonas privatelink
NETWORK_ROLE_NAME="Falco Network Joiner"        # custom role: usar subnets/zonas privadas existentes
NETWORK_LOCK_NAME="falco-network-nodelete"      # CanNotDelete (ReadOnly impediria o join nas subnets)

ROLE_CONTRIBUTOR="b24988ac-6180-42a0-ab88-20f7382dd24c"
ROLE_RBAC_ADMIN="f58310d9-a9f6-439a-9e8d-f62e7b41a168"
ROLE_KV_SECRETS_OFFICER="b86a8fe4-44ce-4948-aee5-eccb2c155cd7"
ROLE_KV_SECRETS_USER="4633458b-17de-408a-b874-0445c86b69e6"

norm() { tr -d ' \n\r\t' <<< "$1"; }   # compara condições ignorando espaços/quebras

# Role assignment idempotente. Fail-closed: se a condição existente não for exatamente a desejada
# (inclusive ausente), recria.
# Uso: assign <role> <scope> <principal object id> <User|Group|ServicePrincipal> [condição]
assign() {
  local role="$1" scope="$2" principal="$3" ptype="$4" cond="${5:-}" existing id current
  existing="$(az role assignment list --assignee-object-id "$principal" --role "$role" --scope "$scope" \
    --query '[0].{id:id, condition:condition}' -o json)"
  id="$(jq -r '.id // empty' <<< "${existing:-null}")"
  if [[ -n "$id" ]]; then
    current="$(jq -r '.condition // empty' <<< "$existing")"
    if [[ "$(norm "$current")" == "$(norm "$cond")" ]]; then
      echo "  = $role"
      return
    fi
    echo "  ~ $role: condição diferente da desejada, recriando"
    az role assignment delete --ids "$id" -o none
  fi
  local extra=()
  [[ -n "$cond" ]] && extra=(--condition "$cond" --condition-version 2.0)
  az role assignment create --assignee-object-id "$principal" --assignee-principal-type "$ptype" \
    --role "$role" --scope "$scope" "${extra[@]}" -o none
  echo "  + $role"
}

# Remove um role assignment se existir (usado para tirar permissões antigas, ex.: Contributor na subscription).
unassign() { # <role> <scope> <principal object id>
  local ids
  ids="$(az role assignment list --assignee-object-id "$3" --role "$1" --scope "$2" --query '[].id' -o tsv)"
  [[ -z "$ids" ]] && return 0
  # shellcheck disable=SC2086
  az role assignment delete --ids $ids -o none
  echo "  - $1 ($2)"
}

# Principals (object IDs) das identidades de superintendência num ambiente, separados por vírgula.
sup_principals() { # <env>
  az identity list -g "$CORE_RG" \
    --query "[?tags.component=='falco-superintendencia' && tags.environment=='$1'].principalId" -o tsv \
    | paste -sd, -
}

# Condição do RBAC Administrator da identidade de plataforma: só atribui/remove Contributor e
# RBAC Administrator, e só para as identidades das superintendências daquele ambiente.
platform_rbac_condition() { # <principals separados por vírgula>
  local roles="$ROLE_CONTRIBUTOR, $ROLE_RBAC_ADMIN" principals="${1//,/, }"
  local ra="Microsoft.Authorization/roleAssignments"
  echo "((!(ActionMatches{'$ra/write'})) OR (@Request[$ra:RoleDefinitionId] ForAnyOfAnyValues:GuidEquals {$roles} AND @Request[$ra:PrincipalId] ForAnyOfAnyValues:GuidEquals {$principals})) AND ((!(ActionMatches{'$ra/delete'})) OR (@Resource[$ra:RoleDefinitionId] ForAnyOfAnyValues:GuidEquals {$roles} AND @Resource[$ra:PrincipalId] ForAnyOfAnyValues:GuidEquals {$principals}))"
}

# Atualiza o RBAC Administrator da identidade de plataforma de um ambiente com a lista atual de superintendências.
# Chamado pelo bootstrap, pelo onboard (identity) e pelo offboard.
platform_rbac_sync() { # <env> <subscription id>
  local env="$1" sub="$2" pid principals
  pid="$(az identity show -n "$PLATFORM_ID_PREFIX-$env" -g "$CORE_RG" --query principalId -o tsv 2>/dev/null)" || {
    echo "  (sem $PLATFORM_ID_PREFIX-$env: rode bootstrap-platform.sh)"; return 0; }
  principals="$(sup_principals "$env")"
  echo "== RBAC da plataforma ($env): superintendências = ${principals:-nenhuma}"
  if [[ -z "$principals" ]]; then
    unassign "Role Based Access Control Administrator" "/subscriptions/$sub" "$pid"
    return 0
  fi
  assign "Role Based Access Control Administrator" "/subscriptions/$sub" "$pid" ServicePrincipal \
    "$(platform_rbac_condition "$principals")"
}

# Condição ABAC de blob no storage de state: leitura/escrita/remoção só em blobs cujo path casa com o padrão.
# Listar blobs fica liberado (o `terraform init` lista workspaces; List não tem atributo de path) — expõe só nomes.
# Uso: state_condition StringStartsWith 'credito/'   |   state_condition StringLike '*/*/hml/solution/*.tfstate'
state_condition() { # <operador> <valor>
  local blobs="Microsoft.Storage/storageAccounts/blobServices/containers/blobs"
  cat <<COND | tr -s ' \n' ' '
((
  !(ActionMatches{'$blobs/read'} AND NOT SubOperationMatches{'Blob.List'})
  AND !(ActionMatches{'$blobs/write'})
  AND !(ActionMatches{'$blobs/delete'})
  AND !(ActionMatches{'$blobs/add/action'})
  AND !(ActionMatches{'$blobs/move/action'})
 ) OR (
  @Resource[Microsoft.Storage/storageAccounts/blobServices/containers:name] StringEquals 'tfstate'
  AND @Resource[$blobs:path] $1 '$2'
))
COND
}
