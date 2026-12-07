#!/usr/bin/env bash
# Vydání statického webu na QXP (Coolify služba s pinovaným obrazem, build obrazu na serveru).
# Použití: bash deploy/release.sh <preview|production>
#   preview    → https://jakubsladek-next.qxp1.com (noindex: hlavička X-Robots-Tag + meta robots)
#   production → https://jakubsladek.cz (index; spouštět jen se schválením vlastníka)
# Jen z čistého commitu, který je na originu. DNS ani certifikáty nemění.
set -euo pipefail

TARGET="${1:-}"
case "$TARGET" in
  preview) DIR=/opt/jakubsladek-next; URL=https://jakubsladek-next.qxp1.com ;;
  production) DIR=/opt/jakubsladek-cz; URL=https://jakubsladek.cz ;;
  *) echo "použití: $0 <preview|production>" >&2; exit 2 ;;
esac
SSH_HOST="${SSH_HOST:-qxp-root}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

if [ -n "$(git status --porcelain)" ]; then echo "pracovní strom není čistý" >&2; exit 1; fi
COMMIT="$(git rev-parse HEAD)"
git fetch -q origin
if ! git branch -r --contains "$COMMIT" | grep -q .; then echo "commit $COMMIT není na originu" >&2; exit 1; fi
SHORT="${COMMIT:0:12}"
STAMP="$(date -u +%Y%m%d-%H%M%S)"

# cssnano 10 vyžaduje Node ^22.22.3 || ^24.15 || >=26
if [ -d "$HOME/.local/opt/node-v24.21.0-linux-x64/bin" ]; then export PATH="$HOME/.local/opt/node-v24.21.0-linux-x64/bin:$PATH"; fi
npm ci --no-audit --no-fund
npm run build

CTX="$(mktemp -d "${XDG_CACHE_HOME:-$HOME/.cache}/jakubsladek-release.XXXXXX")"
trap 'rm -rf "$CTX"' EXIT
mkdir -p "$CTX/web"
cp deploy/Dockerfile deploy/nginx.conf deploy/security-headers.conf "$CTX/web/"
cp -r dist "$CTX/web/site"
printf '{"commit":"%s","env":"%s","repo":"thetedotgg/jakubsladek.cz"}\n' "$COMMIT" "$TARGET" > "$CTX/web/site/version.json"

if [ "$TARGET" = preview ]; then
  # Náhled se nesmí indexovat. robots.txt crawlery pustí, aby noindex v hlavičce a v HTML viděly.
  echo 'add_header X-Robots-Tag "noindex, nofollow" always;' > "$CTX/web/robots-headers.conf"
  printf 'User-agent: *\nAllow: /\n' > "$CTX/web/site/robots.txt"
  find "$CTX/web/site" -name '*.html' -exec sed -i 's#<meta name="robots" content="index, follow">#<meta name="robots" content="noindex, nofollow">#' {} +
  if grep -rL 'content="noindex, nofollow"' "$CTX/web/site" --include='*.html' | grep -q .; then echo "noindex chybí v HTML" >&2; exit 1; fi
else
  echo '# produkce: indexovat' > "$CTX/web/robots-headers.conf"
fi

BUILD="$DIR/build-$SHORT-$STAMP"
ssh "$SSH_HOST" "mkdir -p '$DIR' && chmod 700 '$DIR' && mkdir '$BUILD'"
tar -C "$CTX/web" -cf - . | ssh "$SSH_HOST" "tar -C '$BUILD' -xf -"
scp -q deploy/compose.template.yml deploy/server-release.py "$SSH_HOST:$DIR/"
ssh "$SSH_HOST" "chmod 600 '$DIR/compose.template.yml' && chmod 700 '$DIR/server-release.py'"
IMAGE="$(ssh "$SSH_HOST" "docker build -q -t 'jakubsladek-$TARGET:$SHORT' '$BUILD'")"
echo "obraz $IMAGE"
ssh "$SSH_HOST" "cd '$DIR' && flock -n .release.lock python3 server-release.py '$TARGET' '$IMAGE' '$COMMIT'"

for i in $(seq 1 20); do
  got="$(curl -s -m 10 "$URL/version.json" | sed -n 's/.*"commit":"\([0-9a-f]*\)".*/\1/p')"
  [ "$got" = "$COMMIT" ] && break
  sleep 3
done
[ "$got" = "$COMMIT" ] || { echo "veřejná adresa nevrací commit $COMMIT (vrací '$got')" >&2; exit 1; }
curl -sI "$URL/" | grep -i -E '^(HTTP|x-robots-tag)'
echo "hotovo: $URL ($COMMIT, $IMAGE)"
