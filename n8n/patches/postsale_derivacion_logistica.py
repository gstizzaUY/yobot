#!/usr/bin/env python3
"""Derivación logística por falta de contexto y respuestas aprobadas fuera de tema (2026-12-22).

Uso: postsale_derivacion_logistica.py <workflow.json> <salida.json>

Aplica sobre reply_ai_postsale_main (producción vigente). Caso de origen: conversación 331
de la cuenta 9, donde el comprador preguntó a qué hora pasaban a entregar un cambio por
garantía y la IA respondió la respuesta aprobada de "ingreso al domicilio".

context_assembler deriva a un humano (logistics_handoff_required) cuando:
- horario_no_confirmado: el comprador pregunta la hora de entrega y el historial no tiene
  una entrega confirmada vigente con franja horaria.
- gestion_posventa_en_curso: el historial muestra un reclamo, cambio, devolución o garantía
  y el comprador pregunta por una entrega (los datos de envío de ML son del envío original).
- envio_ya_entregado: Mercado Libre informa el envío como entregado y el comprador pregunta
  por una entrega.
Además, las respuestas aprobadas de la base de conocimiento cuyo tema no coincide con la
consulta se quitan del contexto que recibe el modelo. generate_logistics_response agrega
la regla de responder solo lo preguntado. logistics_handover_note usa saltos de línea reales
(antes mostraba "\\n" literal en la nota).

El simulador de post-venta usa este mismo flujo (simulation_history y envío simulado), así
que las reglas aplican igual en simulación. Falla (assert) si algún nodo no tiene el código
esperado.
"""
import json
import sys


def node(wf, name):
    found = [n for n in wf['nodes'] if n['name'] == name]
    assert found, f'nodo no encontrado: {name}'
    return found[0]


def replace_once(text, old, new, label):
    assert text.count(old) == 1, f'{label}: se esperaba 1 coincidencia, hay {text.count(old)}'
    return text.replace(old, new)


SIGNALS_ANCHOR = "const wantsStatus = /estado (del|de mi) (envio|pedido)|donde esta|ya salio|ya despach|en camino|demora|demorado|sigue igual/.test(currentMessageText);\n"
SIGNALS = SIGNALS_ANCHOR + r"""const wantsDeliveryTime = /a que (hora|hs|horario)|que hora|que horario|en que horario|horario (aprox|aproximado|estimado|de entrega|de llegada)|hora (aprox|aproximada|estimada|de entrega|de llegada)/.test(currentMessageText);
const asksAboutDelivery = wantsTracking || wantsSpecificDate || wantsDeliveryTime || wantsStatus ||
  /entrega|entregan|van a pasar|pasan a|vienen a|van a venir|cuando (me )?llega|llegaria|me lo traen|lo traen|retiran/.test(currentMessageText);
// Franja confirmada por el vendedor en el historial (misma detección que ENTREGA CONFIRMADA EN HISTORIAL).
const confirmedWindowKnown = Boolean(historyConfirmedDelivery && historyConfirmedDelivery.isUsable && /\bhs$/.test(historyConfirmedDelivery.display));
// Reclamo, cambio, devolución o garantía en curso: la entrega por la que pregunta no es la del envío de ML.
const postSaleCaseInHistory = /reclamo|(cambio|reemplazo|reposicion|recambio) (del|de la|de|por) (producto|articulo|colchon|sommier|base|unidad|garantia)|devoluci|garantias|por garantia|retiro del producto/.test(historyText);
const shipmentDelivered = String(shipmentStatus || '').toLowerCase() === 'delivered';
"""

REASONS_ANCHOR = "if (simulatedIntegrationFailure && !historyHasLogisticsData) logisticsHandoffReasons.push('integracion_envio_fallida');\n"
REASONS = REASONS_ANCHOR + """if (wantsDeliveryTime && !confirmedWindowKnown) logisticsHandoffReasons.push('horario_no_confirmado');
if (postSaleCaseInHistory && asksAboutDelivery) logisticsHandoffReasons.push('gestion_posventa_en_curso');
if (shipmentDelivered && asksAboutDelivery) logisticsHandoffReasons.push('envio_ya_entregado');
"""

KNOWLEDGE_ANCHOR = "  return null;\n})();\n\nconst shipCtx = shippingData"
KNOWLEDGE = "  return null;\n})();\n\n" + r"""// Respuestas aprobadas fuera de tema: se quitan del conocimiento que recibe el modelo para
// que no las copie cuando el comprador pregunta otra cosa.
const approvedScenarioApplies = {
  delay: delaySignal || wantsStatus,
  home_access: homeAccessSignal,
  return: /devoluc|devolver|reembolso/.test(currentMessageText),
  warranty: /garantia|falla|roto|rota|defect|no funciona|cambio/.test(currentMessageText),
  schedule: wantsDeliveryTime || wantsSpecificDate || mentionsScheduleWindow || wantsReschedule,
  tracking: wantsTracking,
  general: true
};
let knowledgeForPrompt = String(ragResult?.context || '');
for (const response of approvedResponses) {
  if (response === approvedResponse || approvedScenarioApplies[response.scenario] !== false) continue;
  for (const line of response.content.split('\n')) {
    if (line.length < 20) continue;
    knowledgeForPrompt = knowledgeForPrompt.split(line).join('[respuesta aprobada omitida: no corresponde a esta consulta]');
  }
}

""" + "const shipCtx = shippingData"

PROMPT_ANCHOR = "copiá su texto exacto sin reformularlo, sin omitir párrafos y sin agregar fecha vencida ni tracking que no formen parte de esa respuesta."
PROMPT = PROMPT_ANCHOR + " Respondé solo lo que el cliente preguntó: nunca uses una respuesta aprobada ni información de otro tema (por ejemplo, condiciones de ingreso al domicilio cuando pregunta por el horario de entrega)."


def patch(wf):
    ctx = node(wf, 'context_assembler')['parameters']
    code = ctx['jsCode']
    code = replace_once(code, SIGNALS_ANCHOR, SIGNALS, 'señales')
    code = replace_once(code, REASONS_ANCHOR, REASONS, 'motivos')
    code = replace_once(code, KNOWLEDGE_ANCHOR, KNOWLEDGE, 'conocimiento')
    code = replace_once(
        code,
        "`BASE DE CONOCIMIENTO:\\n${ragResult?.context || '(sin documentación)'}`",
        "`BASE DE CONOCIMIENTO:\\n${knowledgeForPrompt || '(sin documentación)'}`",
        'bloque de conocimiento'
    )
    ctx['jsCode'] = code

    gen = node(wf, 'generate_logistics_response')['parameters']
    gen['body'] = replace_once(gen['body'], PROMPT_ANCHOR, PROMPT, 'prompt logística')

    note = node(wf, 'logistics_handover_note')['parameters']['bodyParameters']['parameters']
    content = [p for p in note if p['name'] == 'content'][0]
    assert '\\n' in content['value'], 'nota logística: no tiene saltos de línea literales'
    content['value'] = content['value'].replace('\\n', '\n')
    return wf


if __name__ == '__main__':
    src, dst = sys.argv[1], sys.argv[2]
    workflow = json.load(open(src))
    json.dump(patch(workflow), open(dst, 'w'), ensure_ascii=False, indent=2)
    print('ok')
