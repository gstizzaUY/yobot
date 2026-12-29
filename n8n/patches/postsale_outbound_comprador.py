#!/usr/bin/env python3
"""Mensajes manuales de post-venta a compradores con contacto de pre-venta (2026-12-29).

Uso: postsale_outbound_comprador.py <workflow.json> <salida.json>

Aplica sobre reply_ai_postsale_outbound. Caso de origen: conversación 333 de la cuenta 9. El
contacto del comprador se creó en pre-venta con identifier "ml_buyer_<id>" y la conversación de
post-venta lo reusa: filter_and_extract mandaba ese identifier como destinatario y Mercado Libre
rechazaba (400) todos los mensajes manuales, de cualquier largo. Ahora se envía solo el id.
Falla (assert) si el nodo no tiene el código esperado.
"""
import json
import sys

OLD = "const buyerId = String(conv.meta?.sender?.identifier || '');"
NEW = ("// El contacto puede venir de pre-venta (identifier \"ml_buyer_<id>\"): ML espera solo el id.\n"
       "const buyerId = String(conv.meta?.sender?.identifier || '').replace(/^ml_buyer_/, '');")


def patch(wf):
    found = [n for n in wf['nodes'] if n['name'] == 'filter_and_extract']
    assert found, 'nodo no encontrado: filter_and_extract'
    params = found[0]['parameters']
    assert params['jsCode'].count(OLD) == 1, 'filter_and_extract: no se encontró el destinatario esperado'
    params['jsCode'] = params['jsCode'].replace(OLD, NEW)
    return wf


if __name__ == '__main__':
    source, target = sys.argv[1], sys.argv[2]
    with open(source, encoding='utf-8') as f:
        workflow = json.load(f)
    with open(target, 'w', encoding='utf-8') as f:
        json.dump(patch(workflow), f, ensure_ascii=False, indent=2)
