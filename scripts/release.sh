#!/usr/bin/env bash
# Lança uma versão do Falco.
# O workflow reutilizável referencia a action interna por tag (`uses:` não aceita expressão), então a tag
# do `uses:` precisa ser a mesma da release. Este script ajusta, commita, cria a tag anotada e publica.
#
# Uso: scripts/release.sh vX.Y.Z
# Depois: para cada superintendência que for migrar, FALCO_REF=refs/tags/vX.Y.Z scripts/bootstrap/onboard.sh <sup> identity
#         e trocar o @vX.Y.Z no .github/workflows/falco.yml do repo da superintendência (via PR).
# A tag também dispara o build da CLI (.github/workflows/cli-release.yml), que publica os binários na Release.
set -euo pipefail

VERSION="${1:?uso: release.sh vX.Y.Z}"
[[ "$VERSION" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "versão inválida: $VERSION"; exit 2; }
cd "$(dirname "${BASH_SOURCE[0]}")/.."

[[ "$(git branch --show-current)" == "main" ]] || { echo "rode a partir da main"; exit 1; }
[[ -z "$(git status --porcelain)" ]] || { echo "há mudanças não commitadas"; exit 1; }
git rev-parse -q --verify "refs/tags/$VERSION" >/dev/null && { echo "a tag $VERSION já existe"; exit 1; }

sed -i -E "s#(/falco/\.github/actions/falco@)v[0-9]+\.[0-9]+\.[0-9]+#\1$VERSION#g" .github/workflows/falco.yml
if ! git diff --quiet; then
  git commit -qam "release $VERSION"
fi
grep -q "/falco/.github/actions/falco@$VERSION" .github/workflows/falco.yml || { echo "falha ao fixar a action em $VERSION"; exit 1; }

git tag -a "$VERSION" -m "Falco $VERSION"
git push origin main "$VERSION"
echo "Falco $VERSION publicado."
