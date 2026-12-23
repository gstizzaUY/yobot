#!/usr/bin/env python3
"""Reparto automático de las derivaciones entre los representantes (2026-12-23).

Uso: reparto_derivaciones.py <postsale_main.json> <questions_main.json> <directorio_salida>

Mientras atiende la IA, la conversación queda asignada al usuario Reply y sin equipo. Al
derivar (etiqueta atencion-humana, o esperando_respuesta_manual en pre-venta) Rails
(ReplyAi::HumanHandoffAssignment) asigna el equipo y reparte entre los representantes en
línea. Por eso los flujos dejan de asignar equipo y de volver a asignar al usuario Reply:

reply_ai_postsale_main
- get_or_create_conversation: crea la conversación sin equipo y no asigna equipo; asigna el
  usuario Reply solo si no hay agente y la conversación no está derivada (si quedó sin
  asignar porque no había nadie en línea, sigue sin asignar).
- facturacion_handoff y sentiment_handover: ya no asignan equipo ni usuario Reply después
  de la etiqueta (lo hacía y pisaba el reparto).
- assign_logistics_handoff: se elimina; logistics_handover_note pasa a set_human_label_logistica.

reply_ai_questions_main
- chatwoot_conversation_create: crea la conversación sin equipo (real y simulación).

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


ENSURE_ASSIGNMENT_OLD = """// Asignacion deterministica (A 2026-10-16): agente Reply (y equipo si faltara),
// sin depender de quien este online. Best-effort: no rompe el flujo si falla.
async function ensureAssignment(conv) {
  if (!conv || !conv.id) return;
  const hasAgent = !!(conv.meta && conv.meta.assignee && conv.meta.assignee.id);
  const hasTeam  = !!(conv.meta && conv.meta.team && conv.meta.team.id);
  if (!hasAgent && acct.reply_agent_id) {
    await apiPostSafe.call(this, `/api/v1/accounts/${accountId}/conversations/${conv.id}/assignments`, { assignee_id: Number(acct.reply_agent_id) });
  }
  if (!hasTeam && acct.meli_team_id) {
    await apiPostSafe.call(this, `/api/v1/accounts/${accountId}/conversations/${conv.id}/assignments`, { team_id: Number(acct.meli_team_id) });
  }
}"""

ENSURE_ASSIGNMENT_NEW = """// Mientras atiende la IA: agente Reply y sin equipo (2026-12-23). Las derivaciones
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

FACTURACION_OLD = """let teamResponse = null;
if (account.meli_team_id) {
  teamResponse = await call(
    `${API}/api/v1/accounts/${accountId}/conversations/${conversationId}/assignments`,
    { method: 'POST', headers, body: JSON.stringify({ team_id: Number(account.meli_team_id) }) }
  );
}

let agentResponse = null;
if (account.reply_agent_id) {
  agentResponse = await call(
    `${API}/api/v1/accounts/${accountId}/conversations/${conversationId}/assignments`,
    { method: 'POST', headers, body: JSON.stringify({ assignee_id: Number(account.reply_agent_id) }) }
  );
}

"""

FACTURACION_RESULT_OLD = """  labels_applied: labelResponse.statusCode >= 200 && labelResponse.statusCode < 300,
  team_assigned: teamResponse ? teamResponse.statusCode >= 200 && teamResponse.statusCode < 300 : false,
  agent_assigned: agentResponse ? agentResponse.statusCode >= 200 && agentResponse.statusCode < 300 : false
};"""

FACTURACION_RESULT_NEW = """  labels_applied: labelResponse.statusCode >= 200 && labelResponse.statusCode < 300
};"""

SENTIMENT_OLD = """let teamAssigned = false;
if (account.meli_team_id) teamAssigned = await call(`${base}/assignments`, { team_id: Number(account.meli_team_id) });
let agentAssigned = false;
if (account.reply_agent_id) agentAssigned = await call(`${base}/assignments`, { assignee_id: Number(account.reply_agent_id) });
"""

SENTIMENT_RESULT_OLD = "labels_applied: labelsApplied, team_assigned: teamAssigned, agent_assigned: agentAssigned };"
SENTIMENT_RESULT_NEW = "labels_applied: labelsApplied };"

CREATE_TEAM = 'team_id: account.meli_team_id, '


def patch_postsale(wf):
    conv = node(wf, 'get_or_create_conversation')['parameters']
    code = replace_once(conv['jsCode'], ENSURE_ASSIGNMENT_OLD, ENSURE_ASSIGNMENT_NEW, 'ensureAssignment')
    conv['jsCode'] = replace_once(code, '  team_id:    acct.meli_team_id,\n', '', 'crear sin equipo')

    billing = node(wf, 'facturacion_handoff')['parameters']
    code = replace_once(billing['jsCode'], FACTURACION_OLD, '', 'facturación: asignación')
    billing['jsCode'] = replace_once(code, FACTURACION_RESULT_OLD, FACTURACION_RESULT_NEW, 'facturación: resultado')

    sentiment = node(wf, 'sentiment_handover')['parameters']
    code = replace_once(sentiment['jsCode'], SENTIMENT_OLD, '', 'sentimiento: asignación')
    sentiment['jsCode'] = replace_once(code, SENTIMENT_RESULT_OLD, SENTIMENT_RESULT_NEW, 'sentimiento: resultado')

    node(wf, 'assign_logistics_handoff')
    wf['nodes'] = [n for n in wf['nodes'] if n['name'] != 'assign_logistics_handoff']
    connections = wf['connections']
    assert [c['node'] for c in connections['assign_logistics_handoff']['main'][0]] == ['set_human_label_logistica']
    assert [c['node'] for c in connections['logistics_handover_note']['main'][0]] == ['assign_logistics_handoff']
    connections['logistics_handover_note']['main'][0][0]['node'] = 'set_human_label_logistica'
    del connections['assign_logistics_handoff']
    return wf


def patch_questions(wf):
    create = node(wf, 'chatwoot_conversation_create')['parameters']
    code = create['jsCode']
    assert code.count(CREATE_TEAM) == 2, f'pre-venta: se esperaban 2 creaciones con equipo, hay {code.count(CREATE_TEAM)}'
    create['jsCode'] = code.replace(CREATE_TEAM, '')
    return wf


if __name__ == '__main__':
    postsale_src, questions_src, out_dir = sys.argv[1], sys.argv[2], sys.argv[3]
    postsale = patch_postsale(json.load(open(postsale_src)))
    questions = patch_questions(json.load(open(questions_src)))
    json.dump(postsale, open(os.path.join(out_dir, 'postsale_main.json'), 'w'), ensure_ascii=False, indent=2)
    json.dump(questions, open(os.path.join(out_dir, 'questions_main.json'), 'w'), ensure_ascii=False, indent=2)
    print('ok')
