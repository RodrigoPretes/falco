#!/usr/bin/env bash
# Infra base do Falco (roda UMA vez, por alguém da plataforma, fora do fluxo das superintendências).
# Idempotente: pode rodar de novo sem quebrar nada.
#
# Cria:
#   rg-falco-tfstate-<env> + stfalcotfstate<env> (container "tfstate")  -> backend do Terraform por ambiente
#   rg-falco-core + kv-falco-keys                                         -> chaves SOPS (uma por superintendência)
#   id-falco-platform-<env> + custom role "Falco Solution Creator"        -> cria os RGs das solutions (isolamento)
#   config/platform.json                                                  -> client IDs da identidade de plataforma
#   lock ReadOnly nesses resource groups (ver lib.sh)
#   custom role "Falco Network Joiner"                                    -> join nas subnets (onboard.sh identity)
# A rede de teste do catálogo fica em scripts/bootstrap/test-network.sh (up/down/status: só paga quando estiver no ar).
#
# Uso: bootstrap-platform.sh            (usa a subscription atual do `az`)
# Variáveis opcionais: FALCO_LOCATION (padrão brazilsouth), FALCO_ENVS (padrão "hml prd")
set -euo pipefail

LOCATION="${FALCO_LOCATION:-brazilsouth}"
read -r -a ENVS <<< "${FALCO_ENVS:-hml prd}"
FALCO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"

# shellcheck source=lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

SUB_ID="$(az account show --query id -o tsv)"
ME="$(az ad signed-in-user show --query id -o tsv)"
echo "Subscription: $SUB_ID | executor: $ME | região: $LOCATION"

tags=(managed_by=falco-bootstrap component=falco-platform)

# Resource providers usados pelo Falco (bootstrap e recursos das superintendências). Subscription nova vem sem eles.
# As stacks usam resource_provider_registrations = "none": tipo novo que precise de outro provider entra nesta lista.
for ns in Microsoft.Storage Microsoft.KeyVault Microsoft.ManagedIdentity Microsoft.Network Microsoft.Web \
  Microsoft.ServiceBus Microsoft.DBforPostgreSQL Microsoft.DBforMySQL Microsoft.Compute Microsoft.ContainerRegistry; do
  if [[ "$(az provider show -n "$ns" --query registrationState -o tsv)" != "Registered" ]]; then
    echo "Registrando provider $ns..."
    az provider register -n "$ns" --wait -o none
  fi
done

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

  # Quem roda o bootstrap pode inspecionar os states (diagnóstico). As identidades das superintendências recebem acesso no onboard.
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
# Plataforma cria/rotaciona as chaves das superintendências.
assign "Key Vault Crypto Officer" "$(az keyvault show -n "$KEYS_KV" -g "$CORE_RG" --query id -o tsv)" "$ME" User

# ------------------------------------------------------------------ identidade de plataforma (isolamento)
# As identidades das superintendências NÃO têm escrita na subscription (só Reader). Quem cria o resource group de
# uma solution é a identidade de plataforma, no apply do stack "solution", e ela só consegue:
#   - criar/ler resource groups (custom role abaixo) e ler a subscription (Reader);
#   - atribuir Contributor / RBAC Administrator às identidades das superintendências (condição em lib.sh);
#   - ler/gravar states de solution (*/*/<env>/solution/*.tfstate) no storage de state.
# Credenciais federadas: só a main dos repos das superintendências, no workflow do Falco na tag (onboard.sh identity).
echo "== custom role \"$PLATFORM_ROLE_NAME\""
role_json="$(jq -n --arg n "$PLATFORM_ROLE_NAME" --arg s "/subscriptions/$SUB_ID" '{
  Name: $n,
  IsCustom: true,
  Description: "Falco: cria resource groups das solutions (usada só pelas identidades id-falco-platform-hml e -prd).",
  Actions: ["Microsoft.Resources/subscriptions/resourceGroups/read", "Microsoft.Resources/subscriptions/resourceGroups/write"],
  NotActions: [], DataActions: [], NotDataActions: [],
  AssignableScopes: [$s]
}')"
if [[ -z "$(az role definition list --custom-role-only true --name "$PLATFORM_ROLE_NAME" --query '[0].name' -o tsv)" ]]; then
  az role definition create --role-definition "$role_json" -o none
  echo "  + criada"
  sleep 30   # replicação da role antes do assignment
else
  # Atualização pelo id: o az (>= 2.9x) exige "roleName" no JSON, além do "Name" usado na criação.
  role_id="$(az role definition list --custom-role-only true --name "$PLATFORM_ROLE_NAME" --query '[0].id' -o tsv)"
  az role definition update --role-definition "$(jq --arg id "$role_id" '. + {id: $id, roleName: .Name}' <<< "$role_json")" -o none
  echo "  = atualizada"
fi

platform_json="{}"
for env in "${ENVS[@]}"; do
  id_name="$PLATFORM_ID_PREFIX-$env"
  echo "== identidade $id_name"
  if ! az identity show -n "$id_name" -g "$CORE_RG" -o none 2>/dev/null; then
    az identity create -n "$id_name" -g "$CORE_RG" -l "$LOCATION" \
      --tags "${tags[@]}" environment="$env" -o none
    echo "  + criada"
    sleep 20   # replicação no Entra ID antes do role assignment
  fi
  pid="$(az identity show -n "$id_name" -g "$CORE_RG" --query principalId -o tsv)"
  cid="$(az identity show -n "$id_name" -g "$CORE_RG" --query clientId -o tsv)"
  assign "Reader" "/subscriptions/$SUB_ID" "$pid" ServicePrincipal
  assign "$PLATFORM_ROLE_NAME" "/subscriptions/$SUB_ID" "$pid" ServicePrincipal
  sa_id="$(az storage account show -n "stfalcotfstate$env" -g "rg-falco-tfstate-$env" --query id -o tsv)"
  # Só states de solution (<sup>/<solution>/<env>/solution/<solution>.tfstate). No ABAC o "*" também casa "/":
  # ancorar no "/<env>/solution/" evita casar, por exemplo, credito/solution/hml/keyvault/kv.tfstate
  # (state de Key Vault, com segredos) de uma solution chamada "solution".
  assign "Storage Blob Data Contributor" "$sa_id" "$pid" ServicePrincipal \
    "$(state_condition StringLike "*/*/$env/solution/*.tfstate")"
  platform_rbac_sync "$env" "$SUB_ID"
  platform_json="$(jq -c --arg e "$env" --arg c "$cid" --arg p "$pid" '.environments[$e] = {client_id: $c, principal_id: $p}' <<< "$platform_json")"
done
jq . <<< "$platform_json" > "$FALCO_DIR/config/platform.json"
echo "== gravado config/platform.json (commitar no repo falco)"

# ------------------------------------------------------------------ rede (catálogo config/networks.json)
# As superintendências usam subnets EXISTENTES (escolhidas pela chave do catálogo) e só recebem "join" nelas.
# Sem escrita de registros nas zonas privadas: elas são compartilhadas entre superintendências e um A/write
# permitiria sobrescrever o registro do private endpoint de outra (sequestro de DNS). Os registros são gravados
# pelo próprio Azure (DNS zone group do private endpoint / Flexible Server) com o join na zona.
echo "== custom role \"$NETWORK_ROLE_NAME\""
net_role_json="$(jq -n --arg n "$NETWORK_ROLE_NAME" --arg s "/subscriptions/$SUB_ID" '{
  Name: $n,
  IsCustom: true,
  Description: "Falco: usar subnets e zonas DNS privadas existentes (VNet integration, VNet injection, private endpoint, NIC). Não altera VNet/subnet.",
  Actions: [
    "Microsoft.Network/virtualNetworks/read",
    "Microsoft.Network/virtualNetworks/subnets/read",
    "Microsoft.Network/virtualNetworks/subnets/join/action",
    "Microsoft.Network/privateDnsZones/read",
    "Microsoft.Network/privateDnsZones/join/action",
    "Microsoft.Network/privateDnsZones/virtualNetworkLinks/read",
    "Microsoft.Network/privateDnsZones/A/read"
  ],
  NotActions: [], DataActions: [], NotDataActions: [],
  AssignableScopes: [$s]
}')"
if [[ -z "$(az role definition list --custom-role-only true --name "$NETWORK_ROLE_NAME" --query '[0].name' -o tsv)" ]]; then
  az role definition create --role-definition "$net_role_json" -o none
  echo "  + criada"
else
  net_role_id="$(az role definition list --custom-role-only true --name "$NETWORK_ROLE_NAME" --query '[0].id' -o tsv)"
  az role definition update --role-definition "$(jq --arg id "$net_role_id" '. + {id: $id, roleName: .Name}' <<< "$net_role_json")" -o none
  echo "  = atualizada"
fi

# A rede de TESTE (VNet, subnets, zonas privatelink) tem custo fixo e NÃO é criada aqui: suba só quando for
# testar com scripts/bootstrap/test-network.sh up (e desça com ... down).

echo
echo "Pronto. Backends: $(printf 'stfalcotfstate%s ' "${ENVS[@]}")| chaves: https://$KEYS_KV.vault.azure.net"
echo "Confira config/backends.json (resource group / storage de cada ambiente)."
