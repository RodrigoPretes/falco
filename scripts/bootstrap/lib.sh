# shellcheck shell=bash
# Funções comuns dos scripts de bootstrap (source).
#
# Locks ReadOnly nos resource groups da plataforma.
# As identidades das squads têm Contributor na subscription; sem o lock elas poderiam, por exemplo,
# religar shared key no storage de state e listar as chaves (lendo os segredos de TODAS as squads),
# trocar o kv-falco-keys para access policy ou adicionar credencial federada na identidade de outra squad.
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
  for rg in $(platform_rgs); do
    az group show -n "$rg" -o none 2>/dev/null || continue
    az lock create -n "$FALCO_LOCK_NAME" -g "$rg" --lock-type ReadOnly \
      --notes "Plataforma Falco: só os scripts de bootstrap alteram (ver scripts/bootstrap/lib.sh)" -o none
    echo "  (lock ReadOnly em $rg)"
  done
}
