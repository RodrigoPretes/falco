#!/usr/bin/env bash
# Falco runner — valida, planeja e aplica os JSONs alterados no repositório da squad.
#
# Uso:
#   falco-run.sh validate              # valida todos os JSONs alterados (todos os ambientes)
#   falco-run.sh plan  <hml|prd>       # terraform plan dos JSONs alterados naquele ambiente
#   falco-run.sh apply <hml|prd>       # plan + apply dos JSONs alterados naquele ambiente
#   falco-run.sh changed <hml|prd>     # lista os JSONs alterados naquele ambiente (sem Azure)
#
# Variáveis de ambiente esperadas:
#   FALCO_DIR        checkout do repositório Falco (obrigatória)
#   SQUAD_DIR        checkout do repositório da squad (padrão: diretório atual)
#   FALCO_SQUAD      nome da squad, usado no state key e nas tags (obrigatória)
#   FALCO_BASE_REF   ref para o diff (padrão: HEAD^1). A action do Falco passa: PR -> HEAD^1 (merge commit),
#                    push na main -> github.event.before (exatamente o que o push trouxe)
#   FALCO_SUMMARY    arquivo do resumo em Markdown (padrão: $RUNNER_TEMP/falco-summary-<ação>-<env>.md)
#   FALCO_TFSTATE_RG / FALCO_TFSTATE_SA / FALCO_TFSTATE_CONTAINER   backend do ambiente (plan/apply)
#   ARM_* / login do az   autenticação OIDC já feita pela task AzureCLI@2 (plan/apply)
#
# Convenção de caminho no repo da squad:
#   solutions/<solution>/<hml|prd>/<tipo>/<nome>.json
set -euo pipefail

ACTION="${1:?uso: falco-run.sh <validate|plan|apply|changed> [hml|prd]}"
ENV_FILTER="${2:-}"

FALCO_DIR="${FALCO_DIR:?defina FALCO_DIR (checkout do repositório Falco)}"
SQUAD_DIR="${SQUAD_DIR:-$PWD}"
FALCO_SQUAD="${FALCO_SQUAD:?defina FALCO_SQUAD}"
BASE_REF="${FALCO_BASE_REF:-HEAD^1}"

# Ordem de processamento: "solution" (resource group) primeiro, depois os demais tipos em ordem alfabética.
# Todo diretório em stacks/ é um tipo; criar um tipo novo = criar stacks/<tipo> + schemas/<tipo>.schema.json.
ORDER=(solution)
while read -r t; do
  [[ "$t" != "solution" ]] && ORDER+=("$t")
done < <(find "$FALCO_DIR/stacks" -mindepth 1 -maxdepth 1 -type d -printf '%f\n' | sort)
PATH_RE='^solutions/([a-z0-9-]+)/(hml|prd)/([a-z0-9-]+)/([A-Za-z0-9-]+)\.json$'

FAILED=0
SUMMARY="${FALCO_SUMMARY:-${RUNNER_TEMP:-/tmp}/falco-summary-${ACTION}-${ENV_FILTER:-all}.md}"
: > "$SUMMARY"

# Formato de anotações do GitHub Actions (em terminal local aparecem como texto normal).
section() { echo "=== $*"; }
fail()    { echo "::error::$*"; FAILED=1; }
note()    { echo "$*" >> "$SUMMARY"; }

case "$ACTION" in
  validate) ;;
  plan|apply|changed)
    [[ "$ENV_FILTER" == "hml" || "$ENV_FILTER" == "prd" ]] || { echo "ambiente inválido: '$ENV_FILTER'"; exit 2; }
    [[ "$ACTION" == "changed" ]] || : "${FALCO_TFSTATE_RG:?}" "${FALCO_TFSTATE_SA:?}" "${FALCO_TFSTATE_CONTAINER:?}"
    ;;
  *) echo "ação inválida: $ACTION"; exit 2 ;;
esac

# Lista arquivos alterados. Sem `|| true`: se o diff falhar (ex.: fetchDepth raso), a pipeline TEM que quebrar,
# senão ela "passa" sem planejar nada.
changed_files() { # $1 = filtro do git diff (AMR = adicionados/modificados/renomeados, D = deletados)
  # .gitkeep é só para versionar diretório vazio: não é recurso.
  git -C "$SQUAD_DIR" diff --name-only --diff-filter="$1" "$BASE_REF" HEAD -- 'solutions/' ':(exclude,glob)**/.gitkeep'
}

changed_in_env() { # JSONs adicionados/modificados no ambiente $ENV_FILTER
  changed_files AMR | grep -E "^solutions/[^/]+/${ENV_FILTER}/" || true
}

# ---------------------------------------------------------------- validate
validate_file() {
  local f="$1" path="$SQUAD_DIR/$1"
  if [[ ! "$f" =~ $PATH_RE ]]; then
    fail "$f: caminho fora da convenção solutions/<solution>/<hml|prd>/<tipo>/<nome>.json"
    return
  fi
  local solution="${BASH_REMATCH[1]}" env="${BASH_REMATCH[2]}" type="${BASH_REMATCH[3]}" name="${BASH_REMATCH[4]}"
  local schema="$FALCO_DIR/schemas/$type.schema.json"

  if [[ ! -f "$schema" || ! -d "$FALCO_DIR/stacks/$type" ]]; then
    fail "$f: tipo de recurso '$type' não existe no Falco"
    return
  fi
  if ! jq empty "$path" 2>/dev/null; then
    fail "$f: JSON inválido"
    return
  fi
  if ! check-jsonschema --schemafile "$schema" "$path"; then
    fail "$f: não respeita o schema $type.schema.json"
  fi

  # O caminho é a fonte da verdade: o conteúdo precisa bater com ele.
  local expected_name="$name"
  [[ "$type" == "solution" ]] && expected_name="$solution"
  if ! jq -e --arg s "$solution" --arg e "$env" --arg t "$type" '
        .parameters.solution == $s and .parameters.environment == $e and .falco.resource == $t' "$path" >/dev/null; then
    fail "$f: solution/environment/resource do JSON não batem com o caminho"
  fi
  if [[ "$type" == "solution" && "$name" != "$solution" ]]; then
    fail "$f: o arquivo de solution deve se chamar $solution.json"
  fi
  if [[ "$type" != "solution" ]] && ! jq -e --arg n "$expected_name" '.parameters.name == $n' "$path" >/dev/null; then
    fail "$f: parameters.name deve ser igual ao nome do arquivo ($expected_name)"
  fi
  # Todo recurso precisa da solution (resource group) declarada no mesmo ambiente.
  if [[ "$type" != "solution" && ! -f "$SQUAD_DIR/solutions/$solution/$env/solution/$solution.json" ]]; then
    fail "$f: falta solutions/$solution/$env/solution/$solution.json (a solution precisa existir no ambiente)"
  fi

  # Segredos nunca em texto puro: se houver secrets, precisa ter bloco sops e todos os valores ENC[...].
  local n_secrets
  n_secrets=$(jq '(.parameters.secrets // {}) | length' "$path")
  if (( n_secrets > 0 )); then
    if ! jq -e '.sops != null and ([.parameters.secrets[]] | all(startswith("ENC[")))' "$path" >/dev/null; then
      fail "$f: há segredos sem criptografia SOPS. Rode 'sops encrypt -i $f' antes de commitar."
    fi
  fi
}

do_validate() {
  section "Falco · validação"
  local files deleted
  files=$(changed_files AMR)
  deleted=$(changed_files D)

  if [[ -n "$deleted" ]]; then
    while read -r f; do
      fail "$f foi removido. Remover o JSON NÃO destrói o recurso: use o fluxo de destroy do Falco."
    done <<< "$deleted"
  fi

  if [[ -z "$files" ]]; then
    echo "Nenhum JSON alterado em solutions/."
    note "Nenhum recurso alterado."
    return
  fi
  while read -r f; do
    echo "→ $f"
    validate_file "$f"
  done <<< "$files"
}

# ---------------------------------------------------------------- plan / apply
run_terraform() { # $1 = arquivo relativo, $2 = plan|apply
  local f="$1" mode="$2" path="$SQUAD_DIR/$1"
  [[ "$f" =~ $PATH_RE ]]
  local solution="${BASH_REMATCH[1]}" env="${BASH_REMATCH[2]}" type="${BASH_REMATCH[3]}" name="${BASH_REMATCH[4]}"
  local stack="$FALCO_DIR/stacks/$type"
  local key="${FALCO_SQUAD}/${solution}/${env}/${type}/${name}.tfstate"

  local work
  work=$(mktemp -d)
  chmod 700 "$work"
  # Garante que o JSON descriptografado e o plan (que contém segredos) somem do disco.
  # shellcheck disable=SC2064
  trap "rm -rf '$work'" RETURN

  # Obs.: esta função roda dentro de `if !`, onde o `set -e` não vale. Por isso cada passo checa o próprio erro.
  local decrypt_ok=0
  if jq -e '.sops' "$path" >/dev/null; then
    sops --decrypt --input-type json --output-type json "$path" | jq '.parameters' > "$work/vars.tfvars.json" \
      && decrypt_ok=1
  else
    jq '.parameters' "$path" > "$work/vars.tfvars.json" && decrypt_ok=1
  fi
  if (( ! decrypt_ok )); then
    fail "$f: não foi possível descriptografar/ler os parâmetros (a identidade da pipeline tem acesso à chave da squad?)"
    return 1
  fi
  chmod 600 "$work/vars.tfvars.json"

  # O resource group da solution, se já existir, precisa ser desta squad (tag gravada pelo stack "solution").
  # Impede uma squad de mexer no RG de outra escolhendo o mesmo nome de solution.
  local rg="rg-${solution}-${env}" rg_squad
  if rg_squad=$(az group show -n "$rg" --query "tags.squad" -o tsv 2>/dev/null); then
    if [[ "$rg_squad" != "$FALCO_SQUAD" ]]; then
      fail "$f: o resource group $rg já existe e pertence a '${rg_squad:-ninguém}', não à squad $FALCO_SQUAD"
      return 1
    fi
  fi

  export TF_DATA_DIR="$work/.terraform"
  export TF_VAR_squad="$FALCO_SQUAD"

  section "[$env] $type/$name  (state: $key)"
  if ! terraform -chdir="$stack" init -input=false -reconfigure -no-color \
    -backend-config="resource_group_name=$FALCO_TFSTATE_RG" \
    -backend-config="storage_account_name=$FALCO_TFSTATE_SA" \
    -backend-config="container_name=$FALCO_TFSTATE_CONTAINER" \
    -backend-config="key=$key" \
    -backend-config="use_oidc=true" \
    -backend-config="use_azuread_auth=true"; then
    fail "$f: terraform init falhou"
    return 1
  fi

  local rc=0
  terraform -chdir="$stack" plan -input=false -no-color -lock-timeout=5m \
    -var-file="$work/vars.tfvars.json" -out="$work/tfplan" -detailed-exitcode || rc=$?

  case "$rc" in
    0) note "- \`$f\`: sem mudanças"; return 0 ;;
    2) ;;
    *) fail "$f: terraform plan falhou"; return 1 ;;
  esac

  # Resumo do plan para o PR (valores sensitive aparecem como "(sensitive value)").
  {
    echo "### \`$f\`"
    echo '```'
    terraform -chdir="$stack" show -no-color "$work/tfplan" | tail -n 60
    echo '```'
  } >> "$SUMMARY"

  if [[ "$mode" == "plan" ]]; then
    # Policy-as-code sobre o plan (o JSON do plan contém segredos: fica só no diretório temporário).
    if command -v checkov >/dev/null; then
      terraform -chdir="$stack" show -json "$work/tfplan" > "$work/plan.json"
      checkov -f "$work/plan.json" --framework terraform_plan \
        --config-file "$FALCO_DIR/policies/.checkov.yaml" --quiet --compact \
        || fail "$f: policy-as-code reprovou o plan"
    fi
    return 0
  fi

  if ! terraform -chdir="$stack" apply -input=false -no-color "$work/tfplan"; then
    fail "$f: terraform apply falhou. Correção sempre via nova PR (fix-forward), nunca pelo portal."
    return 1
  fi
  note "- \`$f\`: aplicado"
}

do_terraform() { # $1 = plan|apply
  local mode="$1" files
  files=$(changed_in_env)

  if [[ -z "$files" ]]; then
    echo "Nenhum JSON alterado em $ENV_FILTER."
    note "Nenhum recurso alterado em $ENV_FILTER."
    return
  fi

  local type f
  for type in "${ORDER[@]}"; do
    while read -r f; do
      [[ -z "$f" ]] && continue
      if ! run_terraform "$f" "$mode" && [[ "$mode" == "apply" ]]; then
        echo "Interrompendo o apply após a primeira falha."
        return
      fi
    done < <(grep -E "/${type}/[^/]+\.json$" <<< "$files" || true)
  done
}

case "$ACTION" in
  validate) do_validate ;;
  plan)     do_terraform plan ;;
  apply)    do_terraform apply ;;
  changed)  changed_in_env; exit 0 ;;
esac

if [[ -s "$SUMMARY" && -n "${GITHUB_STEP_SUMMARY:-}" ]]; then
  { echo "## Falco · $ACTION ${ENV_FILTER}"; cat "$SUMMARY"; echo; } >> "$GITHUB_STEP_SUMMARY"
fi

exit "$FAILED"
