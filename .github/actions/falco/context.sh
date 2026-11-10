#!/usr/bin/env bash
# Monta o contexto de execução do Falco no GitHub Actions:
# superintendência (pelo nome do repo), diretórios, ref base do diff, identidade Azure do ambiente e backend do state.
# Exporta variáveis para os próximos steps via $GITHUB_ENV e outputs via $GITHUB_OUTPUT.
set -euo pipefail

FALCO_DIR="$(cd "$GITHUB_ACTION_PATH/../../.." && pwd)"
SUP_DIR="$GITHUB_WORKSPACE/$INPUT_REPO_PATH"
CMD="$INPUT_COMMAND"
ENV_NAME="$INPUT_ENVIRONMENT"

err() { echo "::error::$*"; exit 1; }

case "$CMD" in
  validate) ;;
  plan|apply|approve) [[ "$ENV_NAME" == "hml" || "$ENV_NAME" == "prd" ]] || err "environment inválido: '$ENV_NAME'" ;;
  gate|merge|report) ;;   # falco apply (gate, merge) e mensagens no PR: sem diff, sem Azure
  *) err "command inválido: '$CMD'" ;;
esac

# Convenção: o nome do repositório É a superintendência (ex.: RodrigoPretes/credito -> credito).
# Não é um input: não dá para se passar por outra. Só vale se houver onboarding (config) para ESTE repositório.
SUP="${GITHUB_REPOSITORY#*/}"
[[ "$SUP" =~ ^[a-z][a-z0-9]{1,19}$ ]] || err "nome de repositório inválido para uma superintendência: $SUP"

SUP_CFG="$FALCO_DIR/config/superintendencias/$SUP.json"
[[ -f "$SUP_CFG" ]] || err "'$SUP' não tem onboarding no Falco (falta config/superintendencias/$SUP.json)"
[[ "$(jq -r .github_repository "$SUP_CFG")" == "$GITHUB_REPOSITORY" ]] \
  || err "config/superintendencias/$SUP.json não pertence a $GITHUB_REPOSITORY"

# Base do diff: no PR o checkout é o merge commit (HEAD^1 = main); no push, exatamente o intervalo do push;
# no "falco apply" (issue_comment) o checkout é o head do PR e o gate garantiu que ele está em dia com a main,
# então a base é a ponta da main (= mesmo diff que o PR mostra).
BASE_REF="HEAD^1"
if [[ "$CMD" =~ ^(gate|merge|report)$ ]]; then
  BASE_REF=""
elif [[ "$GITHUB_EVENT_NAME" == "issue_comment" ]]; then
  BASE_REF="$(git -C "$SUP_DIR" merge-base origin/main HEAD)" || err "não achei a base do PR (merge-base com origin/main)"
elif [[ "$GITHUB_EVENT_NAME" == "push" ]]; then
  if [[ -z "${EVENT_BEFORE:-}" || "$EVENT_BEFORE" =~ ^0+$ ]]; then
    BASE_REF="$(git -C "$SUP_DIR" hash-object -t tree /dev/null)"   # primeiro push: compara com a árvore vazia
  else
    BASE_REF="$EVENT_BEFORE"
  fi
fi

{
  echo "FALCO_DIR=$FALCO_DIR"
  echo "SUP_DIR=$SUP_DIR"
  echo "FALCO_SUPERINTENDENCIA=$SUP"
  echo "FALCO_SUP_CONFIG=$SUP_CFG"
  echo "FALCO_BASE_REF=$BASE_REF"
} >> "$GITHUB_ENV"

tools="check-jsonschema"   # validate
changed=""
export FALCO_DIR SUP_DIR FALCO_SUPERINTENDENCIA="$SUP" FALCO_BASE_REF="$BASE_REF"
if [[ "$CMD" =~ ^(gate|merge|report)$ ]]; then
  tools=""
elif [[ "$CMD" == "validate" ]]; then
  # Todos os ambientes, incluindo remoções (o require-pr só roda se houver JSON mexido).
  # Sem `|| true` no diff: se ele falhar, o job TEM que quebrar.
  changed_list="$(bash "$FALCO_DIR/scripts/falco-run.sh" changed all)"
  changed="$(grep -c . <<< "$changed_list" || true)"
  echo "Arquivos alterados nas pastas de solution: $changed"
else
  # Sem `|| true` no diff: se ele falhar, o job TEM que quebrar (senão "passa" sem aplicar nada).
  changed_list="$(bash "$FALCO_DIR/scripts/falco-run.sh" changed "$ENV_NAME")"
  changed="$(grep -c . <<< "$changed_list" || true)"
  echo "JSONs alterados em $ENV_NAME: $changed"
  case "$CMD" in
    plan)    tools="terraform sops checkov" ;;
    apply)   tools="terraform sops checkov" ;;   # Checkov de novo antes do apply (não confia no plan do PR)
    approve) tools="" ;;
  esac
  [[ "$changed" == "0" ]] && tools=""

  if [[ "$CMD" != "approve" ]]; then
    client_id="$(jq -r --arg e "$ENV_NAME" '.environments[$e].client_id // empty' "$SUP_CFG")"
    [[ -n "$client_id" ]] || err "config/superintendencias/$SUP.json sem client_id para $ENV_NAME"
    platform_client_id="$(jq -r --arg e "$ENV_NAME" '.environments[$e].client_id // empty' "$FALCO_DIR/config/platform.json")"
    [[ -n "$platform_client_id" ]] || err "config/platform.json sem client_id para $ENV_NAME (rode bootstrap-platform.sh)"
    {
      echo "client-id=$client_id"
      echo "tenant-id=$(jq -r .tenant_id "$SUP_CFG")"
      echo "subscription-id=$(jq -r .subscription_id "$SUP_CFG")"
    } >> "$GITHUB_OUTPUT"
    # Terraform (provider e backend azurerm) via OIDC: o token vem de ACTIONS_ID_TOKEN_REQUEST_* do próprio job.
    {
      echo "ARM_CLIENT_ID=$client_id"
      echo "ARM_TENANT_ID=$(jq -r .tenant_id "$SUP_CFG")"
      echo "ARM_SUBSCRIPTION_ID=$(jq -r .subscription_id "$SUP_CFG")"
      echo "ARM_USE_OIDC=true"
      echo "ARM_USE_AZUREAD=true"
      echo "FALCO_PLATFORM_CLIENT_ID=$platform_client_id"
      echo "FALCO_TFSTATE_RG=$(jq -r --arg e "$ENV_NAME" '.[$e].resource_group' "$FALCO_DIR/config/backends.json")"
      echo "FALCO_TFSTATE_SA=$(jq -r --arg e "$ENV_NAME" '.[$e].storage_account' "$FALCO_DIR/config/backends.json")"
      echo "FALCO_TFSTATE_CONTAINER=$(jq -r --arg e "$ENV_NAME" '.[$e].container' "$FALCO_DIR/config/backends.json")"
    } >> "$GITHUB_ENV"
  fi
fi

{
  echo "changed=$changed"
  echo "tools=$tools"
} >> "$GITHUB_OUTPUT"

echo "Falco: superintendencia=$SUP comando=$CMD ambiente=${ENV_NAME:-todos} base=$BASE_REF"
