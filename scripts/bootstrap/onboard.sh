#!/usr/bin/env bash
# Onboarding de uma superintendência no Falco (GitHub Actions + Azure). Idempotente.
#
# Uso: onboard.sh <superintendencia> <etapa>
#   key       chave SOPS "<sup>" no kv-falco-keys; grava sops_key_url no config.
#   devs      grupo do Entra ID grp-falco-<sup>-devs (cria se não existir) com Key Vault Crypto User na chave:
#             é o que deixa o dev rodar `falco encrypt --<sup>`. Membros: FALCO_DEVS (UPNs separados por vírgula).
#   github    libera o uso do workflow/action do Falco pelos repos do dono e customiza o "sub" do OIDC
#             no repo <sup> (inclui job_workflow_ref). Os dois repositórios precisam existir.
#   identity  managed identity por ambiente (id-falco-<sup>-<env>) com Reader na subscription, state só da
#             própria superintendência e a chave dela; credenciais federadas presas ao workflow do Falco na versão
#             FALCO_REF (na identidade da superintendência e na de plataforma); atualiza o RBAC da plataforma.
#             Roda DEPOIS do github: o subject usa o prefixo imutável do repo (repo:<owner>@<id>/<repo>@<id>).
#   all       key, devs, github, identity (nessa ordem)
#   prune     apaga as credenciais federadas de OUTRAS versões do Falco (na identidade da superintendência e na de
#             plataforma), deixando só a de FALCO_REF. Recusa se a main do repo <sup> ainda não usa essa versão
#             (apagar antes derrubaria a pipeline dela). Limite: 20 credenciais por identidade.
#
# Variáveis:
#   FALCO_GH_OWNER       (padrão RodrigoPretes)     dono dos repositórios no GitHub
#   FALCO_REF            (padrão refs/tags/v0.4.1)  versão do Falco aceita pelas credenciais federadas
#   FALCO_PRD_APPROVERS  (padrão: usuário do gh)    logins (separados por vírgula) que aprovam PRD
#   FALCO_DISPLAY_NAME   (padrão: tabela abaixo)    nome de exibição (ex.: "Crédito")
#   FALCO_DEVS           (opcional)                 UPNs a adicionar no grupo de devs
#   FALCO_ENVS           (padrão "hml prd")
#
# Ao lançar uma versão nova do Falco:
#   1. FALCO_REF=refs/tags/vX.Y.Z onboard.sh <sup> identity   (credenciais da nova tag)
#   2. PR no repo <sup> trocando o workflow para @vX.Y.Z (falco init --force) e merge
#   3. FALCO_REF=refs/tags/vX.Y.Z onboard.sh <sup> prune      (apaga as das versões antigas)
set -euo pipefail

SUP="${1:?uso: onboard.sh <superintendencia> <key|devs|github|identity|all|prune>}"
STEP="${2:?uso: onboard.sh <superintendencia> <key|devs|github|identity|all|prune>}"
[[ "$SUP" =~ ^[a-z][a-z0-9]{1,19}$ ]] || { echo "superintendência inválida: $SUP (a-z e 0-9, sem acento nem hífen, até 20)"; exit 2; }

FALCO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
OWNER="${FALCO_GH_OWNER:-RodrigoPretes}"
FALCO_REF="${FALCO_REF:-refs/tags/v0.4.1}"
read -r -a ENVS <<< "${FALCO_ENVS:-hml prd}"
SUP_REPO="$OWNER/$SUP"
WORKFLOW="$OWNER/falco/.github/workflows/falco.yml"
ISSUER="https://token.actions.githubusercontent.com"
CFG="$FALCO_DIR/config/superintendencias/$SUP.json"
DEVS_GROUP="grp-falco-$SUP-devs"

case "$SUP" in
  financeiro) DEFAULT_DISPLAY="Financeiro" ;;
  credito)    DEFAULT_DISPLAY="Crédito" ;;
  estrategia) DEFAULT_DISPLAY="Estratégia" ;;
  *)          DEFAULT_DISPLAY="${SUP^}" ;;
esac
DISPLAY_NAME="${FALCO_DISPLAY_NAME:-$DEFAULT_DISPLAY}"

# shellcheck source=lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

SUB_ID="$(az account show --query id -o tsv)"
TENANT_ID="$(az account show --query tenantId -o tsv)"
LOCATION="$(az group show -n "$CORE_RG" --query location -o tsv)"
KEY_NAME="$SUP"

# Config da superintendência: cada etapa grava só os seus campos (merge), sem apagar os das outras.
cfg_merge() { # <filtro jq> [args do jq...]
  local filter="$1"; shift
  mkdir -p "$(dirname "$CFG")"
  [[ -f "$CFG" ]] || echo '{}' > "$CFG"
  local tmp
  tmp="$(jq "$@" "$filter" "$CFG")"
  jq -n --argjson c "$tmp" --arg n "$SUP" --arg d "$DISPLAY_NAME" --arg r "$SUP_REPO" --arg t "$TENANT_ID" --arg s "$SUB_ID" '
    {name: $n, display_name: $d, github_repository: $r, tenant_id: $t, subscription_id: $s} + $c
    | .name = $n | .github_repository = $r' > "$CFG"
}

key_scope() { echo "$(az keyvault show -n "$KEYS_KV" --query id -o tsv)/keys/$KEY_NAME"; }

# ------------------------------------------------------------------ key
do_key() {
  echo "== chave SOPS $KEY_NAME"
  if ! az keyvault key show --vault-name "$KEYS_KV" -n "$KEY_NAME" -o none 2>/dev/null; then
    az keyvault key create --vault-name "$KEYS_KV" -n "$KEY_NAME" --kty RSA --size 4096 \
      --ops encrypt decrypt --tags superintendencia="$SUP" managed_by=falco-bootstrap -o none
    echo "  + criada"
  fi
  local kid
  kid="$(az keyvault key show --vault-name "$KEYS_KV" -n "$KEY_NAME" --query key.kid -o tsv)"
  cfg_merge '.sops_key_url = $k' --arg k "$kid"
  echo "  sops_key_url: $kid"
}

# ------------------------------------------------------------------ devs
do_devs() {
  echo "== grupo $DEVS_GROUP"
  local gid
  gid="$(az ad group list --display-name "$DEVS_GROUP" --query '[0].id' -o tsv)"
  if [[ -z "$gid" ]]; then
    gid="$(az ad group create --display-name "$DEVS_GROUP" --mail-nickname "$DEVS_GROUP" \
      --description "Devs da superintendência $DISPLAY_NAME no Falco (criptografam com a chave $KEY_NAME)" \
      --query id -o tsv)"
    echo "  + criado"
    sleep 20   # replicação no Entra ID antes do role assignment
  fi
  local upn uid
  IFS=',' read -r -a devs <<< "${FALCO_DEVS:-}"
  for upn in "${devs[@]}"; do
    [[ -z "$upn" ]] && continue
    uid="$(az ad user show --id "$upn" --query id -o tsv)"
    if [[ "$(az ad group member check --group "$gid" --member-id "$uid" --query value -o tsv)" != "true" ]]; then
      az ad group member add --group "$gid" --member-id "$uid"
      echo "  + membro $upn"
    fi
  done
  # Crypto User = encrypt + decrypt na chave da própria superintendência (os segredos são dela).
  # A atribuição fica na chave (rg-falco-core está travado: precisa destravar).
  platform_unlock
  trap platform_lock EXIT
  assign "Key Vault Crypto User" "$(key_scope)" "$gid" Group
  cfg_merge '.devs_group_id = $g | .devs_group = $n' --arg g "$gid" --arg n "$DEVS_GROUP"
}

# ------------------------------------------------------------------ identity
do_identity() {
  local ref_slug sub_prefix
  platform_unlock
  trap platform_lock EXIT   # identidades e role assignments ficam nos RGs travados
  ref_slug="$(sed 's#^refs/tags/##; s#^refs/heads/##; s#[^A-Za-z0-9]#-#g' <<< "$FALCO_REF")"

  # Prefixo do "sub" definido pelo GitHub para o repo (formato imutável, com IDs: sobrevive a rename
  # e não é reaproveitado se alguém recriar um repo com o mesmo nome).
  sub_prefix="$(gh api "repos/$SUP_REPO/actions/oidc/customization/sub" --jq '.sub_claim_prefix // empty')"
  [[ -n "$sub_prefix" ]] || sub_prefix="repo:$SUP_REPO"
  echo "== prefixo do sub OIDC: $sub_prefix"

  fed() { # <identidade> <nome> <contexto>
    local subject="$sub_prefix:$3:job_workflow_ref:$WORKFLOW@$FALCO_REF"
    if az identity federated-credential show -n "$2" --identity-name "$1" -g "$CORE_RG" -o none 2>/dev/null; then
      echo "  = federada $2"
    else
      az identity federated-credential create -n "$2" --identity-name "$1" -g "$CORE_RG" \
        --issuer "$ISSUER" --subject "$subject" --audiences api://AzureADTokenExchange -o none
      echo "  + federada $2 -> $subject"
    fi
  }

  local env
  for env in "${ENVS[@]}"; do
    local id_name="id-falco-$SUP-$env" client_id principal_id sa_id
    echo "== identidade $id_name"
    if ! az identity show -n "$id_name" -g "$CORE_RG" -o none 2>/dev/null; then
      az identity create -n "$id_name" -g "$CORE_RG" -l "$LOCATION" \
        --tags superintendencia="$SUP" environment="$env" component=falco-superintendencia managed_by=falco-bootstrap -o none
      echo "  + criada"
      sleep 20   # replicação no Entra ID antes do role assignment
    fi
    client_id="$(az identity show -n "$id_name" -g "$CORE_RG" --query clientId -o tsv)"
    principal_id="$(az identity show -n "$id_name" -g "$CORE_RG" --query principalId -o tsv)"

    # Isolamento: nada de escrita na subscription. Contributor/RBAC Admin vêm por RG, dados pelo stack "solution".
    unassign "Contributor" "/subscriptions/$SUB_ID" "$principal_id"
    unassign "Role Based Access Control Administrator" "/subscriptions/$SUB_ID" "$principal_id"
    assign "Reader" "/subscriptions/$SUB_ID" "$principal_id" ServicePrincipal   # plan do stack solution no PR
    sa_id="$(az storage account show -n "stfalcotfstate$env" -g "rg-falco-tfstate-$env" --query id -o tsv)"
    # Só os blobs da própria superintendência (o state de outra tem os segredos dela em texto puro).
    assign "Storage Blob Data Contributor" "$sa_id" "$principal_id" ServicePrincipal "$(state_condition StringStartsWith "$SUP/")"
    assign "Key Vault Crypto User" "$(key_scope)" "$principal_id" ServicePrincipal
    # Rede do catálogo: só join nas subnets/zonas privadas (o RG da rede pode não existir se não houver catálogo).
    if az group show -n "$NETWORK_RG_PREFIX-$env" -o none 2>/dev/null; then
      assign "$NETWORK_ROLE_NAME" "$(az group show -n "$NETWORK_RG_PREFIX-$env" --query id -o tsv)" "$principal_id" ServicePrincipal
    fi

    # Credenciais federadas: só o workflow do Falco nesta versão, chamado pelo repo da superintendência.
    fed "$id_name" "pr-$ref_slug" pull_request
    fed "$id_name" "main-$ref_slug" "ref:refs/heads/main"
    # Identidade de plataforma: só apply (main) cria RG. Uma credencial por superintendência e versão.
    if az identity show -n "$PLATFORM_ID_PREFIX-$env" -g "$CORE_RG" -o none 2>/dev/null; then
      echo "== $PLATFORM_ID_PREFIX-$env"
      fed "$PLATFORM_ID_PREFIX-$env" "$SUP-main-$ref_slug" "ref:refs/heads/main"
    else
      echo "ERRO: $PLATFORM_ID_PREFIX-$env não existe. Rode bootstrap-platform.sh antes." >&2
      exit 1
    fi

    cfg_merge '.environments[$e] = {client_id: $c, principal_id: $p}' \
      --arg e "$env" --arg c "$client_id" --arg p "$principal_id"
  done

  # A identidade de plataforma passa a poder dar permissão de RG para a identidade nova.
  for env in "${ENVS[@]}"; do platform_rbac_sync "$env" "$SUB_ID"; done

  local approvers
  approvers="${FALCO_PRD_APPROVERS:-$(gh api user --jq .login)}"
  cfg_merge '.approvers = {prd: ($a | split(",") | map(select(length > 0)))}' --arg a "$approvers"
  echo "== gravado ${CFG#"$FALCO_DIR"/} (commitar no repo falco)"
}

# ------------------------------------------------------------------ github
do_github() {
  echo "== GitHub"
  # Repositórios privados do mesmo dono podem usar o workflow reutilizável e a action do Falco.
  gh api -X PUT "repos/$OWNER/falco/actions/permissions/access" -f access_level=user >/dev/null
  echo "  + $OWNER/falco acessível pelos repositórios de $OWNER"
  # O "sub" do token OIDC passa a incluir o workflow chamado — é isso que as credenciais federadas exigem.
  gh api -X PUT "repos/$SUP_REPO/actions/oidc/customization/sub" --input - >/dev/null <<'JSON'
{"use_default": false, "include_claim_keys": ["repo", "context", "job_workflow_ref"]}
JSON
  echo "  + $SUP_REPO: sub do OIDC = repo + context + job_workflow_ref"
  cfg_merge '.'
}

# ------------------------------------------------------------------ prune
do_prune() {
  local version ref_slug used
  version="${FALCO_REF#refs/tags/}"
  ref_slug="$(sed 's#^refs/tags/##; s#^refs/heads/##; s#[^A-Za-z0-9]#-#g' <<< "$FALCO_REF")"
  # Segurança: só apaga as antigas se a main da superintendência já usa a versão nova.
  used="$(gh api "repos/$SUP_REPO/contents/.github/workflows/falco.yml" --jq .content | base64 -d \
          | grep -oE 'falco\.yml@[^[:space:]]+' | head -n1 || true)"
  if [[ "$used" != "falco.yml@$version" ]]; then
    echo "ERRO: a main de $SUP_REPO usa '${used:-?}', não falco.yml@$version. Migre o workflow antes do prune." >&2
    exit 1
  fi

  platform_unlock
  trap platform_lock EXIT   # identidades ficam no RG travado
  prune_fed() { # <identidade> <regex: credenciais desta superintendência> <regex: as que ficam>
    local name
    while read -r name; do
      [[ -n "$name" && "$name" =~ $2 && ! "$name" =~ $3 ]] || continue
      az identity federated-credential delete -n "$name" --identity-name "$1" -g "$CORE_RG" --yes -o none
      echo "  - federada $name ($1)"
    done < <(az identity federated-credential list --identity-name "$1" -g "$CORE_RG" --query "[].name" -o tsv)
  }
  local env
  for env in "${ENVS[@]}"; do
    echo "== $env: mantendo só $version"
    prune_fed "id-falco-$SUP-$env" '^(pr|main)-' "^(pr|main)-$ref_slug\$"
    prune_fed "$PLATFORM_ID_PREFIX-$env" "^$SUP-main-" "^$SUP-main-$ref_slug\$"
  done
}

case "$STEP" in
  prune)    do_prune ;;
  key)      do_key ;;
  devs)     do_devs ;;
  github)   do_github ;;
  identity) do_identity ;;
  all)      do_key; do_devs; do_github; do_identity ;;
  *) echo "etapa inválida: $STEP"; exit 2 ;;
esac
