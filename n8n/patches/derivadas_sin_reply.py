#!/usr/bin/env python3
"""Derivadas sin asignar: n8n no les asigna el agente Reply (2026-12-24).

reply_ai_postsale_main
- get_or_create_conversation (ensureAssignment): una conversación con atencion-humana o
  esperando_respuesta_manual cuenta como derivada. Antes solo miraba atencion-humana y una
  derivada en modo manual (esperando_respuesta_manual, sin asignar) pasaba a Reply con el
  siguiente mensaje del comprador: salía de "Sin asignar" y la IA tampoco respondía.
  Reasignar a Reply una post-venta derivada ahora la devuelve a la IA (Rails).

Uso: derivadas_sin_reply.py <entrada.json> <salida.json>. Falla (assert) si el nodo no tiene
el código esperado.
"""
import json
import sys

OLD = "const handedOff = Array.isArray(conv.labels) && conv.labels.includes('atencion-humana');"
NEW = ("const handedOff = Array.isArray(conv.labels) &&\n"
       "    conv.labels.some(label => label === 'atencion-humana' || label === 'esperando_respuesta_manual');")


def main(src, dst):
    wf = json.load(open(src))
    [node] = [n for n in wf['nodes'] if n['name'] == 'get_or_create_conversation']
    code = node['parameters']['jsCode']
    assert code.count(OLD) == 1, 'ensureAssignment: código inesperado'
    node['parameters']['jsCode'] = code.replace(OLD, NEW)
    json.dump(wf, open(dst, 'w'), ensure_ascii=False, indent=2)


if __name__ == '__main__':
    main(sys.argv[1], sys.argv[2])
