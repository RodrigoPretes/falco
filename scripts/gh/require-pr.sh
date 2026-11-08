#!/usr/bin/env bash
# Recusa aplicar um push na main que não seja o merge de um PR.
# Compensa a falta de branch protection em repositório privado no plano Free do GitHub.
#
# Regras: o push não pode ser forçado, e o HEAD do push precisa ser exatamente o merge_commit_sha de um
# PR mergeado na main (vale para merge commit, squash e rebase). Um commit que só "pertence" a um PR antigo
# (ex.: force-push de volta para ele) não passa.
set -euo pipefail

if [[ "${EVENT_FORCED:-false}" == "true" ]]; then
  echo "::error::Push forçado na main. O Falco não aplica histórico reescrito: abra um PR."
  exit 1
fi

for attempt in 1 2 3 4 5; do   # a associação commit -> PR pode levar alguns segundos após o merge
  pr=$(gh api "repos/$GITHUB_REPOSITORY/commits/$GITHUB_SHA/pulls" --jq \
    "[.[] | select(.merged_at != null and .base.ref == \"main\" and .merge_commit_sha == \"$GITHUB_SHA\")][0].number // empty")
  if [[ -n "$pr" ]]; then
    echo "Commit $GITHUB_SHA é o merge do PR #$pr na main."
    exit 0
  fi
  sleep $((attempt * 3))
done

echo "::error::O commit $GITHUB_SHA não é o merge de um PR na main (push direto?). O Falco só aplica mudanças revisadas em PR. Reverta e abra um PR."
exit 1
