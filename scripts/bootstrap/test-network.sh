#!/usr/bin/env bash
# Rede de TESTE do catálogo (config/networks.json): sobe só quando for testar recursos com rede privada
# (storage, Service Bus/ACR Premium, webapp, bancos, VM) e desce depois, para não pagar à toa.
#
# Uso:
#   test-network.sh up       cria rg-falco-network-<env> + vnet-falco-<env> + subnets + zonas privatelink,
#                            grava config/networks.json e dá "Falco Network Joiner" às identidades das superintendências
#   test-network.sh down     apaga os rg-falco-network-<env> (tudo dentro deles; custo volta a zero)
#   test-network.sh status   mostra o que existe e o custo fixo estimado
#   test-network.sh catalog  só grava config/networks.json (IDs pelos nomes fixos; não cria nada no Azure)
#
# Variáveis opcionais: FALCO_ENVS (padrão "hml prd"). Ex.: FALCO_ENVS=hml test-network.sh up  (metade do custo)
#
# Custo fixo enquanto estiver "up": as zonas DNS privadas (~US$ 0,50 por zona/mês, 8 por ambiente). VNet, subnets,
# links e role assignments não cobram. Recursos que as superintendências criarem dentro da rede (private endpoints,
# bancos, VMs) são cobrados à parte e PRECISAM ser removidos antes do "down" (a subnet em uso não é apagada).
#
# O catálogo não muda entre "down" e "up": os IDs são sempre os mesmos (mesmos nomes de RG/VNet/subnet/zona). Por isso
# config/networks.json é commitado uma vez (release do Falco) e continua valendo; com a rede "down", só o apply falha.
#
# Pré-requisito: bootstrap-platform.sh já rodou (custom role "Falco Network Joiner"). Roda com usuário Owner.
set -euo pipefail

ACTION="${1:?uso: test-network.sh <up|down|status|catalog>}"
read -r -a ENVS <<< "${FALCO_ENVS:-hml prd}"
FALCO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
LOCATION="brazilsouth"   # região dos resource groups (metadados); a VNet fica na região padrão do ambiente

# shellcheck source=lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

tags=(managed_by=falco-bootstrap component=falco-test-network)

# Sub-recursos do Private Link usados pelos tipos do Falco.
PRIVATE_ZONES=(privatelink.postgres.database.azure.com privatelink.mysql.database.azure.com
  privatelink.blob.core.windows.net privatelink.queue.core.windows.net privatelink.file.core.windows.net
  privatelink.servicebus.windows.net privatelink.azurecr.io privatelink.vaultcore.azure.net)

# Faixa fixa por ambiente (não depende da ordem de FALCO_ENVS).
env_prefix() {
  case "$1" in
    hml) echo 10.10 ;;
    prd) echo 10.20 ;;
    *) echo "ambiente desconhecido: $1" >&2; exit 2 ;;
  esac
}

# <subnet> <sufixo do CIDR> <purpose> <delegação|->
SUBNETS="snet-appservice 1 appservice Microsoft.Web/serverFarms
snet-postgresql 2 postgresql Microsoft.DBforPostgreSQL/flexibleServers
snet-mysql 3 mysql Microsoft.DBforMySQL/flexibleServers
snet-privateendpoints 4 privateendpoint -
snet-vm 5 vm -"

# Catálogo pelos nomes fixos (mesmo resultado com a rede no ar ou não): subnets e zonas dos ambientes de FALCO_ENVS.
# Ambientes fora de FALCO_ENVS ficam como estão no arquivo.
write_catalog() {
  local sub networks_json env rg vnet region base snet n purpose delegation zone
  sub="$(az account show --query id -o tsv)"
  networks_json="$(jq '{environments: (.environments // {})}' "$FALCO_DIR/config/networks.json")"
  for env in "${ENVS[@]}"; do
    rg="$NETWORK_RG_PREFIX-$env"
    vnet="vnet-falco-$env"
    region="$(jq -r --arg e "$env" '.defaults[$e]' "$FALCO_DIR/config/regions.json")"
    base="/subscriptions/$sub/resourceGroups/$rg/providers/Microsoft.Network"
    networks_json="$(jq --arg e "$env" '.environments[$e] = {subnets: {}, private_dns_zones: {}}' <<< "$networks_json")"
    while read -r snet n purpose delegation; do
      networks_json="$(jq --arg e "$env" --arg k "falco-teste-$purpose" --arg id "$base/virtualNetworks/$vnet/subnets/$snet" \
        --arg r "$region" --arg p "$purpose" --arg l "VNet de teste do Falco ($vnet/$snet)" \
        '.environments[$e].subnets[$k] = {id: $id, region: $r, purpose: $p, label: $l}' <<< "$networks_json")"
    done <<< "$SUBNETS"
    for zone in "${PRIVATE_ZONES[@]}"; do
      networks_json="$(jq --arg e "$env" --arg z "$zone" --arg id "$base/privateDnsZones/$zone" \
        '.environments[$e].private_dns_zones[$z] = $id' <<< "$networks_json")"
    done
  done
  jq --arg l "$(jq -r '."_leia-me"' "$FALCO_DIR/config/networks.json")" '{"_leia-me": $l} + .' <<< "$networks_json" \
    > "$FALCO_DIR/config/networks.json"
  echo "== gravado config/networks.json. Se mudou (git diff), commitar no repo falco e lançar release."
}

do_up() {
  if [[ -z "$(az role definition list --custom-role-only true --name "$NETWORK_ROLE_NAME" --query '[0].name' -o tsv)" ]]; then
    echo "ERRO: custom role \"$NETWORK_ROLE_NAME\" não existe. Rode bootstrap-platform.sh antes." >&2
    exit 1
  fi
  local env rg vnet region prefix snet n purpose delegation vnet_id zone principals pid
  for env in "${ENVS[@]}"; do
    rg="$NETWORK_RG_PREFIX-$env"
    vnet="vnet-falco-$env"
    region="$(jq -r --arg e "$env" '.defaults[$e]' "$FALCO_DIR/config/regions.json")"
    prefix="$(env_prefix "$env")"
    echo "== rede de teste $env ($rg/$vnet em $region, $prefix.0.0/16)"
    az group create -n "$rg" -l "$LOCATION" --tags "${tags[@]}" environment="$env" -o none
    az network vnet show -g "$rg" -n "$vnet" -o none 2>/dev/null || \
      az network vnet create -g "$rg" -n "$vnet" -l "$region" --address-prefixes "$prefix.0.0/16" \
        --tags "${tags[@]}" environment="$env" -o none

    while read -r snet n purpose delegation; do
      if ! az network vnet subnet show -g "$rg" --vnet-name "$vnet" -n "$snet" -o none 2>/dev/null; then
        local args=()
        [[ "$delegation" != "-" ]] && args=(--delegations "$delegation")
        az network vnet subnet create -g "$rg" --vnet-name "$vnet" -n "$snet" --address-prefixes "$prefix.$n.0/24" "${args[@]}" -o none
        echo "  + $snet ($prefix.$n.0/24)"
      fi
    done <<< "$SUBNETS"

    vnet_id="$(az network vnet show -g "$rg" -n "$vnet" --query id -o tsv)"
    for zone in "${PRIVATE_ZONES[@]}"; do
      az network private-dns zone show -g "$rg" -n "$zone" -o none 2>/dev/null || \
        az network private-dns zone create -g "$rg" -n "$zone" --tags "${tags[@]}" environment="$env" -o none
      az network private-dns link vnet show -g "$rg" -z "$zone" -n "link-$vnet" -o none 2>/dev/null || \
        az network private-dns link vnet create -g "$rg" -z "$zone" -n "link-$vnet" -v "$vnet_id" -e false -o none
    done
    echo "  = ${#PRIVATE_ZONES[@]} zonas privatelink linkadas"

    # Identidades das superintendências: só join nas subnets/zonas (role assignment some junto com o RG no down).
    principals="$(sup_principals "$env")"
    for pid in ${principals//,/ }; do
      assign "$NETWORK_ROLE_NAME" "$(az group show -n "$rg" --query id -o tsv)" "$pid" ServicePrincipal
    done

    az lock create -n "$NETWORK_LOCK_NAME" -g "$rg" --lock-type CanNotDelete \
      --notes "Plataforma Falco: rede de teste (scripts/bootstrap/test-network.sh down para remover)" -o none
  done
  write_catalog
  echo "   Custo fixo enquanto estiver no ar: ~US\$ $(( ${#ENVS[@]} * ${#PRIVATE_ZONES[@]} / 2 ))/mês (zonas DNS privadas)."
  echo "   Ao terminar os testes: remova os recursos criados nas subnets e rode: test-network.sh down"
}

do_down() {
  local env rg in_use
  for env in "${ENVS[@]}"; do
    rg="$NETWORK_RG_PREFIX-$env"
    if ! az group show -n "$rg" -o none 2>/dev/null; then
      echo "== $rg não existe (nada a fazer)"
      continue
    fi
    # Subnet com NIC/private endpoint/integração de app em uso não é apagada: avisa antes de tentar.
    in_use="$(az network vnet list -g "$rg" \
      --query "[].subnets[?ipConfigurations || serviceAssociationLinks || privateEndpoints][].name" -o tsv 2>/dev/null || true)"
    if [[ -n "$in_use" ]]; then
      echo "ERRO: subnets em uso em $rg: $(tr '\n' ' ' <<< "$in_use")" >&2
      echo "      Remova antes os recursos das superintendências que usam a rede (private endpoints, apps, bancos, VMs)." >&2
      exit 1
    fi
    echo "== apagando $rg (VNet, subnets, zonas privatelink e role assignments do RG)"
    if az lock show -n "$NETWORK_LOCK_NAME" -g "$rg" -o none 2>/dev/null; then
      az lock delete -n "$NETWORK_LOCK_NAME" -g "$rg" -o none
      sleep 15   # propagação da remoção do lock
    fi
    az group delete -n "$rg" --yes -o none
    echo "  - removido"
  done
  echo
  echo "Rede de teste removida. config/networks.json não muda (mesmos IDs no próximo 'up')."
}

do_status() {
  local env rg zones
  for env in "${ENVS[@]}"; do
    rg="$NETWORK_RG_PREFIX-$env"
    if az group show -n "$rg" -o none 2>/dev/null; then
      zones="$(az network private-dns zone list -g "$rg" --query 'length(@)' -o tsv)"
      echo "$env: NO AR ($rg, $zones zonas privatelink, ~US\$ $(( zones / 2 ))/mês)"
    else
      echo "$env: fora do ar (custo zero)"
    fi
  done
}

case "$ACTION" in
  up) do_up ;;
  down) do_down ;;
  status) do_status ;;
  catalog) write_catalog ;;
  *) echo "uso: test-network.sh <up|down|status|catalog>" >&2; exit 2 ;;
esac
