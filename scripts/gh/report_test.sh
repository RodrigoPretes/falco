#!/usr/bin/env bash
# Testes de renderização das mensagens do Falco (scripts/gh/report.sh render).
# Cada pasta em testdata/ tem os resultados (results-*.jsonl, gate.md, merge.json), case.env e o esperado (expected.md).
# UPDATE=1 scripts/gh/report_test.sh regrava os esperados.
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
fails=0
for dir in "$here"/testdata/*/; do
  name=$(basename "$dir")
  got=$(
    set -a
    # shellcheck disable=SC1091
    source "$dir/case.env"
    set +a
    GITHUB_REPOSITORY=RodrigoPretes/credito GITHUB_SERVER_URL=https://github.com GITHUB_RUN_ID=123 \
    GITHUB_EVENT_PATH=/dev/null FALCO_PR=42 FALCO_HEAD_SHA=0123456789abcdef0123456789abcdef01234567 \
    FALCO_OUT_DIR="$dir" bash "$here/report.sh" render "$MODE"
  )
  if [[ "${UPDATE:-}" == "1" ]]; then
    printf '%s\n' "$got" > "$dir/expected.md"
    echo "atualizado: $name"
  elif diff -u "$dir/expected.md" <(printf '%s\n' "$got"); then
    echo "ok: $name"
  else
    echo "FALHOU: $name"
    fails=$((fails + 1))
  fi
done
exit "$fails"
