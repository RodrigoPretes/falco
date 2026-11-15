#!/usr/bin/env bash
# Falco runner — valida, planeja e aplica os JSONs alterados no repositório da superintendência.
#
# Uso:
#   falco-run.sh validate              # valida todos os JSONs alterados (todos os ambientes)
#   falco-run.sh plan  <hml|prd>       # terraform plan dos JSONs alterados naquele ambiente
#   falco-run.sh apply <hml|prd>       # plan + apply dos JSONs alterados naquele ambiente
#   falco-run.sh changed <hml|prd>     # lista os JSONs alterados naquele ambiente (sem Azure)
#   falco-run.sh changed all           # lista tudo que mudou nas pastas de solution (inclui remoções)
#
# Variáveis de ambiente esperadas:
#   FALCO_DIR        checkout do repositório Falco (obrigatória)
#   SUP_DIR                  checkout do repositório da superintendência (padrão: diretório atual)
#   FALCO_SUPERINTENDENCIA   nome da superintendência (= nome do repo), usado no state key, RG e tags (obrigatória)
#   FALCO_SUP_CONFIG         config/superintendencias/<sup>.json (plan/apply: principal_id da identidade)
#   FALCO_PLATFORM_CLIENT_ID client id da identidade de plataforma (apply do stack solution)
#   FALCO_BASE_REF   ref para o diff (padrão: HEAD^1). A action do Falco passa: PR -> HEAD^1 (merge commit),
#                    push na main -> github.event.before (exatamente o que o push trouxe)
#   FALCO_SUMMARY    arquivo do resumo em Markdown (padrão: $RUNNER_TEMP/falco-summary-<ação>-<env>.md)
#   FALCO_RESULTS    resultado por arquivo em JSON Lines, para a mensagem no PR (scripts/gh/report.sh)
#                    (padrão: $FALCO_OUT_DIR/results-<ação>-<env>.jsonl; FALCO_OUT_DIR padrão: $RUNNER_TEMP/falco-out)
#   FALCO_TFSTATE_RG / FALCO_TFSTATE_SA / FALCO_TFSTATE_CONTAINER   backend do ambiente (plan/apply)
#   ARM_* / login do az   autenticação OIDC já feita pela action (plan/apply)
#
# Convenção de caminho no repo da superintendência (o próprio repo é a superintendência):
#   <solution>/<hml|prd>/<tipo>/<nome>.json
# Qualquer arquivo dentro de uma pasta da raiz (exceto pastas que começam com ".") é tratado como recurso.
# Arquivos soltos na raiz (README.md, .sops.yaml) e .gitkeep são ignorados.
set -euo pipefail

ACTION="${1:?uso: falco-run.sh <validate|plan|apply|changed> [hml|prd]}"
ENV_FILTER="${2:-}"

FALCO_DIR="${FALCO_DIR:?defina FALCO_DIR (checkout do repositório Falco)}"
SUP_DIR="${SUP_DIR:-$PWD}"
FALCO_SUPERINTENDENCIA="${FALCO_SUPERINTENDENCIA:?defina FALCO_SUPERINTENDENCIA}"
BASE_REF="${FALCO_BASE_REF:-HEAD^1}"

# Ordem de processamento por dependência: "x-falco-order" do schema (solution 0, base 10, compute 20,
# roleassignment 90; sem anotação = 50), empate em ordem alfabética.
# Todo diretório em stacks/ é um tipo; criar um tipo novo = ver docs/novo-tipo-de-recurso.md.
ORDER=()
while read -r t; do
  ORDER+=("$t")
done < <(
  find "$FALCO_DIR/stacks" -mindepth 1 -maxdepth 1 -type d -printf '%f\n' | while read -r t; do
    printf '%s %s\n' "$(jq -r '."x-falco-order" // 50' "$FALCO_DIR/schemas/$t.schema.json" 2>/dev/null || echo 50)" "$t"
  done | sort -k1,1n -k2,2 | cut -d' ' -f2
)
PATH_RE='^([a-z0-9-]+)/(hml|prd)/([a-z0-9-]+)/([A-Za-z0-9-]+)\.json$'
# Pathspec do git: arquivos em subpastas, fora de pastas ocultas (.github etc.) e sem .gitkeep.
PATHSPEC=(':(glob)*/**' ':(exclude,glob).*/**' ':(exclude,glob)**/.gitkeep')

FAILED=0
SUMMARY="${FALCO_SUMMARY:-${RUNNER_TEMP:-/tmp}/falco-summary-${ACTION}-${ENV_FILTER:-all}.md}"
# Resultado estruturado (uma linha JSON por arquivo/erro), lido pelo scripts/gh/report.sh para a mensagem no PR.
RESULTS="${FALCO_RESULTS:-${FALCO_OUT_DIR:-${RUNNER_TEMP:-/tmp}/falco-out}/results-${ACTION}-${ENV_FILTER:-all}.jsonl}"
if [[ "$ACTION" != "changed" ]]; then
  : > "$SUMMARY"
  mkdir -p "$(dirname "$RESULTS")"
  : > "$RESULTS"
fi
ERRORS=0   # quantidade de erros registrados (para saber se um arquivo passou)

# Formato de anotações do GitHub Actions (em terminal local aparecem como texto normal).
section() { echo "=== $*"; }
note()    { echo "$*" >> "$SUMMARY"; }

# result <arquivo> <status> [erro] [detalhe] [json extra]
#   status: ok (validado) | no-changes | changes (plan) | applied | error
result() {
  local env="" extra="${5:-}"
  [[ -n "$extra" ]] || extra='{}'
  [[ "$1" =~ ^[^/]+/(hml|prd)/ ]] && env="${BASH_REMATCH[1]}"
  jq -nc --arg file "$1" --arg env "$env" --arg status "$2" --arg error "${3:-}" --arg detail "${4:-}" \
    --argjson extra "$extra" \
    '{file: $file, env: $env, status: $status}
     + (if $error != "" then {error: $error} else {} end)
     + (if $detail != "" then {detail: $detail} else {} end) + $extra' >> "$RESULTS"
}

# fail <arquivo> <mensagem> [detalhe]: anotação de erro no job + linha "error" no resultado.
fail() {
  echo "::error::$1: $2"
  [[ -n "${3:-}" ]] && echo "$3"
  result "$1" error "$2" "${3:-}"
  FAILED=1
  ERRORS=$((ERRORS + 1))
}

# Trecho útil de um log do terraform: a partir do primeiro "Error:" (ou o fim do log).
tf_error() { # $1 = log
  local out
  out=$(sed -n '/Error:/,$p' "$1" | head -n 40)
  [[ -n "$out" ]] || out=$(tail -n 25 "$1")
  printf '%s' "$out"
}

# Contagens do plan a partir do JSON do terraform show (create/update/delete/replace + endereços destruídos).
plan_counts() { # $1 = plan.json
  jq -c '[.resource_changes[]? | .change.actions] as $a
    | {add:      ([$a[] | select(. == ["create"])] | length),
       change:   ([$a[] | select(. == ["update"])] | length),
       destroy:  ([$a[] | select(. == ["delete"])] | length),
       replace:  ([$a[] | select(index("create") and index("delete"))] | length),
       destroyed: [.resource_changes[]? | select(.change.actions | index("delete")) | .address]}' "$1"
}

case "$ACTION" in
  validate) ;;
  changed)
    [[ "$ENV_FILTER" =~ ^(hml|prd|all)$ ]] || { echo "ambiente inválido: '$ENV_FILTER'"; exit 2; }
    ;;
  plan|apply)
    [[ "$ENV_FILTER" == "hml" || "$ENV_FILTER" == "prd" ]] || { echo "ambiente inválido: '$ENV_FILTER'"; exit 2; }
    : "${FALCO_TFSTATE_RG:?}" "${FALCO_TFSTATE_SA:?}" "${FALCO_TFSTATE_CONTAINER:?}" "${FALCO_SUP_CONFIG:?}"
    ;;
  *) echo "ação inválida: $ACTION"; exit 2 ;;
esac

# Lista arquivos alterados. Sem `|| true`: se o diff falhar (ex.: fetchDepth raso), a pipeline TEM que quebrar,
# senão ela "passa" sem planejar nada.
changed_files() { # $1 = filtro do git diff (AMR = adicionados/modificados/renomeados, D = deletados, vazio = tudo)
  git -C "$SUP_DIR" diff --name-only ${1:+--diff-filter="$1"} "$BASE_REF" HEAD -- "${PATHSPEC[@]}"
}

changed_in_env() { # JSONs adicionados/modificados no ambiente $ENV_FILTER
  {
    changed_files AMR | grep -E "^[^/]+/${ENV_FILTER}/" || true
    # PR de upgrade do Falco (mudou o workflow): re-aplica todas as solutions do ambiente, para o RG pegar a
    # versão nova do módulo solution (ex.: allowlist de roles da condição ABAC).
    if [[ -n "$(git -C "$SUP_DIR" diff --name-only "$BASE_REF" HEAD -- .github/workflows/falco.yml)" ]]; then
      git -C "$SUP_DIR" ls-files -- "*/${ENV_FILTER}/solution/*.json"
    fi
  } | awk 'NF && !seen[$0]++'
}

# Catálogos do Falco (mesma tag): redes, domínios e roles. Lidos pelo validate.
NETWORKS="$FALCO_DIR/config/networks.json"
DOMAINS="$FALCO_DIR/config/domains.json"
ROLES="$FALCO_DIR/config/roles.json"

# Campos de catálogo/referência de um tipo: "<campo>\t<kind>\t<extra>\t<lookup>\t<mesma região>"
# (extra = purpose, tipo ref ou "@<campo ref-from>").
catalog_fields() { # $1 = schema
  jq -r '.properties.parameters.properties | to_entries[]
    | select(.value["x-falco-kind"] | IN("subnet", "domain", "ref", "role"))
    | [.key, .value["x-falco-kind"],
       (.value["x-falco-subnet-purpose"] // .value["x-falco-ref"] // ("@" + (.value["x-falco-ref-from"] // ""))),
       (.value["x-falco-ref-lookup"] // false | tostring),
       (.value["x-falco-ref-same-location"] // false | tostring)] | @tsv' "$1"
}

# Confere subnets, domínios, referências e roles contra os catálogos e o próprio repo.
validate_catalogs() { # $1 = arquivo relativo, $2 = schema, $3 = solution, $4 = env
  local f="$1" path="$SUP_DIR/$1" solution="$3" env="$4" field kind extra lookup same_loc val
  while IFS=$'\t' read -r field kind extra lookup same_loc; do
    [[ -z "$field" ]] && continue
    val=$(jq -r --arg k "$field" '.parameters[$k] // empty' "$path")
    [[ -z "$val" ]] && continue
    case "$kind" in
      subnet)
        local sn
        sn=$(jq -c --arg e "$env" --arg k "$val" '.environments[$e].subnets[$k] // empty' "$NETWORKS")
        if [[ -z "$sn" ]]; then
          fail "$f" "$field: subnet '$val' não existe no catálogo de $env (config/networks.json do Falco). Use a CLI falco para escolher."
        elif [[ "$(jq -r .purpose <<< "$sn")" != "$extra" ]]; then
          fail "$f" "$field: subnet '$val' é de $(jq -r .purpose <<< "$sn"); este campo precisa de uma subnet de $extra"
        elif [[ "$(jq -r '.parameters.location // empty' "$path")" != "" && \
                "$(jq -r '.parameters.location' "$path")" != "$(jq -r .region <<< "$sn")" ]]; then
          fail "$f" "$field: subnet '$val' fica em $(jq -r .region <<< "$sn"), mas o recurso está em $(jq -r '.parameters.location' "$path"). Use a mesma região."
        fi
        ;;
      domain)
        if ! jq -e --arg e "$env" --arg d "$val" '(.[$e] // []) | index($d)' "$DOMAINS" >/dev/null; then
          fail "$f" "$field: domínio '$val' não está em config/domains.json para $env ($(jq -r --arg e "$env" '(.[$e] // []) | join(", ")' "$DOMAINS"))"
        fi
        ;;
      ref)
        local rtype="$extra" ref
        [[ "$rtype" == @* ]] && rtype=$(jq -r --arg k "${rtype#@}" '.parameters[$k] // empty' "$path")
        [[ "$rtype" == "resourcegroup" || -z "$rtype" ]] && continue
        ref="$solution/$env/$rtype/$val.json"
        if [[ ! -f "$SUP_DIR/$ref" ]]; then
          fail "$f" "$field: '$val' não existe (falta $ref). Declare o $rtype antes ou corrija o nome."
        elif [[ "$lookup" == "true" ]] && git -C "$SUP_DIR" diff --name-only --diff-filter=A "$BASE_REF" HEAD -- "$ref" | grep -q .; then
          fail "$f" "$field: $ref é criado neste mesmo PR, mas o plan precisa ler esse $rtype já existente. Faça o merge do $rtype primeiro (PR separado) e depois este."
        elif [[ "$same_loc" == "true" ]]; then
          local ref_loc my_loc
          ref_loc=$(jq -r '.parameters.location // empty' "$SUP_DIR/$ref")
          my_loc=$(jq -r '.parameters.location // empty' "$path")
          if [[ -n "$ref_loc" && "$ref_loc" != "$my_loc" ]]; then
            fail "$f" "$field: '$val' está em $ref_loc e este recurso em $my_loc (precisam da mesma região)"
          fi
        fi
        ;;
      role)
        local target
        target=$(jq -r '.parameters.target_type // empty' "$path")
        if ! jq -e --arg r "$val" '.roles[] | select(.name == $r)' "$ROLES" >/dev/null; then
          fail "$f" "$field: '$val' fora da lista permitida (config/roles.json do Falco)"
        elif [[ -n "$target" ]] && ! jq -e --arg r "$val" --arg t "$target" '.roles[] | select(.name == $r) | .targets | index($t)' "$ROLES" >/dev/null; then
          fail "$f" "$field: '$val' não pode ser atribuída em $target (aceita: $(jq -r --arg r "$val" '.roles[] | select(.name == $r) | .targets | join(", ")' "$ROLES"))"
        fi
        ;;
    esac
  done < <(catalog_fields "$2")
}

# ---------------------------------------------------------------- validate
validate_file() {
  local f="$1" path="$SUP_DIR/$1"
  if [[ "$f" == *.secrets.json ]]; then
    fail "$f" "arquivo de variáveis em TEXTO PURO no Git. Remova do repositório e TROQUE os valores (já estão no histórico). O falco encrypt apaga esse arquivo; ele fica no .gitignore."
    return
  fi
  if [[ ! "$f" =~ $PATH_RE ]]; then
    fail "$f" "caminho fora da convenção <solution>/<hml|prd>/<tipo>/<nome>.json (nome só com letras, números e hífen)"
    return
  fi
  local solution="${BASH_REMATCH[1]}" env="${BASH_REMATCH[2]}" type="${BASH_REMATCH[3]}" name="${BASH_REMATCH[4]}"
  local schema="$FALCO_DIR/schemas/$type.schema.json"

  if [[ ! -f "$schema" || ! -d "$FALCO_DIR/stacks/$type" ]]; then
    fail "$f" "tipo de recurso '$type' não existe no Falco. Gere o arquivo com a CLI falco."
    return
  fi
  if ! jq empty "$path" 2>/dev/null; then
    fail "$f" "JSON inválido (erro de sintaxe)" "$(jq empty "$path" 2>&1 | head -n 5)"
    return
  fi
  local schema_out
  if ! schema_out=$(check-jsonschema --schemafile "$schema" "$path" 2>&1); then
    fail "$f" "não respeita o schema $type.schema.json: corrija os campos abaixo (ou gere de novo com a CLI falco)" \
      "$(head -n 30 <<< "$schema_out")"
  fi

  # O caminho é a fonte da verdade: o conteúdo precisa bater com ele.
  local expected_name="$name"
  [[ "$type" == "solution" ]] && expected_name="$solution"
  if ! jq -e --arg s "$solution" --arg e "$env" --arg t "$type" '
        .parameters.solution == $s and .parameters.environment == $e and .falco.resource == $t' "$path" >/dev/null; then
    fail "$f" "parameters.solution/parameters.environment/falco.resource não batem com o caminho (esperado: $solution / $env / $type)"
  fi
  if [[ "$type" == "solution" && "$name" != "$solution" ]]; then
    fail "$f" "o arquivo de solution deve se chamar $solution.json"
  fi
  if [[ "$type" != "solution" ]] && ! jq -e --arg n "$expected_name" '.parameters.name == $n' "$path" >/dev/null; then
    fail "$f" "parameters.name deve ser igual ao nome do arquivo ($expected_name)"
  fi
  # Todo recurso precisa da solution (resource group) declarada no mesmo ambiente.
  if [[ "$type" != "solution" && ! -f "$SUP_DIR/$solution/$env/solution/$solution.json" ]]; then
    fail "$f" "falta $solution/$env/solution/$solution.json (a solution precisa existir no ambiente; a CLI falco cria)"
  fi

  validate_catalogs "$f" "$schema" "$solution" "$env"

  # Segredos nunca em texto puro: se houver secrets, precisa ter bloco sops e todos os valores ENC[...].
  local n_secrets
  n_secrets=$(jq '(.parameters.secrets // {}) | length' "$path")
  if (( n_secrets > 0 )); then
    if ! jq -e '.sops != null and ([.parameters.secrets[]] | all(startswith("ENC[")))' "$path" >/dev/null; then
      fail "$f" "há segredos sem criptografia SOPS. Rode 'falco encrypt --$FALCO_SUPERINTENDENCIA $f' antes de commitar (e troque os valores: já estão no histórico)."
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
      fail "$f" "foi removido. Remover o JSON NÃO destrói o recurso: restaure o arquivo (o destroy é um fluxo à parte do Falco)."
    done <<< "$deleted"
  fi

  if [[ -z "$files" ]]; then
    echo "Nenhum JSON de recurso alterado."
    note "Nenhum recurso alterado."
    return
  fi
  local before
  while read -r f; do
    echo "→ $f"
    before=$ERRORS
    validate_file "$f"
    (( ERRORS == before )) && result "$f" ok
  done <<< "$files"
}

# ---------------------------------------------------------------- plan / apply
run_terraform() { # $1 = arquivo relativo, $2 = plan|apply
  local f="$1" mode="$2" path="$SUP_DIR/$1"
  [[ "$f" =~ $PATH_RE ]]
  local solution="${BASH_REMATCH[1]}" env="${BASH_REMATCH[2]}" type="${BASH_REMATCH[3]}" name="${BASH_REMATCH[4]}"
  local stack="$FALCO_DIR/stacks/$type"
  local key="${FALCO_SUPERINTENDENCIA}/${solution}/${env}/${type}/${name}.tfstate"

  local work
  work=$(mktemp -d)
  chmod 700 "$work"
  # Garante que o JSON descriptografado e o plan (que contém segredos) somem do disco.
  # shellcheck disable=SC2064
  trap "rm -rf '$work'" RETURN

  # Obs.: esta função roda dentro de `if !`, onde o `set -e` não vale. Por isso cada passo checa o próprio erro.
  local decrypt_ok=0
  if jq -e '.sops' "$path" >/dev/null; then
    # Só o login do az (feito pela action com a identidade da superintendência). Sem isso o DefaultAzureCredential
    # do sops tenta a managed identity da VM do runner, que às vezes responde 401 e encerra a cadeia antes do az.
    AZURE_TOKEN_CREDENTIALS=AzureCLICredential \
      sops --decrypt --input-type json --output-type json "$path" 2> "$work/sops.log" | jq '.parameters' > "$work/vars.tfvars.json" \
      && decrypt_ok=1
  else
    jq '.parameters' "$path" > "$work/vars.tfvars.json" && decrypt_ok=1
  fi
  if (( ! decrypt_ok )); then
    fail "$f" "não foi possível descriptografar os segredos. Criptografe com a chave desta superintendência: falco encrypt --$FALCO_SUPERINTENDENCIA $f" \
      "$(tail -n 5 "$work/sops.log" 2>/dev/null)"
    return 1
  fi
  chmod 600 "$work/vars.tfvars.json"

  # O resource group da solution, se já existir, precisa ser desta superintendência (tag gravada pelo stack
  # "solution"). Defesa extra: o RBAC já impede escrita em RG de outra superintendência.
  local rg="rg-${FALCO_SUPERINTENDENCIA}-${solution}-${env}" rg_sup
  if rg_sup=$(az group show -n "$rg" --query "tags.superintendencia" -o tsv 2>/dev/null); then
    if [[ "$rg_sup" != "$FALCO_SUPERINTENDENCIA" ]]; then
      fail "$f" "o resource group $rg já existe e pertence a '${rg_sup:-ninguém}', não a $FALCO_SUPERINTENDENCIA. Escolha outro nome de solution."
      return 1
    fi
  fi

  export TF_DATA_DIR="$work/.terraform"
  export TF_VAR_superintendencia="$FALCO_SUPERINTENDENCIA"
  # Só o stack "solution" declara esta variável (Terraform ignora TF_VAR_ de variável não declarada).
  TF_VAR_superintendencia_principal_id="$(jq -r --arg e "$env" '.environments[$e].principal_id // empty' "$FALCO_SUP_CONFIG")"
  export TF_VAR_superintendencia_principal_id
  if [[ "$type" == "solution" && -z "$TF_VAR_superintendencia_principal_id" ]]; then
    fail "$f" "config da superintendência sem principal_id para $env. Avise a Plataforma (onboard.sh $FALCO_SUPERINTENDENCIA identity)."
    return 1
  fi

  # Isolamento: a identidade da superintendência não cria RG. O apply de "solution" usa a identidade de plataforma
  # (plan usa a da superintendência, que tem Reader). O token OIDC do job é o mesmo; muda só o client id.
  local arm_client_id="$ARM_CLIENT_ID"
  if [[ "$type" == "solution" && "$mode" == "apply" ]]; then
    arm_client_id="${FALCO_PLATFORM_CLIENT_ID:?apply de solution exige FALCO_PLATFORM_CLIENT_ID (config/platform.json)}"
  fi

  section "[$env] $type/$name  (state: $key)"
  local rc=0
  ARM_CLIENT_ID="$arm_client_id" terraform -chdir="$stack" init -input=false -reconfigure -no-color \
    -backend-config="resource_group_name=$FALCO_TFSTATE_RG" \
    -backend-config="storage_account_name=$FALCO_TFSTATE_SA" \
    -backend-config="container_name=$FALCO_TFSTATE_CONTAINER" \
    -backend-config="key=$key" \
    -backend-config="use_oidc=true" \
    -backend-config="use_azuread_auth=true" 2>&1 | tee "$work/tf.log" || rc=$?
  if (( rc != 0 )); then
    fail "$f" "terraform init falhou (problema de acesso ao state; se persistir, avise a Plataforma)" "$(tf_error "$work/tf.log")"
    return 1
  fi

  rc=0
  ARM_CLIENT_ID="$arm_client_id" terraform -chdir="$stack" plan -input=false -no-color -lock-timeout=5m \
    -var-file="$work/vars.tfvars.json" -out="$work/tfplan" -detailed-exitcode 2>&1 | tee "$work/tf.log" || rc=$?

  case "$rc" in
    0) note "- \`$f\`: sem mudanças"; result "$f" no-changes; return 0 ;;
    2) ;;
    *) fail "$f" "terraform plan falhou: revise os parâmetros do JSON" "$(tf_error "$work/tf.log")"; return 1 ;;
  esac

  # Contagens e texto do plan (valores sensitive aparecem como "(sensitive value)"). O JSON do plan contém
  # segredos: fica só no diretório temporário.
  local counts show
  terraform -chdir="$stack" show -json "$work/tfplan" > "$work/plan.json"
  counts=$(plan_counts "$work/plan.json")
  show=$(terraform -chdir="$stack" show -no-color "$work/tfplan" | tail -n 200)
  {
    echo "### \`$f\`"
    echo '```'
    tail -n 60 <<< "$show"
    echo '```'
  } >> "$SUMMARY"

  # Policy-as-code sobre o plan, no plan E no apply: o apply não confia em checagem feita antes (no PR, o
  # workflow que roda é o do próprio PR). soft-fail (policies/.checkov.yaml) → reprovações viram avisos.
  local warnings="" ck_rc=0
  if ! command -v checkov >/dev/null; then
    fail "$f" "checkov não está instalado no runner (erro do Falco; avise a Plataforma)"
    return 1
  fi
  checkov -f "$work/plan.json" --framework terraform_plan \
    --config-file "$FALCO_DIR/policies/.checkov.yaml" --quiet --compact -o json > "$work/checkov.json" || ck_rc=$?
  warnings=$(jq -r '(if type == "array" then .[] else . end) | .results.failed_checks[]?
                    | "\(.check_id) \(.check_name) (\(.resource))"' "$work/checkov.json" 2>/dev/null || true)
  [[ -n "$warnings" ]] && { echo "Checkov:"; echo "$warnings"; }
  if (( ck_rc != 0 )); then
    fail "$f" "policy-as-code (Checkov) reprovou o plan: ajuste os parâmetros ou peça exceção à Plataforma" \
      "${warnings:-$(head -c 2000 "$work/checkov.json")}"
    return 1
  fi

  if [[ "$mode" == "plan" ]]; then
    result "$f" changes "" "" "$(jq -c --arg plan "$show" --arg w "$warnings" \
      '. + {plan: $plan} + (if $w != "" then {warnings: ($w | split("\n"))} else {} end)' <<< "$counts")"
    return 0
  fi

  rc=0
  ARM_CLIENT_ID="$arm_client_id" terraform -chdir="$stack" apply -input=false -no-color "$work/tfplan" 2>&1 \
    | tee "$work/tf.log" || rc=$?
  if (( rc != 0 )); then
    fail "$f" "terraform apply falhou" "$(tf_error "$work/tf.log")"
    return 1
  fi
  note "- \`$f\`: aplicado"
  result "$f" applied "" "" "$counts"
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
  changed)
    if [[ "$ENV_FILTER" == "all" ]]; then changed_files ""; else changed_in_env; fi
    exit 0 ;;
esac

if [[ -s "$SUMMARY" && -n "${GITHUB_STEP_SUMMARY:-}" ]]; then
  { echo "## Falco · $ACTION ${ENV_FILTER}"; cat "$SUMMARY"; echo; } >> "$GITHUB_STEP_SUMMARY"
fi

exit "$FAILED"
