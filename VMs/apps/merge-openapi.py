import json
import os
import sys
import urllib.request
from pathlib import Path

services = json.load(open(sys.argv[1]))  # {name: spec_url}
out_dir = Path(sys.argv[2])
cache_dir = out_dir / "cache"
cache_dir.mkdir(parents=True, exist_ok=True)


def rewrite_refs(obj, prefix):
    """Namespace every #/components/<section>/<Name> ref with the service name."""
    if isinstance(obj, dict):
        out = {}
        for k, v in obj.items():
            if k == "$ref" and isinstance(v, str) and v.startswith("#/components/"):
                parts = v.split("/")  # ['#', 'components', 'schemas', 'Name']
                out[k] = "/".join(parts[:3] + [f"{prefix}_{parts[3]}"])
            else:
                out[k] = rewrite_refs(v, prefix)
        return out
    if isinstance(obj, list):
        return [rewrite_refs(i, prefix) for i in obj]
    return obj


def fetch(name, url):
    cache = cache_dir / f"{name}.json"
    try:
        with urllib.request.urlopen(url, timeout=10) as r:
            spec = json.load(r)
        cache.write_text(json.dumps(spec))
        return spec
    except Exception as e:
        print(f"{name}: fetch failed ({e})", file=sys.stderr)
        if cache.exists():
            print(f"{name}: using last good spec", file=sys.stderr)
            return json.loads(cache.read_text())
        return None


merged = {
    "openapi": "3.1.0",
    "info": {"title": "Homelab APIs", "version": "1.0.0"},
    "servers": [{"url": "https://api.stephenhallett.nz"}],
    "tags": [],
    "paths": {},
    "components": {},
}

for name, url in services.items():
    spec = fetch(name, url)
    if spec is None:
        continue
    spec = rewrite_refs(spec, name)

    for path, item in spec.get("paths", {}).items():
        for op in item.values():
            if isinstance(op, dict) and "responses" in op:
                op.setdefault("tags", [name])
                if "operationId" in op:
                    op["operationId"] = f"{name}_{op['operationId']}"
        merged["paths"][f"/{name}{path}"] = item

    for section, items in spec.get("components", {}).items():
        target = merged["components"].setdefault(section, {})
        for key, val in items.items():
            # security scheme names are referenced by string, not $ref, so leave them alone
            target[key if section == "securitySchemes" else f"{name}_{key}"] = val

    merged["tags"].append({"name": name})

if not merged["paths"]:
    sys.exit("no specs available, leaving existing openapi.json untouched")

tmp = out_dir / "openapi.json.tmp"
tmp.write_text(json.dumps(merged, indent=2))
os.replace(tmp, out_dir / "openapi.json")  # atomic, Caddy never serves a half-written file