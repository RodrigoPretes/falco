#!/usr/bin/env bash
# Gate de aprovação de um ambiente (hoje: PRD).
# Repo privado no plano Free do GitHub não tem Environments com required reviewers, então o Falco faz o gate:
# abre uma issue no repo da superintendência e espera um comentário "aprovado" (ou "rejeitado") de um aprovador.
# Os aprovadores vêm de config/superintendencias/<sup>.json no repositório Falco — a superintendência não consegue alterá-los.
#
# Variáveis: GH_TOKEN, FALCO_ENV, FALCO_DIR, FALCO_SUP_CONFIG, SUP_DIR, FALCO_BASE_REF, FALCO_SUPERINTENDENCIA
#            FALCO_APPROVAL_TIMEOUT_MIN (padrão 60), FALCO_APPROVAL_POLL_SEC (padrão 20)
set -euo pipefail

timeout_min="${FALCO_APPROVAL_TIMEOUT_MIN:-60}"
poll="${FALCO_APPROVAL_POLL_SEC:-20}"
mapfile -t approvers < <(jq -r --arg e "$FALCO_ENV" '.approvers[$e][]? // empty' "$FALCO_SUP_CONFIG")
(( ${#approvers[@]} > 0 )) || { echo "::error::nenhum aprovador para $FALCO_ENV em $FALCO_SUP_CONFIG"; exit 1; }

files="$(bash "$FALCO_DIR/scripts/falco-run.sh" changed "$FALCO_ENV")"
run_url="$GITHUB_SERVER_URL/$GITHUB_REPOSITORY/actions/runs/$GITHUB_RUN_ID"
pr="$(gh api "repos/$GITHUB_REPOSITORY/commits/$GITHUB_SHA/pulls" --jq '.[0].html_url // empty' || true)"

body_file="$(mktemp)"
{
  echo "O merge de \`${GITHUB_SHA:0:7}\` altera recursos em **${FALCO_ENV}**:"
  echo
  sed 's/^/- `/; s/$/`/' <<< "$files"
  echo
  [[ -n "$pr" ]] && echo "PR: $pr (o plan de ${FALCO_ENV} está nos comentários)"
  echo "Execução: $run_url"
  echo
  echo "Aprovadores: $(printf '@%s ' "${approvers[@]}")"
  echo
  echo "Comente **\`aprovado\`** para aplicar ou **\`rejeitado\`** para cancelar. Expira em ${timeout_min} min."
  echo "Depois de expirar ou rejeitar, dá para tentar de novo com *Re-run failed jobs* na execução."
} > "$body_file"

issue_url=$(gh issue create -R "$GITHUB_REPOSITORY" \
  --title "Falco · aprovar apply ${FALCO_ENV} (${GITHUB_SHA:0:7})" \
  --body-file "$body_file" \
  --assignee "$(IFS=,; echo "${approvers[*]}")")
issue="${issue_url##*/}"
echo "Aguardando aprovação em $issue_url"
echo "### Aguardando aprovação de ${FALCO_ENV}: $issue_url" >> "${GITHUB_STEP_SUMMARY:-/dev/null}"

approvers_json="$(printf '%s\n' "${approvers[@]}" | jq -R . | jq -sc .)"
deadline=$(( $(date +%s) + timeout_min * 60 ))

close() { # $1 = mensagem
  gh issue comment "$issue" -R "$GITHUB_REPOSITORY" --body "$1" >/dev/null
  gh issue close "$issue" -R "$GITHUB_REPOSITORY" >/dev/null
}

while (( $(date +%s) < deadline )); do
  decision=$(gh api "repos/$GITHUB_REPOSITORY/issues/$issue/comments" --paginate --jq \
    ".[] | select(.user.login as \$u | $approvers_json | index(\$u))
         | (.body | ascii_downcase | gsub(\"^\\\\s+|\\\\s+$\"; \"\")) as \$b
         | if (\$b | startswith(\"aprovado\")) then \"approved \" + .user.login
           elif (\$b | startswith(\"rejeitado\")) then \"rejected \" + .user.login
           else empty end" | head -n1)
  case "$decision" in
    approved\ *)
      who="${decision#approved }"
      echo "Aprovado por $who."
      close "✅ Aprovado por @$who. Aplicando em ${FALCO_ENV}: $run_url"
      exit 0 ;;
    rejected\ *)
      who="${decision#rejected }"
      close "⛔ Rejeitado por @$who. Nada foi aplicado em ${FALCO_ENV}."
      echo "::error::apply de ${FALCO_ENV} rejeitado por $who"
      exit 1 ;;
  esac
  sleep "$poll"
done

close "⌛ Expirou sem aprovação. Nada foi aplicado em ${FALCO_ENV}. Use *Re-run failed jobs* para pedir de novo."
echo "::error::aprovação de ${FALCO_ENV} expirou"
exit 1
