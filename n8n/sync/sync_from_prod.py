#!/usr/bin/env python3
"""Sincroniza los workflows n8n de una instancia al repo (sanitizados).

Los cambios de producción se aplican vía API de n8n; este script baja cada
workflow `reply_ai_*` y lo escribe en:

  - `n8n/instances/<instancia>/<nombre>.<id>.json` para TODAS las variantes
  - `n8n/<nombre>.json` para los nombres únicos y el `postsale_main` canónico

El archivo plano se mantiene por compatibilidad con la estructura histórica
del repo. Las variantes con nombres repetidos se conservan por ID y nunca se
pisan entre sí.

Uso:
    N8N_API_KEY=... python3 n8n/sync/sync_from_prod.py [--dry-run]

Variables:
    N8N_API_KEY   API key de n8n (obligatoria; no se guarda en el repo)
    N8N_BASE_URL  Base de la API (default: producción)
    N8N_INSTANCE  Nombre de la instancia/directorio (default: produccion)

Después de correrlo:
    git diff n8n/   (verificar que no haya secretos de producción) y commitear.
"""
import json
import os
import re
import sys
import urllib.request

BASE = os.environ.get(
    "N8N_BASE_URL",
    "https://yobot-cw-n8n-main.bsj9p0.easypanel.host/api/v1",
).rstrip("/")
N8N_DIR = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
REPO_DIR = os.path.dirname(N8N_DIR)
INSTANCE = os.environ.get("N8N_INSTANCE", "produccion").strip()
INSTANCE_DIR = os.path.join(N8N_DIR, "instances", INSTANCE)

if not re.fullmatch(r"[A-Za-z0-9_-]+", INSTANCE):
    raise SystemExit(f"N8N_INSTANCE inválido: {INSTANCE!r}")

# prod -> dev: valores que no deben quedar versionados
SANITIZE = [
    ("https://yobot-cw-yobot-app.bsj9p0.easypanel.host", "https://w1206-app.site"),
    ("http://yobot_cw_yobot-app:3000", "http://rails:3000"),
    ("https://yobot-cw-n8n-main.bsj9p0.easypanel.host", "https://n8nn.w1206-app.site"),
    ("RZ2EoYFYa6ckmQqRMcdT7DHy", "TSL8r4ctWYzXJF9fiAS1Z8RV"),
    ("Postgres chatwoot_production", "Postgres chatwoot_development"),
]

KEEP_KEYS = ["name", "active", "id", "nodes", "connections", "settings"]


def api(path):
    req = urllib.request.Request(
        BASE + path,
        headers={
            "X-N8N-API-KEY": os.environ["N8N_API_KEY"],
            "Accept": "application/json",
        },
    )
    with urllib.request.urlopen(req, timeout=120) as res:
        return json.load(res)


def sanitize_text(value):
    for old, new in SANITIZE:
        value = value.replace(old, new)
    return value


def sanitize(obj):
    return json.loads(sanitize_text(json.dumps(obj, ensure_ascii=False)))


def serialize(obj):
    return json.dumps(obj, ensure_ascii=False, indent=2) + "\n"


def write_if_changed(path, obj, dry, changed, same):
    new_text = serialize(obj)
    old_text = ""
    if os.path.exists(path):
        with open(path, encoding="utf-8") as fh:
            old_text = fh.read()

    display = os.path.relpath(path, REPO_DIR).replace(os.sep, "/")
    if old_text == new_text:
        same.append(display)
        return

    changed.append(display)
    if not dry:
        os.makedirs(os.path.dirname(path), exist_ok=True)
        with open(path, "w", encoding="utf-8") as fh:
            fh.write(new_text)


def canonical_postsale_main(workflows, details):
    """El webhook de post-venta define cuál postsale_main es el canónico."""
    webhook = next((w for w in workflows if w["name"] == "reply_ai_postsale_webhook"), None)
    if webhook:
        detail = details[webhook["id"]]
        for node in detail.get("nodes", []):
            if "postsale_main" not in node.get("name", ""):
                continue
            parameter = node.get("parameters", {}).get("workflowId")
            target = parameter.get("value") if isinstance(parameter, dict) else parameter
            if target in details:
                return target

    candidates = [w for w in workflows if w["name"] == "reply_ai_postsale_main"]
    if not candidates:
        return None

    latest = max(candidates, key=lambda item: item.get("updatedAt", ""))
    print(
        "ADVERTENCIA: no se pudo resolver el postsale_main desde el webhook; "
        f"se usa el más reciente ({latest['id']}).",
        file=sys.stderr,
    )
    return latest["id"]


def main():
    if not os.environ.get("N8N_API_KEY"):
        print("Falta N8N_API_KEY en el entorno.", file=sys.stderr)
        return 1

    dry = "--dry-run" in sys.argv
    listing = api("/workflows?limit=100")["data"]
    workflows = sorted(
        (w for w in listing if w["name"].startswith("reply_ai_")),
        key=lambda item: (item["name"], item["id"]),
    )
    details = {workflow["id"]: api(f"/workflows/{workflow['id']}") for workflow in workflows}
    canonical_main_id = canonical_postsale_main(workflows, details)

    by_name = {}
    for workflow in workflows:
        by_name.setdefault(workflow["name"], []).append(workflow)

    changed, same = [], []

    # Snapshot completo por instancia: nunca colisiona por nombre repetido.
    for workflow in workflows:
        detail = details[workflow["id"]]
        clean = sanitize({key: detail[key] for key in KEEP_KEYS if key in detail})
        filename = f"{workflow['name']}.{workflow['id']}.json"
        write_if_changed(os.path.join(INSTANCE_DIR, filename), clean, dry, changed, same)

    # Archivos planos históricos: solo el canónico cuando hay nombres repetidos.
    for name, variants in by_name.items():
        if name == "reply_ai_postsale_main":
            chosen = next((w for w in variants if w["id"] == canonical_main_id), None)
            if chosen is None:
                chosen = max(variants, key=lambda item: item.get("updatedAt", ""))
        else:
            chosen = max(variants, key=lambda item: item.get("updatedAt", ""))
            if len(variants) > 1:
                print(
                    f"ADVERTENCIA: hay {len(variants)} workflows llamados {name}; "
                    f"el archivo plano usa {chosen['id']}.",
                    file=sys.stderr,
                )

        detail = details[chosen["id"]]
        clean = sanitize({key: detail[key] for key in KEEP_KEYS if key in detail})
        write_if_changed(os.path.join(N8N_DIR, f"{name}.json"), clean, dry, changed, same)

    manifest = {
        "instance": INSTANCE,
        "base_url": sanitize_text(BASE.rsplit("/api/v1", 1)[0]),
        "postsale_main_canonical_id": canonical_main_id,
        "workflows": [
            {
                "id": workflow["id"],
                "name": workflow["name"],
                "file": f"instances/{INSTANCE}/{workflow['name']}.{workflow['id']}.json",
                "active": workflow.get("active"),
                "updated_at": workflow.get("updatedAt"),
            }
            for workflow in workflows
        ],
    }
    write_if_changed(
        os.path.join(INSTANCE_DIR, "manifest.json"),
        manifest,
        dry,
        changed,
        same,
    )

    print(f"workflows reply_ai_*: {len(workflows)}")
    print(f"canonical postsale_main: {canonical_main_id}")
    print(f"sin cambios: {len(same)}")
    print(f"{'cambiarían' if dry else 'actualizados'}: {len(changed)}")
    for path in changed:
        print(f"  - {path}")
    if not dry and changed:
        print("\nRevisar con: git diff n8n/ (verificar que no haya secretos de producción)")

    return 0


if __name__ == "__main__":
    sys.exit(main())
