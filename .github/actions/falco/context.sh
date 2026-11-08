#!/usr/bin/env bash
# Monta o contexto de execução do Falco no GitHub Actions:
# squad (pelo nome do repo), diretórios, ref base do diff, identidade Azure do ambiente e backend do state.
# Exporta variáveis para os próximos steps via $GITHUB_ENV e outputs via $GITHUB_OUTPUT.
set -euo pipefail

FALCO_DIR="$(cd "$GITHUB_ACTION_PATH/../../.." && pwd)"
SQUAD_DIR="$GITHUB_WORKSPACE/$INPUT_SQUAD_PATH"
CMD="$INPUT_COMMAND"
ENV_NAME="$INPUT_ENVIRONMENT"

err() { echo "::error::$*"; exit 1; }

case "$CMD" in
  validate) ;;
  plan|apply|approve) [[ "$ENV_NAME" == "hml" || "$ENV_NAME" == "prd" ]] || err "environment inválido: '$ENV_NAME'" ;;
  *) err "command inválido: '$CMD'" ;;
esac

# Convenção: repositório "squad-<nome>" -> squad "<nome>". A squad NÃO é um input: não dá para se passar por outra.
repo_name="${GITHUB_REPOSITORY#*/}"
[[ "$repo_name" =~ ^squad-([a-z0-9-]+)$ ]] || err "o repositório deve se chamar squad-<nome> (atual: $repo_name)"
SQUAD="${BASH_REMATCH[1]}"

SQUAD_CFG="$FALCO_DIR/config/squads/$SQUAD.json"
[[ -f "$SQUAD_CFG" ]] || err "squad '$SQUAD' não tem onboarding no Falco (falta config/squads/$SQUAD.json)"
[[ "$(jq -r .github_repository "$SQUAD_CFG")" == "$GITHUB_REPOSITORY" ]] \
  || err "config/squads/$SQUAD.json não pertence a $GITHUB_REPOSITORY"

# Base do diff: no PR o checkout é o merge commit (HEAD^1 = main); no push, exatamente o intervalo do push.
BASE_REF="HEAD^1"
if [[ "$GITHUB_EVENT_NAME" == "push" ]]; then
  if [[ -z "${EVENT_BEFORE:-}" || "$EVENT_BEFORE" =~ ^0+$ ]]; then
    BASE_REF="$(git -C "$SQUAD_DIR" hash-object -t tree /dev/null)"   # primeiro push: compara com a árvore vazia
  else
    BASE_REF="$EVENT_BEFORE"
  fi
fi

{
  echo "FALCO_DIR=$FALCO_DIR"
  echo "SQUAD_DIR=$SQUAD_DIR"
  echo "FALCO_SQUAD=$SQUAD"
  echo "FALCO_SQUAD_CONFIG=$SQUAD_CFG"
  echo "FALCO_BASE_REF=$BASE_REF"
} >> "$GITHUB_ENV"

tools="check-jsonschema"   # validate
changed=""
export FALCO_DIR SQUAD_DIR FALCO_SQUAD="$SQUAD" FALCO_BASE_REF="$BASE_REF"
if [[ "$CMD" == "validate" ]]; then
  # Todos os ambientes, incluindo remoções (o require-pr só roda se houver JSON mexido).
  # Sem `|| true` no diff: se ele falhar, o job TEM que quebrar.
  changed_list="$(git -C "$SQUAD_DIR" diff --name-only "$BASE_REF" HEAD -- 'solutions/' ':(exclude,glob)**/.gitkeep')"
  changed="$(grep -c . <<< "$changed_list" || true)"
  echo "Arquivos alterados em solutions/: $changed"
else
  # Sem `|| true` no diff: se ele falhar, o job TEM que quebrar (senão "passa" sem aplicar nada).
  changed_list="$(bash "$FALCO_DIR/scripts/falco-run.sh" changed "$ENV_NAME")"
  changed="$(grep -c . <<< "$changed_list" || true)"
  echo "JSONs alterados em $ENV_NAME: $changed"
  case "$CMD" in
    plan)    tools="terraform sops checkov" ;;
    apply)   tools="terraform sops" ;;
    approve) tools="" ;;
  esac
  [[ "$changed" == "0" ]] && tools=""

  if [[ "$CMD" != "approve" ]]; then
    client_id="$(jq -r --arg e "$ENV_NAME" '.environments[$e].client_id // empty' "$SQUAD_CFG")"
    [[ -n "$client_id" ]] || err "config/squads/$SQUAD.json sem client_id para $ENV_NAME"
    {
      echo "client-id=$client_id"
      echo "tenant-id=$(jq -r .tenant_id "$SQUAD_CFG")"
      echo "subscription-id=$(jq -r .subscription_id "$SQUAD_CFG")"
    } >> "$GITHUB_OUTPUT"
    # Terraform (provider e backend azurerm) via OIDC: o token vem de ACTIONS_ID_TOKEN_REQUEST_* do próprio job.
    {
      echo "ARM_CLIENT_ID=$client_id"
      echo "ARM_TENANT_ID=$(jq -r .tenant_id "$SQUAD_CFG")"
      echo "ARM_SUBSCRIPTION_ID=$(jq -r .subscription_id "$SQUAD_CFG")"
      echo "ARM_USE_OIDC=true"
      echo "ARM_USE_AZUREAD=true"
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

echo "Falco: squad=$SQUAD comando=$CMD ambiente=${ENV_NAME:-todos} base=$BASE_REF"
