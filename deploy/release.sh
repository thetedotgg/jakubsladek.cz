#!/usr/bin/env bash
# Vydání statického webu na QXP (Coolify služba s pinovaným obrazem, build obrazu na serveru).
# Použití: bash deploy/release.sh <preview|production> [--sha <plné SHA>] [--rollback]
#   preview    → https://jakubsladek-next.qxp1.com (noindex: hlavička X-Robots-Tag + meta robots)
#                nasadí HEAD, pokud je na některé větvi originu
#   production → https://jakubsladek.cz (index; spouštět jen se schválením vlastníka)
#                nasadí HEAD jen tehdy, když je v origin/main; commit z jiné větve originu
#                jen výslovně: --sha <plné SHA> (musí být HEAD a na větvi originu)
#   --rollback → vrátí cíl na předchozí ověřenou verzi (previous_image + previous_commit ze stavu)
# Po nasazení ověří indexaci: produkce bez noindex a s robots.txt, který web neblokuje;
# náhled s noindex. DNS ani certifikáty nemění.
# Potřebuje soukromý modul coolify_token.py mimo repo (výchozí cesta níže, nebo $COOLIFY_TOKEN_HELPER).
set -euo pipefail

usage() { echo "použití: $0 <preview|production> [--sha <plné SHA>] [--rollback]" >&2; exit 2; }
fail() { echo "CHYBA: $*" >&2; exit 1; }

TARGET="${1:-}"
case "$TARGET" in
  preview) DIR=/opt/jakubsladek-next; URL=https://jakubsladek-next.qxp1.com ;;
  production) DIR=/opt/jakubsladek-cz; URL=https://jakubsladek.cz ;;
  *) usage ;;
esac
shift
SHA=""
ROLLBACK=0
while [ $# -gt 0 ]; do
  case "$1" in
    --sha) SHA="${2:-}"; shift 2 || usage ;;
    --rollback) ROLLBACK=1; shift ;;
    *) usage ;;
  esac
done
if [ -n "$SHA" ] && ! [[ "$SHA" =~ ^[0-9a-f]{40}$ ]]; then fail "--sha musí být plné SHA (40 znaků hex)"; fi
if [ "$ROLLBACK" = 1 ] && [ -n "$SHA" ]; then usage; fi

SSH_HOST="${SSH_HOST:-qxp-root}"
TOKEN_HELPER="${COOLIFY_TOKEN_HELPER:-$HOME/.config/jakubsladek-deploy/coolify_token.py}"
[ -f "$TOKEN_HELPER" ] || fail "chybí soukromý modul $TOKEN_HELPER (není ve veřejném repu)"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

CTX="$(mktemp -d "${XDG_CACHE_HOME:-$HOME/.cache}/jakubsladek-release.XXXXXX")"
trap 'rm -rf "$CTX"' EXIT

# HTTP požadavek s opakováním při výpadku sítě (timeout, reset, 5xx).
fetch() { curl -sS -m 15 --retry 4 --retry-delay 3 --retry-all-errors "$@"; }

# Je commit $1 předkem některé větve originu? (aktuální stav podle ls-remote, ne staré remote refs)
on_remote_branch() {
  local sha ref
  while read -r sha ref; do
    if git cat-file -e "$sha^{commit}" 2>/dev/null && git merge-base --is-ancestor "$1" "$sha"; then return 0; fi
  done < <(git ls-remote --heads origin)
  return 1
}

copy_server_files() {
  ssh "$SSH_HOST" "mkdir -p '$DIR' && chmod 700 '$DIR'"
  scp -q deploy/compose.template.yml deploy/server-release.py "$TOKEN_HELPER" "$SSH_HOST:$DIR/"
  ssh "$SSH_HOST" "chmod 600 '$DIR/compose.template.yml' '$DIR/coolify_token.py' && chmod 700 '$DIR/server-release.py'"
}

if [ "$ROLLBACK" = 1 ]; then
  ssh "$SSH_HOST" "cat '$DIR/coolify-resource.json'" > "$CTX/state.json" || fail "stav $DIR/coolify-resource.json nejde přečíst"
  COMMIT="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1])).get("previous_commit") or "")' "$CTX/state.json")"
  [[ "$COMMIT" =~ ^[0-9a-f]{40}$ ]] || fail "ve stavu chybí previous_commit, návrat nejde"
  echo "návrat $TARGET na $COMMIT"
  copy_server_files
  ssh "$SSH_HOST" "cd '$DIR' && flock -n .release.lock python3 server-release.py '$TARGET' --rollback"
  IMAGE="(předchozí obraz)"
else
  if [ -n "$(git status --porcelain)" ]; then fail "pracovní strom není čistý"; fi
  COMMIT="$(git rev-parse HEAD)"
  git fetch -q origin
  if [ "$TARGET" = production ]; then
    if [ -n "$SHA" ]; then
      [ "$SHA" = "$COMMIT" ] || fail "HEAD je $COMMIT, ne zadané --sha $SHA; přepni se na zadaný commit"
      on_remote_branch "$COMMIT" || fail "commit $COMMIT není na žádné větvi originu"
      echo "produkce: výslovně zadaný commit $COMMIT (mimo origin/main)"
    else
      MAIN="$(git ls-remote origin refs/heads/main | awk '{print $1}')"
      [ -n "$MAIN" ] || fail "origin/main nejde zjistit"
      git cat-file -e "$MAIN^{commit}" 2>/dev/null || fail "origin/main $MAIN není stažený"
      git merge-base --is-ancestor "$COMMIT" "$MAIN" \
        || fail "commit $COMMIT není v origin/main; commit z jiné větve nasaď jen výslovně: $0 production --sha <plné SHA>"
    fi
  else
    if [ -n "$SHA" ] && [ "$SHA" != "$COMMIT" ]; then fail "HEAD je $COMMIT, ne zadané --sha $SHA"; fi
    on_remote_branch "$COMMIT" || fail "commit $COMMIT není na originu"
  fi
  SHORT="${COMMIT:0:12}"
  STAMP="$(date -u +%Y%m%d-%H%M%S)"

  # cssnano 10 vyžaduje Node ^22.22.3 || ^24.15 || >=26
  if [ -d "$HOME/.local/opt/node-v24.21.0-linux-x64/bin" ]; then export PATH="$HOME/.local/opt/node-v24.21.0-linux-x64/bin:$PATH"; fi
  npm ci --no-audit --no-fund
  npm run build

  mkdir -p "$CTX/web"
  cp deploy/Dockerfile deploy/nginx.conf deploy/security-headers.conf "$CTX/web/"
  cp -r dist "$CTX/web/site"
  printf '{"commit":"%s","env":"%s","repo":"thetedotgg/jakubsladek.cz"}\n' "$COMMIT" "$TARGET" > "$CTX/web/site/version.json"

  if [ "$TARGET" = preview ]; then
    # Náhled se nesmí indexovat. robots.txt crawlery pustí, aby noindex v hlavičce a v HTML viděly.
    echo 'add_header X-Robots-Tag "noindex, nofollow" always;' > "$CTX/web/robots-headers.conf"
    printf 'User-agent: *\nAllow: /\n' > "$CTX/web/site/robots.txt"
    find "$CTX/web/site" -name '*.html' -exec sed -i 's#<meta name="robots" content="index, follow">#<meta name="robots" content="noindex, nofollow">#' {} +
    if grep -rL 'content="noindex, nofollow"' "$CTX/web/site" --include='*.html' | grep -q .; then fail "noindex chybí v HTML"; fi
  else
    echo '# produkce: indexovat' > "$CTX/web/robots-headers.conf"
    if grep -rqi 'noindex' "$CTX/web/site" --include='*.html'; then fail "produkční HTML obsahuje noindex"; fi
  fi

  BUILD="$DIR/build-$SHORT-$STAMP"
  copy_server_files
  ssh "$SSH_HOST" "mkdir '$BUILD'"
  tar -C "$CTX/web" -cf - . | ssh "$SSH_HOST" "tar -C '$BUILD' -xf -"
  IMAGE="$(ssh "$SSH_HOST" "docker build -q -t 'jakubsladek-$TARGET:$SHORT' '$BUILD'")"
  echo "obraz $IMAGE"
  ssh "$SSH_HOST" "cd '$DIR' && flock -n .release.lock python3 server-release.py '$TARGET' '$IMAGE' '$COMMIT'"
fi

got=""
for _ in $(seq 1 20); do
  got="$(curl -s -m 10 "$URL/version.json" 2>/dev/null | sed -n 's/.*"commit":"\([0-9a-f]*\)".*/\1/p' || true)"
  [ "$got" = "$COMMIT" ] && break
  sleep 3
done
[ "$got" = "$COMMIT" ] || fail "veřejná adresa nevrací commit $COMMIT (vrací '$got')"

# Ověření indexace na veřejné adrese (přes Cloudflare).
fetch -o "$CTX/version.json" "$URL/version.json"
grep -q "\"env\":\"$TARGET\"" "$CTX/version.json" || fail "version.json nemá env $TARGET"
for path in / /en/; do
  code="$(fetch -D "$CTX/headers" -o "$CTX/page.html" -w '%{http_code}' "$URL$path" || true)"
  [ "$code" = 200 ] || fail "$URL$path vrací HTTP $code"
  if [ "$TARGET" = production ]; then
    if grep -qi '^x-robots-tag:.*noindex' "$CTX/headers"; then fail "$URL$path má hlavičku X-Robots-Tag noindex"; fi
    if grep -qi 'noindex' "$CTX/page.html"; then fail "$URL$path obsahuje v HTML noindex"; fi
    grep -q '<meta name="robots" content="index, follow">' "$CTX/page.html" || fail "$URL$path nemá meta robots index, follow"
  else
    grep -qi '^x-robots-tag:.*noindex' "$CTX/headers" || fail "$URL$path nemá hlavičku X-Robots-Tag noindex"
    grep -q 'content="noindex, nofollow"' "$CTX/page.html" || fail "$URL$path nemá v HTML noindex"
  fi
  lang="$(sed -n 's/.*<html lang="\([a-z]*\)".*/\1/p' "$CTX/page.html" | head -1)"
  if [ "$path" = / ]; then root_lang="$lang"; else en_lang="$lang"; fi
  echo "ok $URL$path: HTTP $code, lang=$lang, $(grep -i '^x-robots-tag' "$CTX/headers" | tr -d '\r' || echo 'bez X-Robots-Tag')"
done

# Čeština je výchozí na / (od 2026-12): /en/ je angličtina a stará česká verze /cs/ vede 301 na /.
# Návrat na verzi před touto změnou (/ anglicky) to jen nahlásí.
if [ "$root_lang" = cs ]; then
  [ "$en_lang" = en ] || fail "$URL/en/ nemá <html lang=\"en\"> (má '$en_lang')"
  cs="$(fetch -o /dev/null -w '%{http_code} %{redirect_url}' "$URL/cs/" || true)"
  [ "$cs" = "301 $URL/" ] || fail "$URL/cs/ nepřesměrovává 301 na $URL/ (vrací '$cs')"
  echo "ok $URL/cs/: 301 na $URL/"
elif [ "$ROLLBACK" = 1 ]; then
  echo "pozor: $URL/ má lang='$root_lang' (návrat na verzi před češtinou na kořeni)"
else
  fail "$URL/ nemá <html lang=\"cs\"> (má '$root_lang')"
fi

code="$(fetch -o "$CTX/robots.txt" -w '%{http_code}' "$URL/robots.txt" || true)"
[ "$code" = 200 ] || fail "$URL/robots.txt vrací HTTP $code"
# Skupina User-agent: * nesmí mít Disallow: / (blokace celého webu pro všechny crawlery).
if ! awk '
  { l = tolower($0); sub(/#.*/, "", l); gsub(/\r/, "", l); gsub(/^[ \t]+|[ \t]+$/, "", l) }
  l == "" { next }
  l ~ /^user-agent[ \t]*:/ { if (rules) { star = 0; rules = 0 } v = l; sub(/^[^:]*:[ \t]*/, "", v); if (v == "*") star = 1; next }
  { rules = 1; if (star && l ~ /^disallow[ \t]*:/) { v = l; sub(/^[^:]*:[ \t]*/, "", v); if (v == "/") bad = 1 } }
  END { exit bad }' "$CTX/robots.txt"; then
  fail "$URL/robots.txt blokuje celý web (User-agent: * / Disallow: /)"
fi
if [ "$TARGET" = production ]; then
  blocked="$(awk 'tolower($0) ~ /^user-agent:/ { ua = $2 } tolower($0) ~ /^disallow:[ \t]*\/[ \t\r]*$/ && ua != "*" { print ua }' "$CTX/robots.txt" | tr -d '\r' | sort -u | tr '\n' ' ')"
  [ -z "$blocked" ] || echo "pozor: robots.txt blokuje tyto crawlery (např. Cloudflare Managed robots.txt): $blocked"
  www="$(fetch -o /dev/null -w '%{http_code} %{redirect_url}' https://www.jakubsladek.cz/ || true)"
  [ "$www" = "301 https://jakubsladek.cz/" ] || echo "pozor: www.jakubsladek.cz nepřesměrovává 301 na apex (vrací '$www')"
fi
echo "hotovo: $URL ($COMMIT, $IMAGE)"
