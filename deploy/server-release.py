#!/usr/bin/env python3
"""Běží na QXP. Založí nebo aktualizuje Coolify službu statického webu jakubsladek.cz
(náhled nebo produkce). Vzor: /opt/jakubsladek-old/server-release.py.

Použití: server-release.py <preview|production> <sha256 image web> <git commit>
         server-release.py <preview|production> --rollback   (návrat na předchozí verzi)
Stav služby je v /opt/jakubsladek-<cíl>/coolify-resource.json (vznikne při prvním běhu):
image + commit (běžící verze) a previous_image + previous_commit (verze před ní).
Když nová verze nenaběhne, skript vrátí službu na předchozí verzi a skončí chybou.

API token Coolify si skript půjčuje přes soukromý modul coolify_token.py, který leží
vedle něj na serveru a ve veřejném repu není (kopíruje ho deploy/release.sh). Token je
dočasný a po skončení se odvolá. Jiných služeb se skript nedotýká, DNS ani certifikáty
nemění, sdílenou konfiguraci Traefiku/Coolify nemění (routery jsou jen v labelech služby).
"""
import base64
import json
import pathlib
import subprocess
import sys
import time
import urllib.error
import urllib.request

sys.dont_write_bytecode = True
try:
    import coolify_token
except ImportError:
    raise SystemExit('chybí soukromý modul coolify_token.py vedle server-release.py (kopíruje ho release.sh)')

TARGETS = {
    # cíl: (adresář, název routerů, hlavní host, pravidlo Traefiku, projekt v Coolify)
    'preview': ('/opt/jakubsladek-next', 'jakubsladek-next', 'jakubsladek-next.qxp1.com',
                'Host(`jakubsladek-next.qxp1.com`)', 'Jakub Sladek web next'),
    'production': ('/opt/jakubsladek-cz', 'jakubsladek-cz', 'jakubsladek.cz',
                   'Host(`jakubsladek.cz`) || Host(`www.jakubsladek.cz`)', 'Jakub Sladek web'),
}
TARGET = sys.argv[1]
assert TARGET in TARGETS
BASE_DIR, ROUTER, HOST, RULE, PROJECT = TARGETS[TARGET]
BASE = pathlib.Path(BASE_DIR)
state_file = BASE / 'coolify-resource.json'
state = json.loads(state_file.read_text()) if state_file.exists() else {}

if sys.argv[2] == '--rollback':
    IMAGE = state.get('previous_image') or ''
    COMMIT = state.get('previous_commit') or ''
    if not IMAGE or not COMMIT:
        raise SystemExit('předchozí verze (previous_image + previous_commit) není ve stavu, návrat nejde')
    print(f'návrat na {COMMIT} ({IMAGE})')
else:
    IMAGE = sys.argv[2]
    COMMIT = sys.argv[3]
assert IMAGE.startswith('sha256:') and len(IMAGE) == 71
assert len(COMMIT) == 40 and all(ch in '0123456789abcdef' for ch in COMMIT)
NAME = f'{ROUTER}-release'
SERVER_UUID = 'dkwcckwc4o84sc88wgo8ocow'
DESTINATION_UUID = 'ik04ww084k8404osscocgcco'

token_id = None
token = ''


def api(method, path, data=None):
    req = urllib.request.Request(
        'http://127.0.0.1:8000/api/v1' + path,
        data=None if data is None else json.dumps(data).encode(), method=method,
        headers={'Authorization': 'Bearer ' + token, 'Content-Type': 'application/json', 'Accept': 'application/json'})
    try:
        with urllib.request.urlopen(req, timeout=60) as r:
            body = r.read()
            return json.loads(body) if body else {}
    except urllib.error.HTTPError as e:
        print('API chyba', e.code, path, e.read().decode()[:1500])
        raise


def origin(path: str) -> str:
    """Odpověď služby přes místní proxy (HTTP :80 s hlavičkou Host), bez Cloudflare."""
    return subprocess.run(['curl', '-s', '-m', '4', '--resolve', f'{HOST}:80:127.0.0.1', f'http://{HOST}{path}'],
                          capture_output=True, text=True).stdout


def compose_for(image: str) -> str:
    compose = ((BASE / 'compose.template.yml').read_text()
               .replace('__IMAGE__', image).replace('__NAME__', ROUTER).replace('__RULE__', RULE))
    return base64.b64encode(compose.encode()).decode()


def image_of(name: str) -> str:
    return subprocess.run(['docker', 'inspect', name, '--format', '{{.Image}}'], capture_output=True, text=True).stdout.strip()


def commit_of(path: str) -> str:
    try:
        return json.loads(origin(path)).get('commit') or ''
    except (ValueError, AttributeError):
        return ''


def wait_for(uuid: str, image: str, commit: str):
    """Počká, až služba běží s daným obrazem, vrací daný commit a /healthz odpovídá ok."""
    seen = ''
    for _ in range(45):
        time.sleep(4)
        seen = commit_of('/version.json')
        if image_of(f'web-{uuid}') == image and seen == commit and origin('/healthz').strip() == 'ok':
            return True, seen
    return False, seen


def save() -> None:
    state_file.write_text(json.dumps(state))


try:
    token_id, token = coolify_token.create(NAME)
    encoded = compose_for(IMAGE)
    if 'project_uuid' not in state:
        state['project_uuid'] = api('POST', '/projects', {
            'name': PROJECT,
            'description': f'Osobni web Jakuba Sladka, cil {TARGET}, adresa {HOST}'})['uuid']
        save()
    if 'service_uuid' not in state:
        created = api('POST', '/services', {
            'name': ROUTER, 'description': f'Staticky web v nginx, cil {TARGET}',
            'project_uuid': state['project_uuid'], 'environment_name': 'production',
            'server_uuid': SERVER_UUID, 'destination_uuid': DESTINATION_UUID,
            'docker_compose_raw': encoded, 'instant_deploy': False,
        })
        state['service_uuid'] = created['uuid']
        save()
    else:
        api('PATCH', f"/services/{state['service_uuid']}", {'docker_compose_raw': encoded})
    uuid = state['service_uuid']
    api('POST', f'/services/{uuid}/restart') if state.get('started') else api('POST', f'/services/{uuid}/start')
    state['started'] = True
    save()

    ok, seen = wait_for(uuid, IMAGE, COMMIT)
    if not ok:
        good_image, good_commit = state.get('image'), state.get('commit')
        if good_image and good_commit and good_image != IMAGE:
            # Automatický návrat na poslední ověřenou verzi; stav zůstává beze změny.
            api('PATCH', f'/services/{uuid}', {'docker_compose_raw': compose_for(good_image)})
            api('POST', f'/services/{uuid}/restart')
            back, _ = wait_for(uuid, good_image, good_commit)
            how = 'služba vrácena na' if back else 'NÁVRAT SE NEPOVEDL, očekávaná verze'
            raise SystemExit(f'služba nenaběhla s novou verzí (web {seen!r}); {how} {good_commit}')
        raise SystemExit(f'služba nenaběhla s očekávanou verzí (web {seen!r}); předchozí verze není, služba běží v tomto stavu')
    if state.get('image') != IMAGE:
        state['previous_image'] = state.get('image')
        state['previous_commit'] = state.get('commit')
    state['image'] = IMAGE
    state['commit'] = COMMIT
    save()
    print(json.dumps({'project': state['project_uuid'], 'service': uuid, 'image': IMAGE, 'commit': COMMIT,
                      'previous_commit': state.get('previous_commit')}))
finally:
    # Token se odvolá vždy: podle id, a pojistkou podle názvu (i když se id nepodařilo přečíst).
    try:
        if token_id is not None:
            coolify_token.revoke(token_id, NAME)
    finally:
        coolify_token.revoke_by_name(NAME)
        print('token odvolán')
