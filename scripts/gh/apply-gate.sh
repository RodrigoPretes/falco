#!/usr/bin/env bash
# Checagens do comando "falco apply" comentado num PR (evento issue_comment).
# O Falco aplica o que está no PR e só depois faz o merge (modelo apply → merge), então tudo aqui precisa passar:
#   1. comentário é exatamente "falco apply", num PR      (senão: sai em silêncio, proceed=false)
#   2. quem comentou é o autor do PR e tem escrita no repo
#   3. PR aberto, não draft, base main, sem fork, sem conflito
#   4. PR em dia com a main (o plan revisado = o que vai ser aplicado e mergeado)
#   5. plan verde no commit atual do PR. Só para avisar cedo: esse run usa o workflow que está no PR (o GitHub roda
#      o workflow do branch no pull_request), então NÃO é prova de nada. O job do falco apply valida de novo e o apply
#      roda o Checkov com o código do Falco na tag. Por isso também: PR que mexe em .github/ não passa.
#   6. aprovação de PRD (provisório: review "Approve" no commit atual de um aprovador de PRD, ou o próprio
#      aprovador comentando). Vira regra por tipo de recurso na próxima etapa.
# Nada é lido de comentários (podem ser editados por quem tem escrita): só da API do GitHub e do config do Falco.
#
# Recusa: grava o motivo em $FALCO_OUT_DIR/gate.md (o report.sh publica) e sai com 1.
# Sucesso: outputs proceed, pr, head-sha, head-ref, author, envs (+ as mesmas variáveis em $GITHUB_ENV).
#
# Variáveis: GH_TOKEN, GITHUB_REPOSITORY, GITHUB_EVENT_PATH, GITHUB_OUTPUT, GITHUB_ENV, FALCO_SUP_CONFIG, FALCO_OUT_DIR
set -euo pipefail

out_dir="${FALCO_OUT_DIR:-${RUNNER_TEMP:-/tmp}/falco-out}"
mkdir -p "$out_dir"
reason_file="$out_dir/gate.md"
: > "$reason_file"
repo="$GITHUB_REPOSITORY"

output() { echo "$1=$2" >> "${GITHUB_OUTPUT:-/dev/null}"; }

refuse() { # $1 = motivo (markdown), $2 = o que fazer
  { echo "**Motivo:** $1"; echo; echo "**O que fazer:** $2"; } > "$reason_file"
  echo "::error::falco apply recusado: $1" >&2   # stderr: o refuse também roda dentro de $(api ... | jq)
  output proceed false
  exit 1
}

# api <args do gh api>: se a chamada falhar, recusa com o erro do GitHub (em vez de quebrar com "erro inesperado").
# Dentro de $(...) o refuse sai do subshell; o set -e faz o script principal sair também.
api() {
  local out err
  err=$(mktemp)
  if ! out=$(gh api "$@" 2>"$err"); then
    refuse "não consegui consultar o GitHub (\`gh api $*\`): $(tr '\n' ' ' < "$err" | head -c 300)" \
      "comente \`falco apply\` de novo; se persistir, avise a Plataforma (pode ser permissão do token do workflow)."
  fi
  printf '%s\n' "$out"
}

# ---------------------------------------------------------------- 1. comando
body=$(jq -r '.comment.body // ""' "$GITHUB_EVENT_PATH" | tr -d '\r' | tr '[:upper:]' '[:lower:]')
body="${body#"${body%%[![:space:]]*}"}"   # trim
body="${body%"${body##*[![:space:]]}"}"
is_pr=$(jq -r '.issue.pull_request != null' "$GITHUB_EVENT_PATH")
if [[ "$body" != "falco apply" || "$is_pr" != "true" ]]; then
  echo "Comentário não é 'falco apply' num PR: nada a fazer."
  output proceed false
  output report false
  exit 0
fi
output report true

pr=$(jq -r '.issue.number' "$GITHUB_EVENT_PATH")
commenter=$(jq -r '.comment.user.login' "$GITHUB_EVENT_PATH")
comment_id=$(jq -r '.comment.id' "$GITHUB_EVENT_PATH")
[[ "$pr" =~ ^[0-9]+$ && "$comment_id" =~ ^[0-9]+$ ]] || refuse "evento inválido" "comente de novo."
echo "FALCO_PR=$pr" >> "${GITHUB_ENV:-/dev/null}"
output pr "$pr"

# 👀 = o Falco viu o comando
gh api -X POST "repos/$repo/issues/comments/$comment_id/reactions" -f content=eyes >/dev/null || true

# ---------------------------------------------------------------- 2/3. PR e quem comentou
pr_json=""
for attempt in 1 2 3 4 5; do   # "mergeable" é calculado em segundo plano pelo GitHub (null até ficar pronto)
  pr_json=$(api "repos/$repo/pulls/$pr")
  [[ "$(jq -r '.mergeable' <<< "$pr_json")" != "null" ]] && break
  sleep $((attempt * 2))
done
author=$(jq -r '.user.login' <<< "$pr_json")
head_sha=$(jq -r '.head.sha' <<< "$pr_json")
head_ref=$(jq -r '.head.ref' <<< "$pr_json")
echo "FALCO_PR_AUTHOR=$author" >> "${GITHUB_ENV:-/dev/null}"
output author "$author"

if [[ "$commenter" != "$author" ]]; then
  refuse "só o autor do PR (@$author) pode rodar \`falco apply\`; quem comentou foi @$commenter." \
    "peça para @$author comentar \`falco apply\`."
fi
permission=$(api "repos/$repo/collaborators/$commenter/permission" --jq '.permission')
[[ "$permission" =~ ^(admin|maintain|write)$ ]] \
  || refuse "@$commenter não tem permissão de escrita no repositório ($permission)." "peça acesso de escrita à Plataforma."

[[ "$(jq -r '.state' <<< "$pr_json")" == "open" ]] || refuse "o PR não está aberto." "abra um PR novo."
[[ "$(jq -r '.draft' <<< "$pr_json")" == "false" ]] \
  || refuse "o PR está como rascunho (draft)." "clique em *Ready for review* e comente \`falco apply\` de novo."
[[ "$(jq -r '.base.ref' <<< "$pr_json")" == "main" ]] || refuse "o PR não é para a \`main\`." "abra o PR para a \`main\`."
[[ "$(jq -r '.head.repo.full_name' <<< "$pr_json")" == "$repo" ]] \
  || refuse "o PR vem de um fork." "abra o PR a partir de um branch deste repositório."
[[ "$head_sha" =~ ^[0-9a-f]{40}$ ]] || refuse "commit do PR inválido." "comente de novo."
case "$(jq -r '.mergeable' <<< "$pr_json")" in
  true) ;;
  false) refuse "o PR tem conflito com a \`main\`." "resolva o conflito no branch, espere o plan e comente \`falco apply\` de novo." ;;
  *) refuse "o GitHub ainda está calculando se o PR pode ser mergeado." "espere alguns segundos e comente \`falco apply\` de novo." ;;
esac

# ---------------------------------------------------------------- 4. em dia com a main
behind=$(api "repos/$repo/compare/main...$head_sha" --jq '.behind_by')
if [[ "$behind" != "0" ]]; then
  refuse "a \`main\` andou depois do seu branch ($behind commit(s) atrás): o plan revisado não é mais o que seria aplicado." \
    "clique em *Update branch* no PR (ou faça merge/rebase da \`main\`), espere o novo plan e comente \`falco apply\` de novo."
fi

# ---------------------------------------------------------------- arquivos e ambientes do PR
files=$(api --paginate "repos/$repo/pulls/$pr/files" --jq '.[].filename')
envs=$(grep -oE '^[^/.][^/]*/(hml|prd)/' <<< "$files" | cut -d/ -f2 | sort -u | paste -sd' ' || true)
if grep -qE '^\.github/' <<< "$files"; then
  refuse "o PR altera arquivos em \`.github/\` (workflow ou mascote): isso não passa pelo \`falco apply\`." \
    "separe em dois PRs: a mudança em \`.github/\` (merge pelo botão, revisada) e a dos recursos (\`falco apply\`)."
fi
if [[ -z "$envs" ]]; then
  refuse "o PR não altera nenhum recurso (\`<solution>/<hml|prd>/...\`): não há o que aplicar." \
    "faça o merge pelo botão do PR."
fi

# ---------------------------------------------------------------- 5. plan verde no commit atual
# Exige "actions: read" no job (workflow do Falco) e no teto de permissões do workflow da superintendência.
run=$(api "repos/$repo/actions/runs?event=pull_request&head_sha=$head_sha&per_page=50" \
  | jq -r --arg repo "$repo" '[.workflow_runs[] | select(.path == ".github/workflows/falco.yml" and .head_repository.full_name == $repo)]
      | sort_by(.created_at) | last
      | if . == null then "none" else "\(.status) \(.conclusion) \(.html_url)" end')
read -r run_status run_conclusion run_url <<< "$run"
case "$run_status/$run_conclusion" in
  completed/success) echo "Plan do commit ${head_sha:0:7}: ok ($run_url)" ;;
  none/*) refuse "não há plan para o commit \`${head_sha:0:7}\`." \
            "faça um push no branch (ou feche e reabra o PR) para o plan rodar, e comente \`falco apply\` de novo." ;;
  completed/*) refuse "o plan do commit \`${head_sha:0:7}\` não passou ($run_conclusion): [execução]($run_url)." \
                 "corrija o que a mensagem do plan aponta, faça push no branch e, com o plan verde, comente \`falco apply\` de novo." ;;
  *) refuse "o plan do commit \`${head_sha:0:7}\` ainda está rodando: [execução]($run_url)." \
       "espere o plan terminar e comente \`falco apply\` de novo." ;;
esac

# ---------------------------------------------------------------- 6. aprovação de PRD (provisório)
# required_approvals: aprovadores exigidos para o PR. Hoje: aprovadores de PRD do config, se o PR mexe em PRD.
# Próxima etapa: regras por tipo de recurso/área (ex.: keyvault → Segurança).
required_approvals() {
  if [[ " $envs " == *" prd "* ]]; then
    jq -r '.approvers.prd[]? // empty' "$FALCO_SUP_CONFIG"
  fi
}
mapfile -t approvers < <(required_approvals)
if (( ${#approvers[@]} > 0 )); then
  approved_by=""
  if printf '%s\n' "${approvers[@]}" | grep -qxF "$commenter"; then
    approved_by="$commenter"   # o próprio aprovador mandou aplicar (o GitHub não deixa aprovar o próprio PR)
  else
    approvers_json=$(printf '%s\n' "${approvers[@]}" | jq -R . | jq -sc .)
    # Último review de cada pessoa; só vale "Approve" feito no commit atual (push depois da aprovação invalida).
    approved_by=$(api --paginate "repos/$repo/pulls/$pr/reviews" | jq -rs --arg sha "$head_sha" --argjson ap "$approvers_json" '
      add // [] | map(select(.state != "COMMENTED")) | group_by(.user.login) | map(max_by(.submitted_at))
      | map(select(.state == "APPROVED" and .commit_id == $sha and (.user.login as $u | $ap | index($u))))
      | .[0].user.login // empty')
  fi
  if [[ -z "$approved_by" ]]; then
    refuse "o PR altera PRD e falta aprovação de um aprovador de PRD: $(printf '@%s ' "${approvers[@]}")" \
      "peça para um deles aprovar o PR (*Review changes → Approve*) no commit atual e comente \`falco apply\` de novo."
  fi
  echo "PRD aprovado por @$approved_by."
fi

# ---------------------------------------------------------------- liberado
gh api -X POST "repos/$repo/issues/comments/$comment_id/reactions" -f content=rocket >/dev/null || true
{
  echo "FALCO_HEAD_SHA=$head_sha"
  echo "FALCO_HEAD_REF=$head_ref"
  echo "FALCO_ENVS=$envs"
} >> "${GITHUB_ENV:-/dev/null}"
output proceed true
output head-sha "$head_sha"
output head-ref "$head_ref"
output envs "$envs"
FALCO_HEAD_SHA="$head_sha" FALCO_ENVS="$envs" FALCO_PR="$pr" FALCO_PR_AUTHOR="$author" \
  bash "$(dirname "${BASH_SOURCE[0]}")/report.sh" start || echo "::warning::não consegui comentar o início no PR"
echo "falco apply liberado: PR #$pr, commit ${head_sha:0:7}, ambientes: $envs"
