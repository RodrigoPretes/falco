#!/usr/bin/env bash
# Último passo do "falco apply": merge do PR depois do apply de todos os ambientes.
# O merge é preso ao commit aplicado (sha): se alguém fez push no branch durante o apply, o GitHub recusa.
# Merge feito com o GITHUB_TOKEN não dispara o workflow de push → o apply não roda de novo na main.
#
# Variáveis: GH_TOKEN, GITHUB_REPOSITORY, FALCO_PR, FALCO_HEAD_SHA, FALCO_HEAD_REF, FALCO_OUT_DIR
set -euo pipefail

out_dir="${FALCO_OUT_DIR:-${RUNNER_TEMP:-/tmp}/falco-out}"
mkdir -p "$out_dir"
repo="$GITHUB_REPOSITORY"
: "${FALCO_PR:?}" "${FALCO_HEAD_SHA:?}" "${FALCO_HEAD_REF:?}"

title=$(gh api "repos/$repo/pulls/$FALCO_PR" --jq '.title')
if ! resp=$(gh api -X PUT "repos/$repo/pulls/$FALCO_PR/merge" \
      -f sha="$FALCO_HEAD_SHA" -f merge_method=merge \
      -f commit_title="$title (#$FALCO_PR)" \
      -f commit_message="Aplicado pelo Falco (falco apply) no commit ${FALCO_HEAD_SHA:0:7}." 2>&1); then
  jq -nc --arg error "$resp" '{merged: false, error: $error}' > "$out_dir/merge.json"
  echo "::error::merge do PR #$FALCO_PR falhou: $resp"
  exit 1
fi
sha=$(jq -r '.sha' <<< "$resp")
echo "PR #$FALCO_PR mergeado: $sha"

deleted=false
if gh api -X DELETE "repos/$repo/git/refs/heads/$FALCO_HEAD_REF" >/dev/null 2>&1; then
  deleted=true
  echo "Branch $FALCO_HEAD_REF apagado."
else
  echo "::warning::não consegui apagar o branch $FALCO_HEAD_REF"
fi
jq -nc --arg sha "$sha" --argjson deleted "$deleted" --arg ref "$FALCO_HEAD_REF" \
  '{merged: true, sha: $sha, branch: $ref, branch_deleted: $deleted}' > "$out_dir/merge.json"
