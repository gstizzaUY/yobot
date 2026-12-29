#!/usr/bin/env python3
"""ME1 por transportista, tolerancia a errores de tipeo y espera pendiente (2026-12-29).

Uso: postsale_me1_transportistas.py <workflow.json> <salida.json>

Aplica sobre reply_ai_postsale_main. Caso de origen: conversación 333 de la cuenta 9 (envío ME1
por Andreani). La IA informó la fecha estimada de Mercado Libre como fecha de entrega, no derivó
pese a una diferencia de dirección pendiente, y clasificó "Bueno. Sigo esperando. Gracias" como
cierre.

context_assembler:
- Opción de la cuenta post_venta_ia.logistica.me1_fecha_ml_no_confirmada: en ME1 la fecha
  estimada de Mercado Libre no es una entrega confirmada y no se informa. El transportista sale
  del historial (el más reciente que informó el representante; un mensaje que solo enumera
  opciones no cuenta):
  - OCA o Andreani: se informa el seguimiento y que la fecha es tentativa. Sin fecha confirmada
    no deriva; deriva si no hay seguimiento informado.
  - Logística propia o sin informar: vale solo la fecha y franja confirmadas por el
    representante; si no están, deriva.
  - Una demora (no llegó, pasó la fecha) deriva.
- Inconveniente de dirección pendiente: si el comprador planteó una diferencia de dirección y
  ningún mensaje posterior de un representante la trató, una consulta de entrega deriva.
- Errores de tipeo: las palabras clave se comparan con tolerancia ("cuando me legales",
  "segimiento", "cuadno") antes de evaluar las señales logísticas.
- Los enlaces de Andreani y de correo se reconocen como seguimiento.

generate_logistics_response: suma Andreani y la regla de derivar con la respuesta exacta de
derivación (falta información, demora a investigar, inconveniente pendiente o las instrucciones
del vendedor lo indican). if_fallback_logistica? ya deriva en silencio con esa respuesta.

classify_intent / normalize_intent: un mensaje de espera ("sigo esperando", "aguardo") nunca es
cierre: pasa a logística, o a saludo si el envío ya está entregado.

Falla (assert) si algún nodo no tiene el código esperado.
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


# ── context_assembler ────────────────────────────────────────────────────────

MODALITY_ANCHOR = "const shipModality = shippingModality();\n"
MODALITY = MODALITY_ANCHOR + """// ME1 con fecha de Mercado Libre no confirmada (opción de la cuenta): la fecha estimada de ML
// no es una entrega confirmada y no se informa; vale lo que informó el representante.
const me1WithoutMlDate = pvIa?.logistica?.me1_fecha_ml_no_confirmada === true &&
  String(shipModality).toLowerCase() === 'me1';
"""

ETA_ANCHOR = "const etaStatus = etaUtc === null\n"
ETA = "const etaStatus = me1WithoutMlDate ? 'no aplica en ME1' : etaUtc === null\n"

CONFIRMED_ANCHOR = "const historyConfirmedDelivery = extractHistoryConfirmedDelivery();\n"
CONFIRMED = r"""// Transportista ME1 que informó el representante (el más reciente). Un mensaje que solo
// enumera opciones ("con logística propia o Correo OCA, según tu zona") no lo asigna.
const detectMe1Carrier = () => {
  for (let i = historyEntries.length - 1; i >= 0; i--) {
    const entry = historyEntries[i];
    if (!entry.isSeller || !entry.content) continue;
    const text = normalizeHistoryText(entry.content);
    if (/logistica propia o |\bo (por )?(correo )?oca\b|\boca o /.test(text)) continue;
    if (/andreani/.test(text)) return 'Andreani';
    if (/\boca\b|oca\.com/.test(text)) return 'OCA';
    if (/logistica propia/.test(text)) return 'Logística propia';
  }
  return '';
};
const me1Carrier = me1WithoutMlDate ? detectMe1Carrier() : '';
const me1PostalCarrier = me1Carrier === 'OCA' || me1Carrier === 'Andreani';
// Con OCA o Andreani la fecha es tentativa: ninguna fecha del historial es una entrega confirmada.
const historyConfirmedDelivery = me1PostalCarrier ? null : extractHistoryConfirmedDelivery();
"""

LINK_KIND_OLD = "else if (/(seguimiento|tracking|guia|guía|oca|logistica|logística|transport)/.test(around)) kind = 'tracking';"
LINK_KIND_NEW = ("else if (/(seguimiento|tracking|guia|guía|oca|andreani|correo|recorrido|logistica|logística|transport)/.test(around) ||\n"
                 "      /andreani|oca\\.com/.test(url.toLowerCase())) kind = 'tracking';")

FUZZY_ANCHOR = "const wantsTracking = /seguimiento|tracking|codigo de seguimiento|numero de guia|numero de envio|guia/.test(currentMessageText);\n"
FUZZY = r"""// Tolerancia a errores de tipeo: cada palabra se compara con las palabras clave logísticas
// (una letra de diferencia, dos en las largas) y "cuando me legales" se lee como "cuando me
// llega". Las señales se evalúan sobre el mensaje original más esta versión corregida.
const LOGISTICS_KEYWORDS = ['cuando', 'llega', 'llegue', 'llegan', 'llegaria', 'entrega', 'entregan', 'envio',
  'pedido', 'seguimiento', 'tracking', 'fecha', 'demora', 'demorado', 'recibo', 'recibir', 'despacho', 'despacharon',
  'horario', 'franja', 'codigo', 'guia'];
const NOT_KEYWORDS = new Set(['cuanto', 'cuanta', 'cuantos', 'cuantas', 'hecha', 'hecho', 'pedidos']);
const editDistance = (a, b) => {
  const d = Array.from({ length: a.length + 1 }, (_, i) => [i, ...Array(b.length).fill(0)]);
  for (let j = 1; j <= b.length; j++) d[0][j] = j;
  for (let i = 1; i <= a.length; i++) {
    for (let j = 1; j <= b.length; j++) {
      const cost = a[i - 1] === b[j - 1] ? 0 : 1;
      d[i][j] = Math.min(d[i - 1][j] + 1, d[i][j - 1] + 1, d[i - 1][j - 1] + cost);
      if (i > 1 && j > 1 && a[i - 1] === b[j - 2] && a[i - 2] === b[j - 1]) d[i][j] = Math.min(d[i][j], d[i - 2][j - 2] + 1);
    }
  }
  return d[a.length][b.length];
};
const correctedTokens = [];
for (const token of currentMessageText.split(/[^a-z0-9]+/).filter(Boolean)) {
  let corrected = token;
  if (token.length >= 4 && !NOT_KEYWORDS.has(token) && !LOGISTICS_KEYWORDS.includes(token)) {
    const limit = token.length >= 8 ? 2 : 1;
    const match = LOGISTICS_KEYWORDS.find(keyword => Math.abs(keyword.length - token.length) <= limit && editDistance(token, keyword) <= limit);
    if (match) corrected = match;
  }
  // Verbo de llegada mal escrito después de "cuando" ("cuando me legales", "cuando yega").
  if (/^(l{1,2}|y)e(g|j)/.test(token) && correctedTokens.slice(-3).includes('cuando')) corrected = 'llega';
  correctedTokens.push(corrected);
}
const correctedMessageText = correctedTokens.join(' ');
if (correctedMessageText !== currentMessageText.split(/[^a-z0-9]+/).filter(Boolean).join(' ')) {
  currentMessageText = `${currentMessageText}\n${correctedMessageText}`;
}
""" + FUZZY_ANCHOR

MESSAGE_TEXT_OLD = "const currentMessageText = String(burstText || '')\n"
MESSAGE_TEXT_NEW = "let currentMessageText = String(burstText || '')\n"

RULES_OLD = """if (wantsTracking && !trackingAvailable) logisticsHandoffReasons.push('tracking_no_disponible');
if (wantsSpecificDate && !etaAvailable) logisticsHandoffReasons.push('fecha_no_confirmada');
if (wantsReschedule) logisticsHandoffReasons.push('cambio_fecha_franja');
if (wantsStatus && !statusAvailable) logisticsHandoffReasons.push('estado_no_disponible');
if (simulatedIntegrationFailure && !historyHasLogisticsData) logisticsHandoffReasons.push('integracion_envio_fallida');
if (wantsDeliveryTime && !confirmedWindowKnown) logisticsHandoffReasons.push('horario_no_confirmado');
"""
RULES_NEW = r"""// ME1 sin fecha de ML: el seguimiento que informó el representante (OCA o Andreani) o la
// entrega que confirmó (logística propia o sin informar) son las únicas fuentes de fecha.
const me1TrackingLink = postSaleLinks.find(link => link.kind === 'tracking');
const me1TrackingAvailable = Boolean(me1TrackingLink) || Boolean(shipmentTracking) || historyHasTracking;
const me1ConfirmedDelivery = Boolean(historyConfirmedDelivery && historyConfirmedDelivery.isUsable);
const me1DelaySignal = /(demora|demorado|retras|no lo recib|no recibi|no me llego|no llego|todavia no|aun no|tenia que llegar|paso la fecha|vencid)/.test(currentMessageText);
if (me1WithoutMlDate) {
  if (me1PostalCarrier) {
    if ((asksAboutDelivery || wantsTracking) && !me1TrackingAvailable) logisticsHandoffReasons.push('seguimiento_no_informado');
  } else {
    if (wantsTracking && !me1TrackingAvailable) logisticsHandoffReasons.push('seguimiento_no_informado');
    if ((wantsSpecificDate || (asksAboutDelivery && !wantsTracking)) && !me1ConfirmedDelivery) logisticsHandoffReasons.push('fecha_no_confirmada');
    if (wantsDeliveryTime && !confirmedWindowKnown) logisticsHandoffReasons.push('horario_no_confirmado');
  }
  if (me1DelaySignal) logisticsHandoffReasons.push('demora_me1');
} else {
  if (wantsTracking && !trackingAvailable) logisticsHandoffReasons.push('tracking_no_disponible');
  if (wantsSpecificDate && !etaAvailable) logisticsHandoffReasons.push('fecha_no_confirmada');
  if (wantsDeliveryTime && !confirmedWindowKnown) logisticsHandoffReasons.push('horario_no_confirmado');
}
if (wantsReschedule) logisticsHandoffReasons.push('cambio_fecha_franja');
if (wantsStatus && !statusAvailable) logisticsHandoffReasons.push('estado_no_disponible');
if (simulatedIntegrationFailure && !historyHasLogisticsData) logisticsHandoffReasons.push('integracion_envio_fallida');
// Diferencia de dirección planteada por el comprador que ningún representante trató después
// (las respuestas de la IA no la resuelven).
const addressIssuePending = (() => {
  const entries = simulationHistory
    ? simulationHistory.map(item => ({ buyer: item.role === 'buyer', representative: item.role === 'representative', content: item.content }))
    : histMsgs.slice(-20).map(m => ({
        buyer: m.message_type === 0,
        representative: m.message_type === 1 && m.content_attributes?.source !== 'n8n_ai',
        content: m.content
      }));
  let pending = false;
  for (const entry of entries) {
    const text = normalizeHistoryText(entry.content);
    if (!/direccion|domicilio/.test(text)) continue;
    if (entry.buyer && /(no es|equivocad|incorrect|otra|distint|mientras que|cambi|\bmal\b)/.test(text)) pending = true;
    else if (entry.representative) pending = false;
  }
  return pending;
})();
if (addressIssuePending && asksAboutDelivery) logisticsHandoffReasons.push('direccion_pendiente');
"""

ETA_USABLE_OLD = "const etaUsable = etaUtc !== null && !etaExpired;\n"
ETA_USABLE_NEW = "const etaUsable = !me1WithoutMlDate && etaUtc !== null && !etaExpired;\n"

SHIP_CTX_OLD = "| Tracking: ${shipmentTracking || 'N/A'} | Fecha estimada de entrega: ${shipDate}`\n  : '(Sin datos de envío)';\n\n\n// Detalle"
SHIP_CTX_NEW = ("| Tracking: ${shipmentTracking || 'N/A'} | Fecha estimada de entrega: "
                "${me1WithoutMlDate ? 'no aplica en ME1 (la fecha de Mercado Libre no se informa)' : shipDate}`\n"
                "  : '(Sin datos de envío)';\n\n\n// Detalle")

CONTEXT_ANCHOR = "  `MODALIDAD LOGÍSTICA: ${shipModality}`,\n"
CONTEXT = CONTEXT_ANCHOR + r"""  ...(me1WithoutMlDate ? [
    `TRANSPORTISTA ME1: ${me1Carrier || 'no informado por el representante'}`,
    `POLÍTICA ME1: la fecha estimada de Mercado Libre no es una fecha de entrega: no la informes. ` +
      (me1PostalCarrier
        ? `El envío lo entrega ${me1Carrier}: informá el seguimiento que figura en el historial${me1TrackingLink ? ' (' + me1TrackingLink.url + ')' : ''} y aclarale que la fecha de entrega es tentativa, que puede adelantarse o demorarse según el correo y que el estado actualizado se consulta en ese seguimiento. No derives solo por no tener una fecha confirmada.`
        : 'Informá la fecha y la franja de entrega solo si el representante las confirmó en el historial y siguen vigentes (ENTREGA CONFIRMADA EN HISTORIAL).') +
      ' Si falta información necesaria para responder, hay una demora que requiere investigación o un inconveniente pendiente (por ejemplo, una diferencia en la dirección de entrega), respondé exactamente: "Voy a consultar el estado y te aviso a la brevedad."'
  ] : []),
"""

RETURN_ANCHOR = "  eta_available:         shipDate !== 'N/A',\n"
RETURN_NEW = ("  eta_available:         !me1WithoutMlDate && shipDate !== 'N/A',\n"
              "  me1_carrier:           me1Carrier,\n"
              "  me1_without_ml_date:   me1WithoutMlDate,\n"
              "  address_issue_pending: addressIssuePending,\n")

# ── generate_logistics_response ──────────────────────────────────────────────

PROMPT_CARRIER_OLD = "si el vendedor ya informó la empresa logística (por ejemplo OCA o logística propia)"
PROMPT_CARRIER_NEW = "si el vendedor ya informó la empresa logística (por ejemplo OCA, Andreani o logística propia)"
PROMPT_ME1_OLD = "si el HISTORIAL menciona OCA o logística propia, nombralo como transportista"
PROMPT_ME1_NEW = "si el HISTORIAL menciona OCA, Andreani o logística propia, nombralo como transportista y seguí la POLÍTICA ME1 si el contexto la incluye"
PROMPT_HANDOFF_OLD = 'Si no tenés la info exacta, respondé exactamente: "Voy a consultar el estado y te aviso a la brevedad."'
PROMPT_HANDOFF_NEW = (PROMPT_HANDOFF_OLD +
                      ' Usá esa misma respuesta exacta cuando corresponda derivar a atención humana: falta información necesaria,'
                      ' hay una demora que requiere investigación, hay un inconveniente pendiente (por ejemplo, una diferencia en la'
                      ' dirección de entrega) o las INSTRUCCIONES ADICIONALES LOGÍSTICA indican derivar.')

# ── classify_intent / normalize_intent ───────────────────────────────────────

CLASSIFY_OLD = "- cierre: conformidad explícita con la solución recibida, despedida clara después de resolver (ej: muchas gracias quedé conforme, listo todo solucionado)"
CLASSIFY_NEW = (CLASSIFY_OLD +
                ". Nunca es cierre si el cliente sigue esperando algo pendiente (ej: bueno sigo esperando gracias, quedo a la espera,"
                " aguardo novedades): clasificá según lo que espera (logistica si espera el envío)")

INTENT_OLD = "else if (hasDirectLogistics && ['soporte', 'saludo'].includes(modelIntent)) raResolvedIntent = 'logistica';\n"
INTENT_NEW = INTENT_OLD + r"""// Espera pendiente: "sigo esperando, gracias" no es un cierre (conversación 333, 2026-12-29).
const waitingSignal = /(sigo esperando|seguimos esperando|sigo a la espera|quedo a la espera|quedamos a la espera|espero novedad|aguardo|todavia no (me )?lleg|aun no (me )?lleg|sigue sin llegar|no me llego)/.test(current);
if (raResolvedIntent === 'cierre' && waitingSignal) {
  raResolvedIntent = String(ctx.shipment_status || '').toLowerCase() === 'delivered' ? 'saludo' : 'logistica';
}
"""


def patch(wf):
    ctx = node(wf, 'context_assembler')['parameters']
    code = ctx['jsCode']
    code = replace_once(code, MODALITY_ANCHOR, MODALITY, 'modalidad')
    code = replace_once(code, ETA_ANCHOR, ETA, 'estado ETA')
    code = replace_once(code, CONFIRMED_ANCHOR, CONFIRMED, 'entrega confirmada')
    code = replace_once(code, LINK_KIND_OLD, LINK_KIND_NEW, 'tipo de enlace')
    code = replace_once(code, MESSAGE_TEXT_OLD, MESSAGE_TEXT_NEW, 'texto del mensaje')
    code = replace_once(code, FUZZY_ANCHOR, FUZZY, 'tolerancia a errores')
    code = replace_once(code, ETA_USABLE_OLD, ETA_USABLE_NEW, 'ETA utilizable')
    code = replace_once(code, RULES_OLD, RULES_NEW, 'reglas de derivación')
    code = replace_once(code, SHIP_CTX_OLD, SHIP_CTX_NEW, 'contexto de envío')
    code = replace_once(code, CONTEXT_ANCHOR, CONTEXT, 'bloque de contexto')
    code = replace_once(code, RETURN_ANCHOR, RETURN_NEW, 'salida')
    ctx['jsCode'] = code

    gen = node(wf, 'generate_logistics_response')['parameters']
    body = gen['body']
    body = replace_once(body, PROMPT_CARRIER_OLD, PROMPT_CARRIER_NEW, 'prompt transportista')
    body = replace_once(body, PROMPT_ME1_OLD, PROMPT_ME1_NEW, 'prompt ME1')
    body = replace_once(body, PROMPT_HANDOFF_OLD, PROMPT_HANDOFF_NEW, 'prompt derivación')
    gen['body'] = body

    cls = node(wf, 'classify_intent')['parameters']
    cls['body'] = replace_once(cls['body'], CLASSIFY_OLD, CLASSIFY_NEW, 'clasificador')

    intent = node(wf, 'normalize_intent')['parameters']
    intent['jsCode'] = replace_once(intent['jsCode'], INTENT_OLD, INTENT_NEW, 'intención')
    return wf


if __name__ == '__main__':
    source, target = sys.argv[1], sys.argv[2]
    with open(source, encoding='utf-8') as f:
        workflow = json.load(f)
    with open(target, 'w', encoding='utf-8') as f:
        json.dump(patch(workflow), f, ensure_ascii=False, indent=2)
