#!/usr/bin/env python3
"""Aplica a reply_ai_postsale_main los cambios de ráfagas, adjuntos sin texto y
derivación por sentimiento (2026-12-21).

Uso: postsale_rafagas.py <workflow.json> <salida.json>

El JSON es el workflow tal como lo devuelve la API de n8n (nodes, connections...).
URLs y tokens se toman del propio workflow, así sirve para producción y local.
Falla (assert) si algún nodo no tiene el código esperado: no aplica a ciegas.
"""
import json
import re
import sys
import uuid


def node(wf, name):
    found = [n for n in wf['nodes'] if n['name'] == name]
    assert found, f'nodo no encontrado: {name}'
    return found[0]


def replace_once(text, old, new, label):
    assert text.count(old) == 1, f'{label}: se esperaba 1 coincidencia, hay {text.count(old)}'
    return text.replace(old, new)


def link(wf, src, dst, output=0):
    outputs = wf['connections'].setdefault(src, {}).setdefault('main', [])
    while len(outputs) <= output:
        outputs.append([])
    outputs[output] = [{'node': dst, 'type': 'main', 'index': 0}]


def add_code_node(wf, name, code, position):
    assert not any(n['name'] == name for n in wf['nodes']), f'ya existe {name}'
    wf['nodes'].append({
        'parameters': {'jsCode': code},
        'id': str(uuid.uuid4()),
        'name': name,
        'type': 'n8n-nodes-base.code',
        'typeVersion': 2,
        'position': position
    })


def environment(wf):
    fact = node(wf, 'facturacion_handoff')['parameters']['jsCode']
    api = re.search(r"const API = '([^']+)';", fact).group(1)
    token = re.search(r"const CHATWOOT_TOKEN = '([^']+)';", fact).group(1)
    check = node(wf, 'check_human_reply')['parameters']
    internal = re.match(r'(https?://[^/]+)/', check['url']).group(1)
    secret = check['headerParameters']['parameters'][0]['value']
    return api, token, internal, secret


PENDING_BURST = r"""// Ráfaga: mensajes del comprador sin respuesta. La consulta a responder es la ráfaga
// completa, así la respuesta al último mensaje considera los anteriores.
const trigger = $('Execute Workflow Trigger').first().json.body || {};
const current = String($('normalize_message').first().json.text || '').trim();
if (trigger.simulation === true) {
  const history = Array.isArray(trigger.simulation_history) ? trigger.simulation_history : [];
  const earlier = [];
  for (let i = history.length - 1; i >= 0 && history[i].role === 'buyer'; i--) {
    earlier.unshift(String(history[i].content || '').trim());
  }
  return {
    simulation: true,
    pending_count: earlier.length + 1,
    pending_text: [...earlier, current].filter(Boolean).join('\n'),
    last_incoming_id: null,
    attachment_notes: ''
  };
}
try {
  const res = await this.helpers.httpRequest({
    method: 'POST',
    url: '__INTERNAL__/api/postsale/pending-burst',
    headers: { 'Content-Type': 'application/json', 'x-internal-secret': '__SECRET__' },
    body: {
      account_id: $('get_account_details').first().json.chatwoot_account_id,
      conversation_id: $('get_or_create_conversation').first().json.id
    },
    json: true,
    timeout: 15000
  });
  // Referencia: el mensaje de ESTA ejecución (las ejecuciones de una ráfaga pueden correr a la vez).
  let ownId = null;
  try { ownId = $('chatwoot_add_incoming_message').first().json.id || null; } catch (e) {}
  if (!ownId) {
    try { const items = $('chatwoot_add_incoming_multipart').all(); ownId = items[items.length - 1]?.json?.id || null; } catch (e) {}
  }
  return { ...res, last_incoming_id: ownId || res.last_incoming_id, pending_text: res.pending_text || current };
} catch (e) {
  // Sin endpoint: se comporta como antes (solo el mensaje actual, sin agrupar).
  return { pending_count: 1, pending_text: current, last_incoming_id: null, attachment_notes: '', error: String(e.message || e) };
}
"""

SENTIMENT_HANDOVER = r"""// Derivación por sentimiento/repetición/mención legal (eval_handoff). Silenciosa para
// el comprador: nota interna, etiquetas, equipo/agente y evento en el log.
const API = '__API__';
const TOKEN = '__TOKEN__';
const http = this.helpers;
const ctx = $('context_assembler').first().json;
const account = $('get_account_details').first().json;
const evaluation = $('eval_handoff').first().json;
const conversationId = $('get_or_create_conversation').first().json.id;
const accountId = account.chatwoot_account_id;
const headers = { api_access_token: TOKEN, 'Content-Type': 'application/json' };
const REASONS = {
  enojado_2_turnos: 'El comprador está enojado en dos mensajes seguidos',
  loop_3_mensajes: 'El comprador repite el mismo mensaje',
  mencion_legal: 'El comprador hace una mención legal o grave'
};
const reasons = String(evaluation.handoff_reason || '').split(',').filter(Boolean);
const reasonText = reasons.map(r => REASONS[r] || r).join('; ') || 'Señales del comprador';
const call = async (url, body) => {
  try {
    const r = await http.httpRequest({ method: 'POST', url, headers, body: JSON.stringify(body), json: false, returnFullResponse: true, timeout: 30000 });
    return r.statusCode >= 200 && r.statusCode < 300;
  } catch (e) { return false; }
};
const note = [
  'Derivación IA — señales del comprador',
  '',
  `Motivo: ${reasonText}`,
  `Sentimiento: ${evaluation.sentiment || 'N/D'}`,
  '',
  'Mensaje(s) del comprador:',
  `"${String(ctx.message || '').slice(0, 1500)}"`,
  '',
  `Pedido: ${ctx.order_context || '(sin pedido)'}`,
  '',
  'La IA no respondió al comprador.'
].join('\n');
const base = `${API}/api/v1/accounts/${accountId}/conversations/${conversationId}`;
const noteCreated = await call(`${base}/messages`, { content: note, message_type: 'outgoing', private: true });
const labelsApplied = await call(`${base}/labels`, { labels: ['atencion-humana', 'atencion-prioritaria'] });
let teamAssigned = false;
if (account.meli_team_id) teamAssigned = await call(`${base}/assignments`, { team_id: Number(account.meli_team_id) });
let agentAssigned = false;
if (account.reply_agent_id) agentAssigned = await call(`${base}/assignments`, { assignee_id: Number(account.reply_agent_id) });
try {
  const msgId = $('normalize_message').first().json.id || Date.now();
  await http.httpRequest({
    method: 'POST',
    url: '__INTERNAL__/api/internal/conversation-events',
    headers: { 'Content-Type': 'application/json', 'x-internal-secret': '__SECRET__' },
    body: JSON.stringify({
      account_id: accountId,
      conversation_id: conversationId,
      source: 'n8n',
      group_key: 'n8n:' + conversationId + ':' + msgId,
      events: [{
        category: 'handoff',
        kind: 'sentiment_handoff',
        summary: 'Derivación a humano: ' + reasonText,
        payload: { reasons, sentiment: evaluation.sentiment || '', repeat_count: evaluation.repeat_count || 0 },
        dedupe_key: 'n8n-sentiment-handoff-' + conversationId + '-' + msgId
      }]
    }),
    json: false,
    returnFullResponse: true,
    timeout: 15000
  });
} catch (e) {}
return { handoff: true, reasons, note_created: noteCreated, labels_applied: labelsApplied, team_assigned: teamAssigned, agent_assigned: agentAssigned };
"""

BURST_CANCEL_EVENT = r"""if (check.cancel === true && check.reason === 'newer_buyer_message') {
  // Ráfaga: el comprador siguió escribiendo; responde la ejecución del último mensaje.
  try {
    const msgId = $('normalize_message').first().json.id || Date.now();
    await this.helpers.httpRequest({
      method: 'POST',
      url: '__INTERNAL__/api/internal/conversation-events',
      headers: { 'Content-Type': 'application/json', 'x-internal-secret': '__SECRET__' },
      body: JSON.stringify({
        account_id: account.chatwoot_account_id,
        conversation_id: conv.id,
        source: 'n8n',
        group_key: 'n8n:' + conv.id + ':' + msgId,
        events: [{
          category: 'bot',
          kind: 'burst_grouped',
          summary: 'Respuesta agrupada: el comprador siguió escribiendo; se responde junto con su último mensaje',
          payload: { reason: check.reason },
          dedupe_key: 'n8n-burst-grouped-' + conv.id + '-' + msgId
        }]
      }),
      json: false,
      returnFullResponse: true,
      timeout: 15000
    });
  } catch (e) {}
  return { label_updated: false, reason: check.reason };
}
if (check.cancel === true && check.reason === 'human_reply_after_trigger') {"""


def patch(wf):
    api, token, internal, secret = environment(wf)
    fill = lambda code: (code.replace('__API__', api).replace('__TOKEN__', token)
                         .replace('__INTERNAL__', internal).replace('__SECRET__', secret))

    # 1. Ráfaga pendiente antes de buscar documentos.
    rag = node(wf, 'rag_search')
    add_code_node(wf, 'get_pending_burst', fill(PENDING_BURST), [rag['position'][0] - 120, rag['position'][1] + 220])
    link(wf, 'should_ai_respond?', 'get_pending_burst', 0)
    link(wf, 'get_pending_burst', 'rag_search', 0)

    # 2. RAG: consulta = ráfaga; nunca vacía (adjunto sin texto) y sin cortar el flujo si falla.
    rag['parameters']['body'] = replace_once(
        rag['parameters']['body'],
        "query: $('normalize_message').first().json.text,",
        "query: ($('get_pending_burst').first().json.pending_text || $('normalize_message').first().json.text || "
        "'Consulta del comprador con un adjunto'),",
        'rag_search query')
    rag['onError'] = 'continueRegularOutput'

    # 3. Contexto: el mensaje a responder es la ráfaga, con los adjuntos anteriores.
    ca = node(wf, 'context_assembler')['parameters']
    code = ca['jsCode']
    code = replace_once(code, "const msgDetails  = getSafe('normalize_message');\n",
                        "const msgDetails  = getSafe('normalize_message');\n"
                        "const burst = getSafe('get_pending_burst');\n"
                        "const burstText = String(burst.pending_text || msgDetails.text || '').trim();\n",
                        'context_assembler burst')
    code = replace_once(code, "const currentMessageText = String(msgDetails.text || '')",
                        "const currentMessageText = String(burstText || '')", 'context_assembler current')
    code = replace_once(code, "  `ADJUNTO DEL CLIENTE: ${attachmentCtx || '(ninguno)'}`,",
                        "  `ADJUNTO DEL CLIENTE: ${[burst.attachment_notes, attachmentCtx].filter(Boolean).join('\\n') || '(ninguno)'}`,",
                        'context_assembler adjunto')
    code = replace_once(code, "  message:               msgDetails.text || '',",
                        "  message:               burstText || (attachmentCtx ? '(el comprador envió un adjunto sin texto)' : ''),\n"
                        "  burst_count:           Number(burst.pending_count || 1),",
                        'context_assembler message')
    ca['jsCode'] = code

    # 4. Cortesía: no cerrar si hay una consulta del comprador sin responder.
    lc = node(wf, 'check_lifecycle')['parameters']
    code = lc['jsCode']
    code = replace_once(code, """    return payload
      .filter(item => !item.private && item.content && (item.message_type === 0 || item.message_type === 1))
      .map(item => item.content || '')
      .join(' ');
  } catch (e) {
    return '';
  }""", """    // Respondido = mensaje público o respuesta de la IA (nota privada en modo solo recepción).
    const turns = payload.filter(item => (item.message_type === 0 || item.message_type === 1) &&
      (!item.private || item.content_attributes?.source === 'n8n_ai'));
    pendingBuyerMessage = turns.length > 0 && turns[turns.length - 1].message_type === 0;
    const visible = payload.filter(item => !item.private && (item.message_type === 0 || item.message_type === 1));
    return visible
      .filter(item => item.content)
      .map(item => item.content || '')
      .join(' ');
  } catch (e) {
    return '';
  }""", 'check_lifecycle history')
    code = replace_once(code, "const httpHelpers = this.helpers;\n",
                        "const httpHelpers = this.helpers;\nlet pendingBuyerMessage = false;\n", 'check_lifecycle var')
    code = replace_once(code, "  historyRaw = triggerBody.simulation_history.map(item => item.content || '').join(' ');\n",
                        "  historyRaw = triggerBody.simulation_history.map(item => item.content || '').join(' ');\n"
                        "  const lastSim = triggerBody.simulation_history[triggerBody.simulation_history.length - 1];\n"
                        "  pendingBuyerMessage = Boolean(lastSim && lastSim.role === 'buyer');\n",
                        'check_lifecycle sim')
    code = replace_once(code, "} else if (estado === 'activa' && esCortesia && autoResolve) {",
                        "} else if (estado === 'activa' && esCortesia && autoResolve && !pendingBuyerMessage) {",
                        'check_lifecycle cortesia')
    code = replace_once(code, "  esCortesia,\n", "  esCortesia,\n  pending_buyer_message: pendingBuyerMessage,\n",
                        'check_lifecycle output')
    lc['jsCode'] = code

    # 4b. Cierre por cortesía: corre antes de crear/buscar la conversación; usar la ya existente.
    for name in ('close_cortesia_note', 'resolve_cortesia_conversation'):
        cortesia = node(wf, name)
        cortesia['parameters']['url'] = replace_once(cortesia['parameters']['url'], "$('get_or_create_conversation').item.json.id",
                                                     "$('get_account_details').first().json.existing_pv_conversation_id", name)
        cortesia['onError'] = 'continueRegularOutput'

    # 4c. Reapertura y bloqueo: mismos nodos que corren antes de crear/buscar la conversación.
    for name in ('reopen_conversation_chatwoot', 'block_note', 'set_blocked_label'):
        lifecycle_node = node(wf, name)
        lifecycle_node['parameters']['url'] = replace_once(lifecycle_node['parameters']['url'], "$('get_or_create_conversation').item.json.id",
                                                           "$('get_account_details').first().json.existing_pv_conversation_id", name)
        lifecycle_node['onError'] = 'continueRegularOutput'
    reopen = node(wf, 'reopen_conversation_chatwoot')['parameters']
    reopen['url'] = replace_once(reopen['url'], '/reopen', '/toggle_status', 'reopen url')
    reopen['sendBody'] = True
    reopen['specifyBody'] = 'json'
    reopen['jsonBody'] = '{"status": "open"}'
    reopen_db = node(wf, 'reopen_order_db')['parameters']
    reopen_db['query'] = replace_once(reopen_db['query'], "WHERE id = '{{ $json.order_db_id }}';",
                                      "WHERE id::text = '{{ $('check_lifecycle').first().json.order_db_id }}';", 'reopen_order_db')

    block = node(wf, 'block_note')['parameters']['bodyParameters']['parameters'][0]
    block['value'] = replace_once(block['value'], '{{ $json.blocked_substatus }}',
                                  "{{ $('check_lifecycle').first().json.blocked_substatus }}", 'block_note substatus')

    # 5. Señales por mensaje (sentimiento, repetición, mención legal) antes de la espera.
    link(wf, 'classify_intent', 'detect_sentiment', 0)
    for name in ('update_sentiment_db', 'update_loop_db', 'apply_handoff_db'):
        params = node(wf, name)['parameters']
        params['query'] = replace_once(params['query'], "WHERE id = '{{ $('check_lifecycle').item.json.order_db_id }}';",
                                       "WHERE id::text = '{{ $('check_lifecycle').first().json.order_db_id }}';", name)
    loop = node(wf, 'update_loop_db')['parameters']
    loop['query'] = replace_once(loop['query'], "ultimos_mensajes_comprador = '{{ $json.ultimos_nuevos }}'::jsonb",
                                 "ultimos_mensajes_comprador = '{{ JSON.stringify($json.ultimos_nuevos).replace(/'/g, \"''\") }}'::jsonb",
                                 'update_loop_db ultimos')
    ev = node(wf, 'eval_handoff')['parameters']
    # Pedir un humano sigue el camino de soporte existente (normalize_intent); no se deriva por eso aquí.
    ev['jsCode'] = replace_once(ev['jsCode'], "if (sent.requiere_humano) motivos.push('cliente_solicita_humano');\n", '',
                                'eval_handoff requiere_humano')
    hr = node(wf, 'handoff_router')
    add_code_node(wf, 'sentiment_handover', fill(SENTIMENT_HANDOVER), [hr['position'][0] + 600, hr['position'][1] + 240])
    link(wf, 'handoff_router', 'apply_handoff_db', 0)
    link(wf, 'handoff_router', 'Wait delay pv', 1)
    link(wf, 'apply_handoff_db', 'sentiment_handover', 0)
    wait = node(wf, 'Wait delay pv')['parameters']
    wait['amount'] = wait['amount'].replace("$('context_assembler').item.json", "$('context_assembler').first().json")

    # 6. Después de la espera: cancelar si el comprador siguió escribiendo.
    chk = node(wf, 'check_human_reply')['parameters']
    chk['body'] = replace_once(chk['body'], "simulation: $('Execute Workflow Trigger').first().json.body.simulation === true }) }}",
                               "simulation: $('Execute Workflow Trigger').first().json.body.simulation === true, "
                               "last_incoming_id: $('get_pending_burst').first().json.last_incoming_id || null }) }}",
                               'check_human_reply body')
    cancel = node(wf, 'handle_ai_cancel')['parameters']
    cancel['jsCode'] = replace_once(cancel['jsCode'], "if (check.cancel === true && check.reason === 'human_reply_after_trigger') {",
                                    fill(BURST_CANCEL_EVENT), 'handle_ai_cancel')

    # 7b. Ráfaga en una venta nueva: varias ejecuciones crean la conversación a la vez
    # (422 por source_id o conversaciones duplicadas). Todas usan la de id más bajo.
    goc = node(wf, 'get_or_create_conversation')['parameters']
    code = goc['jsCode']
    code = replace_once(code, "existing = convs.find(c => {", "existing = convs.filter(c => {", 'get_or_create filter')
    code = replace_once(code, """  );
});
if (!existing) {
  existing = await findBySourceId();""", """  );
}).sort((a, b) => a.id - b.id)[0];
if (!existing) {
  existing = await findBySourceId();""", 'get_or_create sort')
    code = replace_once(code, """const created = await apiPost.call(this, `/api/v1/accounts/${accountId}/conversations`, {""",
                        """const samePack = c => String(c.inbox_id) === inboxId &&
  (String(c.meta?.source_id) === packId || String((c.additional_attributes || {}).pack_id) === packId);
let created;
try {
  created = await apiPost.call(this, `/api/v1/accounts/${accountId}/conversations`, {""", 'get_or_create create')
    code = replace_once(code, """    pack_id: packId
  }
});
await ensureAssignment.call(this, created);
return { id: created.id, _reused: false };""", """    pack_id: packId
  }
});
} catch (e) {
  created = null;
}
// Ráfaga en venta nueva: esperar a que terminen las demás creaciones y usar la conversación más antigua.
await new Promise(resolve => setTimeout(resolve, 1500));
const after = await apiGet.call(this, `/api/v1/accounts/${accountId}/contacts/${contactId}/conversations`);
const canonical = (after?.payload || []).filter(samePack).sort((a, b) => a.id - b.id)[0] ||
  (created ? null : await findBySourceId.call(this));
if (!created && !canonical) throw new Error('No se pudo crear ni encontrar la conversación del pack ' + packId);
if (canonical && (!created || canonical.id !== created.id)) {
  if (created) {
    // Duplicada y vacía: se resuelve para no dejarla abierta.
    await apiPostSafe.call(this, `/api/v1/accounts/${accountId}/conversations/${created.id}/toggle_status`, { status: 'resolved' });
  }
  await ensureAssignment.call(this, canonical);
  return { id: canonical.id, _reused: true, _race: true };
}
await ensureAssignment.call(this, created);
return { id: created.id, _reused: false };""", 'get_or_create race')
    goc['jsCode'] = code

    # 7. Evento de intención: cuántos mensajes agrupó la respuesta.
    ni = node(wf, 'normalize_intent')['parameters']
    code = replace_once(ni['jsCode'], "        summary: 'Intención detectada: ' + (raResolvedIntent || 'sin clasificar'),\n"
                        "        payload: { intent: raResolvedIntent, model_intent: modelIntent },",
                        "        summary: 'Intención detectada: ' + (raResolvedIntent || 'sin clasificar') + "
                        "(Number(ctx.burst_count || 1) > 1 ? ' · agrupó ' + ctx.burst_count + ' mensajes' : ''),\n"
                        "        payload: { intent: raResolvedIntent, model_intent: modelIntent, burst_count: Number(ctx.burst_count || 1) },",
                        'normalize_intent event')
    ni['jsCode'] = code
    return wf


if __name__ == '__main__':
    source, target = sys.argv[1], sys.argv[2]
    workflow = json.load(open(source))
    json.dump(patch(workflow), open(target, 'w'), ensure_ascii=False, indent=1)
    print('ok', target)
