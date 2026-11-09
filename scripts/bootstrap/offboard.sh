#!/usr/bin/env bash
# Remove uma superintendência do Falco (Azure + GitHub). Roda com Owner, por alguém da plataforma.
# NÃO é terraform destroy: apaga os resource groups da superintendência direto pelo az.
#
# Uso: offboard.sh <superintendencia>
#
# Apaga:
#   1. resource groups com tag superintendencia=<sup> (ou a tag antiga squad=<sup>) — Key Vaults vão para soft delete
#   2. role assignments e identidades id-falco-<sup>-<env>; credenciais federadas dela na identidade de plataforma
#   3. states em tfstate/<sup>/ nos storages de cada ambiente (ficam no soft delete do storage por 30 dias)
#   4. chave SOPS (<sup> ou a antiga squad-<sup>; soft delete + purge protection) e o grupo grp-falco-<sup>-devs
#   5. config/superintendencias/<sup>.json
#   6. arquiva o repositório no GitHub (<sup> ou squad-<sup>)
#
# Variáveis: FALCO_GH_OWNER (padrão RodrigoPretes), FALCO_ENVS (padrão "hml prd"), FALCO_YES=1 (sem confirmação)
set -euo pipefail

SUP="${1:?uso: offboard.sh <superintendencia>}"
[[ "$SUP" =~ ^[a-z0-9-]+$ ]] || { echo "superintendência inválida: $SUP"; exit 2; }

FALCO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
OWNER="${FALCO_GH_OWNER:-RodrigoPretes}"
read -r -a ENVS <<< "${FALCO_ENVS:-hml prd}"

# shellcheck source=lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

SUB_ID="$(az account show --query id -o tsv)"

# ------------------------------------------------------------------ inventário
mapfile -t RGS < <(az group list --query \
  "[?tags.superintendencia=='$SUP' || tags.squad=='$SUP'].name" -o tsv)
IDS=()
for env in "${ENVS[@]}"; do
  az identity show -n "id-falco-$SUP-$env" -g "$CORE_RG" -o none 2>/dev/null && IDS+=("id-falco-$SUP-$env")
done
KEYS=()
for k in "$SUP" "squad-$SUP"; do
  az keyvault key show --vault-name "$KEYS_KV" -n "$k" -o none 2>/dev/null && KEYS+=("$k")
done
GROUP_ID="$(az ad group list --display-name "grp-falco-$SUP-devs" --query '[0].id' -o tsv)"
REPOS=()
for r in "$SUP" "squad-$SUP"; do
  gh repo view "$OWNER/$r" --json name >/dev/null 2>&1 && REPOS+=("$OWNER/$r")
done

echo "Superintendência: $SUP (subscription $SUB_ID)"
echo "  resource groups:  ${RGS[*]:-nenhum}"
echo "  identidades:      ${IDS[*]:-nenhuma}"
echo "  states:           tfstate/$SUP/ em $(printf 'stfalcotfstate%s ' "${ENVS[@]}")"
echo "  chaves SOPS:      ${KEYS[*]:-nenhuma}"
echo "  grupo de devs:    ${GROUP_ID:+grp-falco-$SUP-devs}"
echo "  repositórios:     ${REPOS[*]:-nenhum} (serão ARQUIVADOS, não apagados)"
echo
if [[ "${FALCO_YES:-}" != "1" ]]; then
  read -r -p "Isso APAGA os recursos acima. Digite o nome da superintendência para confirmar: " answer
  [[ "$answer" == "$SUP" ]] || { echo "Cancelado."; exit 1; }
fi

# ------------------------------------------------------------------ 1. resource groups
for rg in "${RGS[@]}"; do
  echo "== apagando $rg"
  az group delete -n "$rg" --yes -o none
done

platform_unlock
trap platform_lock EXIT

# ------------------------------------------------------------------ 2. identidades
for id_name in "${IDS[@]}"; do
  echo "== $id_name"
  pid="$(az identity show -n "$id_name" -g "$CORE_RG" --query principalId -o tsv)"
  # Sem isso sobram role assignments órfãos ("Unknown") na subscription, nos storages e na chave.
  mapfile -t ras < <(az role assignment list --assignee "$pid" --all --query '[].id' -o tsv)
  if (( ${#ras[@]} > 0 )); then
    az role assignment delete --ids "${ras[@]}" -o none
    echo "  - ${#ras[@]} role assignment(s)"
  fi
  az identity delete -n "$id_name" -g "$CORE_RG" -o none
  echo "  - identidade"
done
for env in "${ENVS[@]}"; do
  plat="$PLATFORM_ID_PREFIX-$env"
  az identity show -n "$plat" -g "$CORE_RG" -o none 2>/dev/null || continue
  while read -r fc; do
    [[ -z "$fc" ]] && continue
    az identity federated-credential delete -n "$fc" --identity-name "$plat" -g "$CORE_RG" --yes -o none
    echo "  - federada $fc ($plat)"
  done < <(az identity federated-credential list --identity-name "$plat" -g "$CORE_RG" \
    --query "[?starts_with(name, '$SUP-')].name" -o tsv)
  platform_rbac_sync "$env" "$SUB_ID"
done

# ------------------------------------------------------------------ 3. states
for env in "${ENVS[@]}"; do
  echo "== states tfstate/$SUP/ em stfalcotfstate$env"
  az storage blob delete-batch --account-name "stfalcotfstate$env" --source tfstate \
    --pattern "$SUP/*" --auth-mode login -o none
done

# ------------------------------------------------------------------ 4. chave e grupo
for k in "${KEYS[@]}"; do
  az keyvault key delete --vault-name "$KEYS_KV" -n "$k" -o none
  echo "== chave $k apagada (soft delete; purge protection mantém por 90 dias)"
done
if [[ -n "$GROUP_ID" ]]; then
  mapfile -t ras < <(az role assignment list --assignee "$GROUP_ID" --all --query '[].id' -o tsv)
  (( ${#ras[@]} > 0 )) && az role assignment delete --ids "${ras[@]}" -o none
  az ad group delete --group "$GROUP_ID"
  echo "== grupo grp-falco-$SUP-devs apagado"
fi

# ------------------------------------------------------------------ 5. config
for f in "$FALCO_DIR/config/superintendencias/$SUP.json" "$FALCO_DIR/config/squads/$SUP.json"; do
  [[ -f "$f" ]] && rm -f "$f" && echo "== removido ${f#"$FALCO_DIR"/} (commitar no repo falco)"
done

# ------------------------------------------------------------------ 6. GitHub
for r in "${REPOS[@]}"; do
  gh repo archive "$r" --yes
  echo "== $r arquivado"
done

echo
echo "Pronto. Key Vaults apagados ficam em soft delete (nomes reservados até expirar): az keyvault list-deleted"
