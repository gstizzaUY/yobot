#!/usr/bin/env python3
"""Mensajes manuales rechazados por Mercado Libre: estado de error visible (2026-12-29).

Uso: postsale_envio_fallido.py <workflow.json> <salida.json>

Aplica sobre reply_ai_postsale_outbound. Caso de origen: conversación 333 de la cuenta 9, un
mensaje de 434 caracteres que ML rechazó (400) mientras Reply lo mostraba como enviado.

send_to_ml y send_to_ml_with_attachments:
- Un texto de más de 350 caracteres (límite de la mensajería de post-venta de ML) no se envía.
- Si no se envía o ML (o el bridge) lo rechaza, el mensaje queda en estado fallido en Reply con
  el motivo (content_attributes.external_error), que el representante ve en la burbuja.
La dirección de Rails se toma del markDelivered del propio nodo, así sirve para el flujo local y
el de producción. Falla (assert) si algún nodo no tiene el código esperado.
"""
import json
import re
import sys

ML_MAX_LENGTH = 350


def node(wf, name):
    found = [n for n in wf['nodes'] if n['name'] == name]
    assert found, f'nodo no encontrado: {name}'
    return found[0]


def replace_once(text, old, new, label):
    assert text.count(old) == 1, f'{label}: se esperaba 1 coincidencia, hay {text.count(old)}'
    return text.replace(old, new)


RECEIVE_ONLY = "if ($env.REPLY_RECEIVE_ONLY === 'true' && account.receive_only === 'true') return { receive_only: true, text: text, skipped: true };\n"
LENGTH_CHECK = RECEIVE_ONLY + f"""// La mensajería de post-venta de Mercado Libre admite {ML_MAX_LENGTH} caracteres: un texto más largo no
// se envía y queda fallido en Reply con el motivo.
if (text.length > {ML_MAX_LENGTH}) {{
  await markFailed('No se envió: Mercado Libre admite hasta {ML_MAX_LENGTH} caracteres y el mensaje tiene ' + text.length + '.');
  return {{ skipped: true, reason: 'too_long', length: text.length }};
}}
"""

FAILURES = {
    "if (!res.ok) throw new Error('ML send: ' + res.status);":
        "if (!res.ok) {\n  await markFailed(await rejectionReason(res));\n  throw new Error('ML send: ' + res.status);\n}",
    "if (!res.ok) throw new Error('Bridge send-message: ' + res.status);":
        "if (!res.ok) {\n  await markFailed(await rejectionReason(res));\n  throw new Error('Bridge send-message: ' + res.status);\n}",
    "if (!res.ok) throw new Error('ML send (con adjuntos): ' + res.status);":
        "if (!res.ok) {\n  await markFailed(await rejectionReason(res));\n  throw new Error('ML send (con adjuntos): ' + res.status);\n}",
}

HELPERS = """

// Motivo visible del rechazo: el mensaje de ML si lo informa, si no el código de error.
async function rejectionReason(res) {
  let detail = '';
  try {
    const body = await res.json();
    detail = String((body && (body.message || body.error)) || '').slice(0, 160);
  } catch (e) {}
  return 'Mercado Libre rechazó el mensaje (error ' + res.status + ')' + (detail ? ': ' + detail : '') + '. No llegó al comprador.';
}

// Marca el mensaje como fallido en Reply con el motivo, que el representante ve en la burbuja.
async function markFailed(reason) {
  const cwMessageId = $('chatwoot_webhook').item.json.body.id;
  if (!cwMessageId) return;
  try {
    await fetch('__STATUS_URL__', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json', 'x-internal-secret': 'reply_ai_internal_2026' },
      body: JSON.stringify({ account_id: data.account_id, message_id: cwMessageId, status: 'failed', external_error: reason })
    });
  } catch (e) {}
}
"""


def patch_send(code, label):
    status_url = re.findall(r"await fetch\('([^']+/api/bridge/message-status)'", code)
    assert len(status_url) == 1, f'{label}: no se encontró la URL de message-status'
    code = replace_once(code, RECEIVE_ONLY, LENGTH_CHECK, f'{label} largo')
    applied = 0
    for old, new in FAILURES.items():
        if old in code:
            code = replace_once(code, old, new, f'{label} rechazo')
            applied += 1
    assert applied, f'{label}: no se encontró el manejo de rechazo'
    return code.rstrip() + HELPERS.replace('__STATUS_URL__', status_url[0])


def patch(wf):
    for name in ('send_to_ml', 'send_to_ml_with_attachments'):
        params = node(wf, name)['parameters']
        params['jsCode'] = patch_send(params['jsCode'], name)
    return wf


if __name__ == '__main__':
    source, target = sys.argv[1], sys.argv[2]
    with open(source, encoding='utf-8') as f:
        workflow = json.load(f)
    with open(target, 'w', encoding='utf-8') as f:
        json.dump(patch(workflow), f, ensure_ascii=False, indent=2)
