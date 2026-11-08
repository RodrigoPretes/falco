#!/usr/bin/env bash
# Infra base do Falco (roda UMA vez, por alguém da plataforma, fora do fluxo das squads).
# Idempotente: pode rodar de novo sem quebrar nada.
#
# Cria:
#   rg-falco-tfstate-<env> + stfalcotfstate<env> (container "tfstate")  -> backend do Terraform por ambiente
#   rg-falco-core + kv-falco-keys                                         -> chaves SOPS (uma por squad)
#   lock ReadOnly nesses resource groups (ver lib.sh)
#
# Uso: bootstrap-platform.sh            (usa a subscription atual do `az`)
# Variáveis opcionais: FALCO_LOCATION (padrão brazilsouth), FALCO_ENVS (padrão "hml prd")
set -euo pipefail

LOCATION="${FALCO_LOCATION:-brazilsouth}"
read -r -a ENVS <<< "${FALCO_ENVS:-hml prd}"
CORE_RG="rg-falco-core"
KEYS_KV="kv-falco-keys"

# shellcheck source=lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

SUB_ID="$(az account show --query id -o tsv)"
ME="$(az ad signed-in-user show --query id -o tsv)"
echo "Subscription: $SUB_ID | executor: $ME | região: $LOCATION"

tags=(managed_by=falco-bootstrap component=falco-platform)

# Resource providers usados pelo Falco (bootstrap e recursos das squads). Subscription nova vem sem eles.
for ns in Microsoft.Storage Microsoft.KeyVault Microsoft.ManagedIdentity; do
  if [[ "$(az provider show -n "$ns" --query registrationState -o tsv)" != "Registered" ]]; then
    echo "Registrando provider $ns..."
    az provider register -n "$ns" --wait -o none
  fi
done

assign() { # $1 = role, $2 = scope, $3 = principal object id, $4 = tipo (User|ServicePrincipal)
  if [[ -z "$(az role assignment list --assignee-object-id "$3" --role "$1" --scope "$2" --query '[0].id' -o tsv)" ]]; then
    az role assignment create --assignee-object-id "$3" --assignee-principal-type "$4" \
      --role "$1" --scope "$2" -o none
    echo "  + $1"
  fi
}

platform_unlock
trap platform_lock EXIT   # relock mesmo se algo falhar no meio

# ------------------------------------------------------------------ tfstate por ambiente
for env in "${ENVS[@]}"; do
  rg="rg-falco-tfstate-$env"
  sa="stfalcotfstate$env"
  echo "== tfstate $env ($rg/$sa)"
  az group create -n "$rg" -l "$LOCATION" --tags "${tags[@]}" environment="$env" -o none

  if ! az storage account show -n "$sa" -g "$rg" -o none 2>/dev/null; then
    az storage account create -n "$sa" -g "$rg" -l "$LOCATION" \
      --sku Standard_LRS --kind StorageV2 --https-only true --min-tls-version TLS1_2 \
      --allow-blob-public-access false \
      --allow-shared-key-access false \
      --tags "${tags[@]}" environment="$env" -o none
  fi
  # O state contém segredos em texto puro (decisão consciente): versionamento + soft delete para recuperar.
  az storage account blob-service-properties update -n "$sa" -g "$rg" \
    --enable-versioning true \
    --enable-delete-retention true --delete-retention-days 30 \
    --enable-container-delete-retention true --container-delete-retention-days 30 -o none
  # Container pelo plano de controle (não depende de role de dados nem de shared key).
  az storage container-rm create --storage-account "$sa" -g "$rg" -n tfstate --public-access off -o none

  # Quem roda o bootstrap pode inspecionar os states (diagnóstico). As SCs das squads recebem acesso no onboard.
  assign "Storage Blob Data Contributor" "$(az storage account show -n "$sa" -g "$rg" --query id -o tsv)" "$ME" User
done

# ------------------------------------------------------------------ Key Vault das chaves SOPS
echo "== chaves SOPS ($CORE_RG/$KEYS_KV)"
az group create -n "$CORE_RG" -l "$LOCATION" --tags "${tags[@]}" -o none
if ! az keyvault show -n "$KEYS_KV" -g "$CORE_RG" -o none 2>/dev/null; then
  az keyvault create -n "$KEYS_KV" -g "$CORE_RG" -l "$LOCATION" \
    --enable-rbac-authorization true --enable-purge-protection true --retention-days 90 \
    --tags "${tags[@]}" -o none
fi
# Plataforma cria/rotaciona as chaves das squads.
assign "Key Vault Crypto Officer" "$(az keyvault show -n "$KEYS_KV" -g "$CORE_RG" --query id -o tsv)" "$ME" User

echo
echo "Pronto. Backends: $(printf 'stfalcotfstate%s ' "${ENVS[@]}")| chaves: https://$KEYS_KV.vault.azure.net"
echo "Confira config/backends.json (resource group / storage de cada ambiente)."
