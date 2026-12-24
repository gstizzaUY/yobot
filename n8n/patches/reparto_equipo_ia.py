#!/usr/bin/env python3
"""Equipo también mientras atiende la IA (2026-12-23, sobre reparto_derivaciones.py).

Uso: reparto_equipo_ia.py <postsale_main.json> <questions_main.json> <directorio_salida>

La conversación que atiende la IA vuelve a tener el equipo de su bandeja, para que las vistas
por equipo muestren todo. El usuario Reply es miembro de los equipos y Rails
(ReplyAi::HumanHandoffAssignment) lo excluye del reparto.

El equipo se asigna después del usuario Reply y nunca a una conversación sin agente: Chatwoot
reparte entre los miembros en línea del equipo cuando se asigna equipo sin agente, y eso le
daría la conversación a un representante antes de que responda la IA. Por eso las
conversaciones se siguen creando sin equipo.

reply_ai_postsale_main
- get_or_create_conversation (ensureAssignment): si el agente es Reply (o se le acaba de
  asignar), agrega el equipo cuando falta.

reply_ai_questions_main
- chatwoot_conversation_create: agrega el equipo después de asignar Reply (real y simulación).

Falla (assert) si algún nodo no tiene el código esperado.
"""
import json
import os
import sys


def node(wf, name):
    found = [n for n in wf['nodes'] if n['name'] == name]
    assert found, f'nodo no encontrado: {name}'
    return found[0]


def replace_once(text, old, new, label):
    assert text.count(old) == 1, f'{label}: se esperaba 1 coincidencia, hay {text.count(old)}'
    return text.replace(old, new)


ENSURE_OLD = """// Mientras atiende la IA: agente Reply y sin equipo (2026-12-23). Las derivaciones
// (atencion-humana) las reparte Rails entre los representantes en línea: una derivada que
// quedó sin asignar no vuelve al agente Reply. Best-effort: no rompe el flujo si falla.
async function ensureAssignment(conv) {
  if (!conv || !conv.id) return;
  const hasAgent = !!(conv.meta && conv.meta.assignee && conv.meta.assignee.id);
  const handedOff = Array.isArray(conv.labels) && conv.labels.includes('atencion-humana');
  if (!hasAgent && !handedOff && acct.reply_agent_id) {
    await apiPostSafe.call(this, `/api/v1/accounts/${accountId}/conversations/${conv.id}/assignments`, { assignee_id: Number(acct.reply_agent_id) });
  }
}"""

ENSURE_NEW = """// Mientras atiende la IA: agente Reply + equipo Post-Venta (2026-12-23). El equipo va
// después de Reply: sin agente, Chatwoot repartiría la conversación entre los miembros en
// línea. Las derivaciones (atencion-humana) las reparte Rails entre los representantes: una
// derivada que quedó sin asignar no vuelve al agente Reply. Best-effort: no rompe el flujo.
async function ensureAssignment(conv) {
  if (!conv || !conv.id) return;
  const assigneeId = conv.meta && conv.meta.assignee && conv.meta.assignee.id;
  const hasTeam = !!(conv.meta && conv.meta.team && conv.meta.team.id);
  const handedOff = Array.isArray(conv.labels) && conv.labels.includes('atencion-humana');
  if (!acct.reply_agent_id) return;
  let withReply = Number(assigneeId) === Number(acct.reply_agent_id);
  if (!assigneeId && !handedOff) {
    await apiPostSafe.call(this, `/api/v1/accounts/${accountId}/conversations/${conv.id}/assignments`, { assignee_id: Number(acct.reply_agent_id) });
    withReply = true;
  }
  if (withReply && !hasTeam && acct.meli_team_id) {
    await apiPostSafe.call(this, `/api/v1/accounts/${accountId}/conversations/${conv.id}/assignments`, { team_id: Number(acct.meli_team_id) });
  }
}"""

def patch_postsale(wf):
    conv = node(wf, 'get_or_create_conversation')['parameters']
    conv['jsCode'] = replace_once(conv['jsCode'], ENSURE_OLD, ENSURE_NEW, 'ensureAssignment')
    return wf


def patch_questions(wf):
    create = node(wf, 'chatwoot_conversation_create')['parameters']
    lines = create['jsCode'].split('\n')
    reply_assignment = 'body: JSON.stringify({ assignee_id: Number(account.reply_agent_id) }) });'
    reply_lines = [i for i, line in enumerate(lines) if line.endswith(reply_assignment)]
    assert len(reply_lines) == 2, f'pre-venta: se esperaban 2 asignaciones de Reply, hay {len(reply_lines)}'
    for i in reversed(reply_lines):
        team_line = lines[i].replace('assignee_id: Number(account.reply_agent_id)', 'team_id: Number(account.meli_team_id)')
        indent = team_line[:len(team_line) - len(team_line.lstrip())]
        lines.insert(i + 1, f'{indent}if (account.meli_team_id) {team_line.lstrip()}')
    create['jsCode'] = '\n'.join(lines)
    return wf


if __name__ == '__main__':
    postsale_src, questions_src, out_dir = sys.argv[1], sys.argv[2], sys.argv[3]
    postsale = patch_postsale(json.load(open(postsale_src)))
    questions = patch_questions(json.load(open(questions_src)))
    json.dump(postsale, open(os.path.join(out_dir, 'postsale_main.json'), 'w'), ensure_ascii=False, indent=2)
    json.dump(questions, open(os.path.join(out_dir, 'questions_main.json'), 'w'), ensure_ascii=False, indent=2)
    print('ok')
