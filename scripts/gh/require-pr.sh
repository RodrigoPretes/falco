#!/usr/bin/env bash
# Recusa aplicar um push na main que não veio de PR mergeado.
# Compensa a falta de branch protection em repositório privado no plano Free do GitHub.
set -euo pipefail

for attempt in 1 2 3 4 5; do   # a associação commit -> PR pode levar alguns segundos após o merge
  merged=$(gh api "repos/$GITHUB_REPOSITORY/commits/$GITHUB_SHA/pulls" \
    --jq '[.[] | select(.merged_at != null and .base.ref == "main")] | length')
  if (( merged > 0 )); then
    echo "Commit $GITHUB_SHA veio de PR mergeado na main."
    exit 0
  fi
  sleep $((attempt * 3))
done

echo "::error::O commit $GITHUB_SHA foi enviado direto para a main, sem PR. O Falco só aplica mudanças revisadas em PR. Reverta o commit e abra um PR."
exit 1
