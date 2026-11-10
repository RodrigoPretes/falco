#!/usr/bin/env bash
# Mensagens do Falco no PR, com o mascote.
#
#   report.sh plan     comentário fixo do plan (um por PR, atualizado a cada push)
#   report.sh start    "falco apply em andamento" (comentário novo)
#   report.sh apply    resultado do falco apply (comentário novo: gera notificação)
#   report.sh render <plan|start|apply>   só imprime o Markdown (testes: scripts/gh/report_test.sh)
#
# Lê os resultados do falco-run.sh em $FALCO_OUT_DIR (results-<fase>-<env>.jsonl), gate.md e merge.json.
# Variáveis: GH_TOKEN, GITHUB_REPOSITORY, GITHUB_SERVER_URL, GITHUB_RUN_ID, GITHUB_EVENT_PATH, FALCO_SUP_CONFIG,
#            FALCO_OUT_DIR, FALCO_REPORT_CONTEXT (JSON com o resultado dos jobs/steps)
#            FALCO_PR, FALCO_HEAD_SHA, FALCO_PR_AUTHOR, FALCO_ENVS (no apply vêm do apply-gate.sh; no plan, do evento)
set -euo pipefail

render_only=false
if [[ "${1:-}" == "render" ]]; then render_only=true; shift; fi
mode="${1:?uso: report.sh [render] <plan|start|apply>}"
[[ "$mode" =~ ^(plan|start|apply)$ ]] || { echo "modo inválido: $mode"; exit 2; }

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
out_dir="${FALCO_OUT_DIR:-${RUNNER_TEMP:-/tmp}/falco-out}"
repo="$GITHUB_REPOSITORY"
server="${GITHUB_SERVER_URL:-https://github.com}"
event="${GITHUB_EVENT_PATH:-/dev/null}"
ev() { jq -r "$1 // empty" "$event" 2>/dev/null || true; }

pr="${FALCO_PR:-$(ev '.pull_request.number // .issue.number')}"
sha="${FALCO_HEAD_SHA:-$(ev '.pull_request.head.sha')}"
author="${FALCO_PR_AUTHOR:-$(ev '.pull_request.user.login')}"
commenter="${FALCO_COMMENTER:-$(ev '.comment.user.login')}"
[[ "$pr" =~ ^[0-9]+$ ]] || { echo "::error::report.sh: número do PR desconhecido"; exit 1; }

# Aprovadores de PRD (provisório; ver apply-gate.sh). FALCO_APPROVERS_PRD (separados por espaço) sobrepõe o config.
if [[ -n "${FALCO_APPROVERS_PRD+x}" ]]; then
  approvers=$(tr ' ' '\n' <<< "$FALCO_APPROVERS_PRD" | jq -R 'select(. != "")' | jq -sc .)
elif [[ -f "${FALCO_SUP_CONFIG:-}" ]]; then
  approvers=$(jq -c '.approvers.prd // []' "$FALCO_SUP_CONFIG")
else
  approvers='[]'
fi

# Resultados: cada linha ganha a fase (do nome do arquivo results-<fase>-<env>.jsonl).
shopt -s nullglob
results=$(for f in "$out_dir"/results-*.jsonl; do
  jq -c --arg phase "$(basename "$f" .jsonl | cut -d- -f2)" '. + {phase: $phase}' "$f"
done | jq -sc .)
shopt -u nullglob

gate=""
[[ -s "$out_dir/gate.md" ]] && gate=$(cat "$out_dir/gate.md")
merge='{}'
[[ -s "$out_dir/merge.json" ]] && merge=$(cat "$out_dir/merge.json")

ctx="${FALCO_REPORT_CONTEXT:-}"
[[ -n "$ctx" ]] || ctx='{}'
input=$(jq -n \
  --arg mode "$mode" --argjson results "$results" --argjson ctx "$ctx" \
  --arg pr "$pr" --arg sha "$sha" --arg author "$author" --arg commenter "${commenter:-$author}" \
  --arg envs "${FALCO_ENVS:-}" --argjson approvers "$approvers" --arg gate "$gate" --argjson merge "$merge" \
  --arg run_url "$server/$repo/actions/runs/${GITHUB_RUN_ID:-0}" \
  --arg mascot "$server/$repo/raw/main/.github/falco.png" \
  '{mode: $mode, results: $results, ctx: $ctx, pr: $pr, sha: $sha, author: $author, commenter: $commenter,
    envs: ($envs | split(" ") | map(select(. != ""))), approvers: $approvers, gate: $gate, merge: $merge,
    run_url: $run_url, mascot: $mascot}')

body=$(jq -r -f "$here/report.jq" <<< "$input")

if $render_only; then
  printf '%s\n' "$body"
  exit 0
fi

body_file="$(mktemp)"
printf '%s\n' "$body" > "$body_file"
if [[ "$mode" == "plan" ]]; then
  marker="<!-- falco-plan -->"
  existing=$(gh api --paginate "repos/$repo/issues/$pr/comments" \
    --jq ".[] | select(.user.type == \"Bot\" and (.body | startswith(\"$marker\"))) | .id" | head -n1)
  if [[ -n "$existing" ]]; then
    gh api -X PATCH "repos/$repo/issues/comments/$existing" -F "body=@$body_file" >/dev/null
    echo "Mensagem do plan atualizada no PR #$pr."
    exit 0
  fi
fi
gh api -X POST "repos/$repo/issues/$pr/comments" -F "body=@$body_file" >/dev/null
echo "Mensagem '$mode' publicada no PR #$pr."
