#!/usr/bin/env python3
"""Běží na QXP. Založí nebo aktualizuje Coolify službu statického webu jakubsladek.cz
(náhled nebo produkce). Vzor: /opt/jakubsladek-old/server-release.py.

Použití: server-release.py <preview|production> <sha256 image web> <git commit>
Stav služby je v /opt/jakubsladek-<cíl>/coolify-resource.json (vznikne při prvním běhu).
Vytvoří dočasný API token Coolify a po skončení ho odvolá. Jiných služeb se nedotýká,
DNS ani certifikáty nemění, sdílenou konfiguraci Traefiku/Coolify nemění (routery jsou
jen v labelech vlastní služby).
"""
import base64
import json
import pathlib
import subprocess
import sys
import time
import urllib.error
import urllib.request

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
IMAGE = sys.argv[2]
COMMIT = sys.argv[3]
assert IMAGE.startswith('sha256:') and len(IMAGE) == 71
assert len(COMMIT) == 40 and all(ch in '0123456789abcdef' for ch in COMMIT)
NAME = f'{ROUTER}-release'
STAGE = f'/tmp/{ROUTER}-api.token'
SERVER_UUID = 'dkwcckwc4o84sc88wgo8ocow'
DESTINATION_UUID = 'ik04ww084k8404osscocgcco'


def tinker(php: str) -> str:
    out = subprocess.run(['docker', 'exec', 'coolify', 'php', 'artisan', 'tinker', '--execute=' + php],
                         check=True, capture_output=True, text=True)
    return out.stdout.strip().splitlines()[-1]


def revoke_by_name() -> None:
    """Pojistka: odvolá všechny tokeny tohoto skriptu (i ten, jehož id se nepodařilo přečíst)."""
    php = (f"Laravel\\Sanctum\\PersonalAccessToken::where('name','{NAME}')->delete(); "
           f"echo json_encode(['left'=>Laravel\\Sanctum\\PersonalAccessToken::where('name','{NAME}')->count()]);")
    assert json.loads(tinker(php))['left'] == 0


def create_token():
    php = (f"$p='{STAGE}'; if(file_exists($p)){{unlink($p);}} session(['currentTeam'=>App\\Models\\Team::findOrFail(0)]); "
           f"$t=App\\Models\\User::findOrFail(0)->createToken('{NAME}',['read','write','deploy'],now()->addHours(1)); "
           "$h=fopen($p,'x'); chmod($p,0600); fwrite($h,$t->plainTextToken); fclose($h); echo json_encode(['id'=>$t->accessToken->id]);")
    try:
        token_id = json.loads(tinker(php))['id']
        secret = subprocess.run(['docker', 'exec', 'coolify', 'cat', STAGE], check=True, capture_output=True, text=True).stdout.strip()
    finally:
        # Soubor s tokenem v kontejneru Coolify smaž vždy, i když čtení selhalo.
        subprocess.run(['docker', 'exec', 'coolify', 'rm', '-f', STAGE], check=False)
    return token_id, secret


def revoke(token_id: int) -> None:
    php = (f"$t=Laravel\\Sanctum\\PersonalAccessToken::find({token_id}); if($t && $t->name==='{NAME}'){{$t->delete();}} "
           f"echo json_encode(['gone'=>!Laravel\\Sanctum\\PersonalAccessToken::find({token_id})]);")
    assert json.loads(tinker(php))['gone']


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


try:
    token_id, token = create_token()
    state_file = BASE / 'coolify-resource.json'
    state = json.loads(state_file.read_text()) if state_file.exists() else {}
    compose = ((BASE / 'compose.template.yml').read_text()
               .replace('__IMAGE__', IMAGE).replace('__NAME__', ROUTER).replace('__RULE__', RULE))
    encoded = base64.b64encode(compose.encode()).decode()
    if 'project_uuid' not in state:
        state['project_uuid'] = api('POST', '/projects', {
            'name': PROJECT,
            'description': f'Osobni web Jakuba Sladka, cil {TARGET}, adresa {HOST}'})['uuid']
        state_file.write_text(json.dumps(state))
    if 'service_uuid' not in state:
        created = api('POST', '/services', {
            'name': ROUTER, 'description': f'Staticky web v nginx, cil {TARGET}',
            'project_uuid': state['project_uuid'], 'environment_name': 'production',
            'server_uuid': SERVER_UUID, 'destination_uuid': DESTINATION_UUID,
            'docker_compose_raw': encoded, 'instant_deploy': False,
        })
        state['service_uuid'] = created['uuid']
        state_file.write_text(json.dumps(state))
    else:
        api('PATCH', f"/services/{state['service_uuid']}", {'docker_compose_raw': encoded})
    uuid = state['service_uuid']
    api('POST', f'/services/{uuid}/restart') if state.get('started') else api('POST', f'/services/{uuid}/start')
    state['started'] = True
    state_file.write_text(json.dumps(state))
    seen = ''

    def image_of(name: str) -> str:
        return subprocess.run(['docker', 'inspect', name, '--format', '{{.Image}}'], capture_output=True, text=True).stdout.strip()

    def commit_of(path: str) -> str:
        try:
            return json.loads(origin(path)).get('commit') or ''
        except (ValueError, AttributeError):
            return ''

    for _ in range(45):
        time.sleep(4)
        seen = commit_of('/version.json')
        if image_of(f'web-{uuid}') == IMAGE and seen == COMMIT and origin('/healthz').strip() == 'ok':
            break
    else:
        raise SystemExit(f'služba nenaběhla s očekávanou verzí (web {seen!r})')
    state['previous_image'] = state.get('image')
    state['image'] = IMAGE
    state['commit'] = COMMIT
    state_file.write_text(json.dumps(state))
    print(json.dumps({'project': state['project_uuid'], 'service': uuid, 'image': IMAGE, 'commit': COMMIT}))
finally:
    # Token se odvolá vždy: podle id, a pojistkou podle názvu (i když se id nepodařilo přečíst).
    try:
        if token_id is not None:
            revoke(token_id)
    finally:
        revoke_by_name()
        print('token odvolán')
