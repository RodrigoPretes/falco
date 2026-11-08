#!/usr/bin/env bash
# Publica (ou atualiza) no PR o resumo do terraform plan de um ambiente.
# Um comentário por ambiente, identificado por um marcador invisível.
set -euo pipefail

marker="<!-- falco-plan:${FALCO_ENV} -->"
icon="✅"; [[ "${PLAN_OUTCOME:-}" == "success" ]] || icon="❌"

body_file="$(mktemp)"
{
  echo "$marker"
  echo "## ${icon} Falco · plan ${FALCO_ENV}"
  echo
  if [[ -s "${FALCO_SUMMARY:-}" ]]; then
    head -c 60000 "$FALCO_SUMMARY"
  else
    echo "_Sem resumo — veja o log do job._"
  fi
  echo
  echo "[Execução completa]($GITHUB_SERVER_URL/$GITHUB_REPOSITORY/actions/runs/$GITHUB_RUN_ID) · commit \`${GITHUB_SHA:0:7}\`"
} > "$body_file"

existing=$(gh api --paginate "repos/$GITHUB_REPOSITORY/issues/$PR_NUMBER/comments" \
  --jq ".[] | select(.body | startswith(\"$marker\")) | .id" | head -n1)

if [[ -n "$existing" ]]; then
  gh api -X PATCH "repos/$GITHUB_REPOSITORY/issues/comments/$existing" -F "body=@$body_file" >/dev/null
  echo "Comentário do plan ${FALCO_ENV} atualizado."
else
  gh api -X POST "repos/$GITHUB_REPOSITORY/issues/$PR_NUMBER/comments" -F "body=@$body_file" >/dev/null
  echo "Comentário do plan ${FALCO_ENV} criado."
fi
