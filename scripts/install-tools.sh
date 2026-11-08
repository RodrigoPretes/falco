#!/usr/bin/env bash
# Instala as ferramentas que o falco-run.sh usa num runner Linux (GitHub-hosted ou máquina local).
# Uso: install-tools.sh <terraform_version> <sops_version>
#
# Idempotente: só baixa o que ainda não estiver na versão pedida (a action do Falco faz cache de FALCO_TOOLS_DIR).
# Requisitos do runner: curl, unzip, jq, git, az, python3 com o módulo venv (python3-venv no Ubuntu).
set -euo pipefail

TF_VERSION="${1:?versão do terraform}"
SOPS_VERSION="${2:?versão do sops}"
TOOLS_ROOT="${FALCO_TOOLS_DIR:-$HOME/.local/share/falco}"
BIN_DIR="$TOOLS_ROOT/bin"
VENV_DIR="$TOOLS_ROOT/venv"
TMP_DIR="$(mktemp -d "${RUNNER_TEMP:-/tmp}/falco-tools.XXXXXX")"
trap 'rm -rf "$TMP_DIR"' EXIT
mkdir -p "$BIN_DIR"

for cmd in curl unzip jq git python3; do
  command -v "$cmd" >/dev/null || { echo "::error::ferramenta ausente no runner: $cmd"; exit 1; }
done

# Terraform
if [[ "$("$BIN_DIR/terraform" -version 2>/dev/null | head -n1)" != "Terraform v${TF_VERSION}" ]]; then
  curl -fsSLo "$TMP_DIR/terraform.zip" \
    "https://releases.hashicorp.com/terraform/${TF_VERSION}/terraform_${TF_VERSION}_linux_amd64.zip"
  unzip -o -q "$TMP_DIR/terraform.zip" -d "$BIN_DIR"
fi

# SOPS
if [[ "$("$BIN_DIR/sops" --version --disable-version-check 2>/dev/null | head -n1)" != "sops ${SOPS_VERSION}"* ]]; then
  curl -fsSLo "$BIN_DIR/sops" \
    "https://github.com/getsops/sops/releases/download/v${SOPS_VERSION}/sops-v${SOPS_VERSION}.linux.amd64"
  chmod +x "$BIN_DIR/sops"
fi

# Validação de schema e policy-as-code num venv próprio
# (o pip do sistema é "externally managed" no Ubuntu 24.04 — PEP 668 — e recusa `pip install --user`).
if [[ ! -x "$VENV_DIR/bin/checkov" || ! -x "$VENV_DIR/bin/check-jsonschema" ]]; then
  python3 -m venv "$VENV_DIR"
  "$VENV_DIR/bin/pip" install --quiet --upgrade pip
  "$VENV_DIR/bin/pip" install --quiet check-jsonschema checkov
fi

# Disponibiliza no PATH dos próximos steps do job (GitHub Actions)
if [[ -n "${GITHUB_PATH:-}" ]]; then
  echo "$BIN_DIR" >> "$GITHUB_PATH"
  echo "$VENV_DIR/bin" >> "$GITHUB_PATH"
fi

"$BIN_DIR/terraform" -version
"$BIN_DIR/sops" --version --disable-version-check
"$VENV_DIR/bin/check-jsonschema" --version
"$VENV_DIR/bin/checkov" --version
