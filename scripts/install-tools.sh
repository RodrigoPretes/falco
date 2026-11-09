#!/usr/bin/env bash
# Instala as ferramentas que o falco-run.sh usa num runner Linux (GitHub-hosted ou máquina local).
# Uso: install-tools.sh <componente>...   componentes: terraform sops check-jsonschema checkov
#
# Versões e checksums vêm de config/versions.env (repositório Falco).
# Segurança: os jobs de apply rodam com credencial do Azure, então NÃO usamos actions/cache aqui
# (o cache do repo da superintendência pode ser escrito por quem tem push na main dela). Binários são baixados
# a cada job e conferidos por SHA256; pacotes Python com versão fixa num venv novo.
# Requisitos do runner: curl, unzip, jq, git, python3 com venv (python3-venv no Ubuntu).
set -euo pipefail

(( $# > 0 )) || { echo "uso: install-tools.sh <terraform|sops|check-jsonschema|checkov>..."; exit 2; }
# shellcheck source=../config/versions.env
source "$(dirname "${BASH_SOURCE[0]}")/../config/versions.env"

TOOLS_ROOT="${FALCO_TOOLS_DIR:-$HOME/.local/share/falco}"
BIN_DIR="$TOOLS_ROOT/bin"
VENV_DIR="$TOOLS_ROOT/venv"
TMP_DIR="$(mktemp -d "${RUNNER_TEMP:-/tmp}/falco-tools.XXXXXX")"
trap 'rm -rf "$TMP_DIR"' EXIT
mkdir -p "$BIN_DIR"

for cmd in curl unzip jq git python3 sha256sum; do
  command -v "$cmd" >/dev/null || { echo "::error::ferramenta ausente no runner: $cmd"; exit 1; }
done

verify() { # $1 = arquivo, $2 = sha256 esperado
  echo "$2  $1" | sha256sum --check --status \
    || { echo "::error::checksum inválido para $(basename "$1") (esperado $2)"; exit 1; }
}

pip_tools=()
for component in "$@"; do
  case "$component" in
    terraform)
      if [[ "$("$BIN_DIR/terraform" -version 2>/dev/null | head -n1)" != "Terraform v${TERRAFORM_VERSION}" ]]; then
        curl -fsSLo "$TMP_DIR/terraform.zip" \
          "https://releases.hashicorp.com/terraform/${TERRAFORM_VERSION}/terraform_${TERRAFORM_VERSION}_linux_amd64.zip"
        verify "$TMP_DIR/terraform.zip" "$TERRAFORM_SHA256"
        unzip -o -q "$TMP_DIR/terraform.zip" terraform -d "$BIN_DIR"
      fi
      "$BIN_DIR/terraform" -version | head -n1
      ;;
    sops)
      if [[ ! -x "$BIN_DIR/sops" ]] || ! echo "$SOPS_SHA256  $BIN_DIR/sops" | sha256sum --check --status; then
        curl -fsSLo "$TMP_DIR/sops" \
          "https://github.com/getsops/sops/releases/download/v${SOPS_VERSION}/sops-v${SOPS_VERSION}.linux.amd64"
        verify "$TMP_DIR/sops" "$SOPS_SHA256"
        install -m 0755 "$TMP_DIR/sops" "$BIN_DIR/sops"
      fi
      "$BIN_DIR/sops" --version --disable-version-check
      ;;
    check-jsonschema) pip_tools+=("check-jsonschema==${CHECK_JSONSCHEMA_VERSION}") ;;
    checkov)          pip_tools+=("checkov==${CHECKOV_VERSION}") ;;
    *) echo "::error::componente desconhecido: $component"; exit 2 ;;
  esac
done

# Pacotes Python num venv (o pip do sistema é "externally managed" no Ubuntu 24.04 — PEP 668).
if (( ${#pip_tools[@]} > 0 )); then
  [[ -x "$VENV_DIR/bin/pip" ]] || python3 -m venv "$VENV_DIR"
  "$VENV_DIR/bin/pip" install --quiet --disable-pip-version-check "${pip_tools[@]}"
  "$VENV_DIR/bin/pip" freeze --disable-pip-version-check | grep -iE '^(check-jsonschema|checkov)=='
fi

# Disponibiliza no PATH dos próximos steps do job (GitHub Actions)
if [[ -n "${GITHUB_PATH:-}" ]]; then
  echo "$BIN_DIR" >> "$GITHUB_PATH"
  echo "$VENV_DIR/bin" >> "$GITHUB_PATH"
fi
