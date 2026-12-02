#!/usr/bin/env python3
"""PrintDeck AI: turns a short description into a simple model made of the Design page's basic shapes.

Runs on the printer (COSMOS) so the iPad never holds an API key, and so an old iPad (iOS 5, too old for
today's HTTPS) can still use it over the local network. It asks a model for a list of shapes that matches a
fixed JSON schema, checks the list, and hands it back. Two kinds of model:
  claude  Claude, in the cloud (Anthropic's Messages API), with the key in /data/printdeck/anthropic-key
  local   a model you run yourself on another computer on the network, through Ollama
          (/data/printdeck/ai.json: {"local_url": "http://192.168.0.20:11434", "local_model": "qwen3:4b"})
install.sh sets both up.

  GET  /info        {"ready": bool, "claude": bool, "local": "qwen3:4b at 192.168.0.20:11434" or null, "model": ...}
  POST /generate    body {"prompt": "a phone stand", "backend": "claude"|"local"}  (backend optional: Claude
                    when it has a key, else the local model)  ->  {"name": "...", "shapes": [...], "by": "..."}
                    or {"error": "..."} with a 4xx/5xx status

No login, like Moonraker on port 80: anyone on the printer's network can ask for models (with Claude, each
one costs a few cents).
Standard library only: COSMOS has python3 but no pip, so the Anthropic Python SDK can't be installed
here, and the request is made over raw HTTPS.
"""
import json, math, os, sys, urllib.error, urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

PORT = int(sys.argv[1]) if len(sys.argv) > 1 else 8092
KEY_FILE = os.environ.get('PRINTDECK_AI_KEY_FILE', '/data/printdeck/anthropic-key')
CONF_FILE = os.environ.get('PRINTDECK_AI_CONF', '/data/printdeck/ai.json')
MODEL = 'claude-opus-5-5'
API = 'https://api.anthropic.com/v1/messages'
KINDS = ['box', 'cylinder', 'sphere', 'dome', 'cone', 'pyramid', 'roof', 'wedge', 'tube', 'torus']
MAX_SHAPES = 60
PLATE = 256.0

SCHEMA = {
    'type': 'object', 'additionalProperties': False, 'required': ['name', 'shapes'],
    'properties': {
        'name': {'type': 'string', 'description': 'A short name for the model, 1-4 words.'},
        'shapes': {'type': 'array', 'items': {
            'type': 'object', 'additionalProperties': False,
            'required': ['kind', 'x', 'y', 'z', 'width', 'depth', 'height', 'rotation', 'hole', 'color', 'group'],
            'properties': {
                'kind': {'type': 'string', 'enum': KINDS},
                'x': {'type': 'number'}, 'y': {'type': 'number'}, 'z': {'type': 'number'},
                'width': {'type': 'number'}, 'depth': {'type': 'number'}, 'height': {'type': 'number'},
                'rotation': {'type': 'number'},
                'hole': {'type': 'boolean'},
                'color': {'type': 'string'},
                'group': {'type': 'integer'},
            }}},
    }}

SYSTEM = """You design simple 3D-printable models for PrintDeck's modeller, from its basic shapes only.

The build plate is 256 x 256 mm. Units are millimetres. x runs left to right, y front to back, z up; the
plate is z = 0. Put the model near the middle of the plate, around x = 128, y = 128.

Every shape is a box-shaped volume: width along x, depth along y, height along z. x and y are the centre of
its footprint, z is its bottom. rotation turns it about the vertical axis, in degrees. The kinds fill that
volume like this:
- box: a solid block.
- cylinder: an upright round column (width and depth are its diameters).
- sphere: a ball (or an ellipsoid when the sizes differ).
- dome: the top half of a sphere, flat side down.
- cone: a cone, point up.
- pyramid: a square pyramid, point up.
- roof: a triangular prism, its ridge along y at the top, like a house roof.
- wedge: a ramp, rising toward -x (its tall end is at the left).
- tube: an upright pipe; its wall is a fifth of its width.
- torus: a ring lying flat (height is the ring's thickness).

Solids overlap to make one object; that's how parts join, so make touching parts overlap by about 1 mm.
A shape with hole = true cuts away what it overlaps, but only inside a group: give the hole and the solids
it should cut the same group number (1, 2, ...). Shapes not in a group use group 0. Keep holes rare.

Make it printable: everything joined into one piece, resting on the plate (the lowest z is 0), no parts
floating in the air, no overhangs steeper than 45 degrees where you can avoid them, walls at least 1.2 mm
thick. Use few shapes: 1 to 40. Give each solid a colour as "#RRGGBB" that suits the part (holes "#888888").
Keep the whole model within 200 x 200 x 200 mm unless the description asks for a size."""


def api_key():
    try:
        with open(KEY_FILE) as f:
            return f.read().strip()
    except OSError:
        return ''


def local_conf():
    try:
        with open(CONF_FILE) as f:
            c = json.load(f)
    except (OSError, ValueError):
        return None
    url, model = str(c.get('local_url') or '').rstrip('/'), str(c.get('local_model') or '')
    return (url, model) if url and model else None


def local_label():
    c = local_conf()
    return '%s at %s' % (c[1], c[0].split('://')[-1]) if c else None


def number(v, lo, hi, default):
    try:
        v = float(v)
    except (TypeError, ValueError):
        return default
    return default if not math.isfinite(v) else max(lo, min(hi, v))


def clean(shapes):
    out = []
    for s in shapes[:MAX_SHAPES]:
        if not isinstance(s, dict) or s.get('kind') not in KINDS:
            continue
        color = str(s.get('color', ''))
        if not (len(color) == 7 and color[0] == '#' and all(c in '0123456789abcdefABCDEF' for c in color[1:])):
            color = '#3B8FE0'
        out.append({
            'kind': s['kind'],
            'x': number(s.get('x'), -PLATE, 2 * PLATE, PLATE / 2),
            'y': number(s.get('y'), -PLATE, 2 * PLATE, PLATE / 2),
            'z': number(s.get('z'), 0, PLATE, 0),
            'width': number(s.get('width'), 0.2, PLATE, 10),
            'depth': number(s.get('depth'), 0.2, PLATE, 10),
            'height': number(s.get('height'), 0.2, PLATE, 10),
            'rotation': number(s.get('rotation'), -360, 360, 0),
            'hole': bool(s.get('hole')),
            'color': color.upper(),
            'group': int(number(s.get('group'), 0, 99, 0)),
        })
    return out


def ask_claude(prompt):
    """(model dict, None) or (None, (status, error))."""
    key = api_key()
    if not key:
        return None, (503, 'No Claude API key on the printer. Run tools/ai-relay/install.sh to add one.')
    body = {
        'model': MODEL,
        'max_tokens': 16000,
        'output_config': {'format': {'type': 'json_schema', 'schema': SCHEMA}},
        # If a safety classifier declines, the API re-runs the request on a fallback model it picks.
        'fallbacks': 'default',
        'system': SYSTEM,
        'messages': [{'role': 'user', 'content': prompt}],
    }
    req = urllib.request.Request(API, data=json.dumps(body).encode(), method='POST', headers={
        'content-type': 'application/json',
        'x-api-key': key,
        'anthropic-version': '2023-06-01',
        'anthropic-beta': 'server-side-fallback-2026-07-01',
    })
    try:
        with urllib.request.urlopen(req, timeout=240) as r:
            reply = json.load(r)
    except urllib.error.HTTPError as e:
        try:
            msg = json.load(e).get('error', {}).get('message', '')
        except ValueError:
            msg = ''
        if e.code == 401:
            return None, (502, 'The API key on the printer was refused. Run install.sh again with a valid key.')
        if e.code == 429 or e.code >= 500:
            return None, (503, 'Claude is busy right now (%d). Try again in a minute.' % e.code)
        return None, (502, 'Claude refused the request (%d): %s' % (e.code, msg or e.reason))
    except (urllib.error.URLError, TimeoutError, OSError) as e:
        return None, (504, "The printer couldn't reach Claude: %s" % getattr(e, 'reason', e))
    stop = reply.get('stop_reason')
    if stop == 'refusal':
        return None, (422, 'Claude declined to design that. Try describing it differently.')
    if stop == 'max_tokens':
        return None, (502, 'The model came out too big. Ask for something simpler.')
    text = ''.join(b.get('text', '') for b in reply.get('content', []) if b.get('type') == 'text')
    try:
        return json.loads(text), None
    except ValueError:
        return None, (502, "Claude's answer wasn't a model. Try again.")


def ask_local(prompt):
    """A model on another computer, through Ollama's chat API with the same schema as its output format."""
    conf = local_conf()
    if not conf:
        return None, (503, 'No local model is set up. Run tools/ai-relay/install.sh <printer-ip> --local.')
    url, model = conf
    body = {
        'model': model,
        'stream': False,
        'think': False,          # small "thinking" models (Qwen 3) answer much faster without it
        'format': SCHEMA,        # Ollama keeps the output to this JSON schema
        'options': {'temperature': 0.2, 'num_predict': 3000},   # a small model can ramble; 40 shapes fit easily
        'messages': [{'role': 'system', 'content': SYSTEM}, {'role': 'user', 'content': prompt}],
    }
    req = urllib.request.Request(url + '/api/chat', data=json.dumps(body).encode(), method='POST',
                                 headers={'content-type': 'application/json'})
    try:
        with urllib.request.urlopen(req, timeout=600) as r:
            reply = json.load(r)
    except urllib.error.HTTPError as e:
        try:
            msg = json.load(e).get('error', '')
        except ValueError:
            msg = ''
        return None, (502, 'The local model refused the request (%d): %s' % (e.code, msg or e.reason))
    except (urllib.error.URLError, TimeoutError, OSError) as e:
        return None, (504, "The printer couldn't reach the local model at %s: %s. Is Ollama running there, "
                           "and listening on the network (OLLAMA_HOST=0.0.0.0)?" % (url, getattr(e, 'reason', e)))
    try:
        return json.loads(reply.get('message', {}).get('content', '')), None
    except ValueError:
        return None, (502, "The local model's answer wasn't a model. Try again, or a bigger model.")


def generate(prompt, backend=None):
    if backend not in ('claude', 'local'):
        backend = 'claude' if api_key() or not local_conf() else 'local'
    model, err = ask_claude(prompt) if backend == 'claude' else ask_local(prompt)
    if err:
        return err[0], {'error': err[1]}
    if not isinstance(model, dict):
        return 502, {'error': "The answer wasn't a model. Try again."}
    shapes = clean(model.get('shapes') or [])
    if not any(not s['hole'] for s in shapes):
        return 502, {'error': 'The model came out with nothing solid. Try describing it differently.'}
    name = ' '.join(str(model.get('name') or 'AI model').split())[:40] or 'AI model'
    by = MODEL if backend == 'claude' else local_label()
    return 200, {'name': name, 'shapes': shapes, 'by': by}


class Handler(BaseHTTPRequestHandler):
    protocol_version = 'HTTP/1.1'

    def reply(self, code, obj):
        data = json.dumps(obj).encode()
        self.send_response(code)
        self.send_header('Content-Type', 'application/json')
        self.send_header('Content-Length', str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def do_GET(self):
        if self.path.split('?')[0] == '/info':
            claude, local = bool(api_key()), local_label()
            self.reply(200, {'ready': claude or bool(local), 'claude': claude, 'local': local, 'model': MODEL})
        else:
            self.reply(404, {'error': 'not found'})

    def do_POST(self):
        if self.path.split('?')[0] != '/generate':
            return self.reply(404, {'error': 'not found'})
        try:
            n = int(self.headers.get('Content-Length') or 0)
            req = json.loads(self.rfile.read(min(n, 8192)) or b'{}')
            prompt, backend = str(req.get('prompt', '')).strip(), req.get('backend')
        except (ValueError, AttributeError):
            prompt, backend = '', None
        if not prompt:
            return self.reply(400, {'error': 'Describe the model first.'})
        self.reply(*generate(prompt[:2000], backend))

    def log_message(self, fmt, *args):
        pass


if __name__ == '__main__':
    ThreadingHTTPServer(('', PORT), Handler).serve_forever()
