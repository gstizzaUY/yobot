#!/usr/bin/env python3
"""Interpretación de adjuntos en post-venta + registro en Eventos (2026-12-21).

Uso: postsale_adjuntos.py <workflow.json> <salida.json>

Aplica sobre reply_ai_postsale_main ya parcheado con postsale_rafagas.py.
- process_attachments interpreta (imágenes y PDF, con la misma IA) los archivos que ya bajó download_attachments
  (cuentas bridge y no bridge) o los del simulador, con el tipo real detectado
  por contenido. Crea la nota privada (source n8n_ai_attachment) y un evento por
  adjunto: interpretado o no interpretado (con motivo).
- context_assembler ya no crea la nota; expone attachment_count.
- Intención y ráfaga agrupada indican si hubo adjunto.
- log_attachment_skipped registra el adjunto que no se interpretó porque el bot
  no actuó (atención manual, bot inactivo o control de IA).
URLs y secretos se toman del propio workflow, así sirve para producción y local.
Falla (assert) si algún nodo no tiene el código esperado.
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


def one(pattern, text, label):
    found = re.findall(pattern, text)
    assert len(set(found)) == 1, f'{label}: no se encontró un valor único ({found})'
    return found[0]


PROCESS_ATTACHMENTS = r"""
const msg = $('normalize_message').first().json;
const account = $('get_account_details').first().json;
const body = $('Execute Workflow Trigger').first().json.body || {};
const conv = $('get_or_create_conversation').first().json || {};
const ownMessageId = ($('get_pending_burst').first().json || {}).last_incoming_id || null;
const simulation = body.simulation === true;
const CHATWOOT_BASE = '__CHATWOOT_BASE__';
const CHATWOOT_TOKEN = '__CHATWOOT_TOKEN__';
const EVENTS_URL = '__EVENTS_URL__';
const INTERNAL_SECRET = '__INTERNAL_SECRET__';
const OPENAI_KEY = $env.OPENAI_API_KEY || '';
const VISION_MODEL = $env.OPENAI_VISION_MODEL || 'gpt-4o-mini';
const VISION_TYPES = ['image/jpeg', 'image/png', 'image/gif', 'image/webp'];
const HEIF_BRANDS = ['heic', 'heix', 'hevc', 'hevx', 'heim', 'heis', 'mif1', 'msf1'];
const VISION_PROMPT = 'Describí de forma breve y objetiva lo que se ve en esta imagen, enviada por un comprador en una conversación ' +
  'post-venta de Mercado Libre. Indicá solo lo que se ve: el producto, su estado, daños o faltantes visibles, etiquetas, ' +
  'textos o comprobantes legibles. No supongas problemas que no se vean. Si la imagen no muestra nada relevante, decilo.';
const PDF_PROMPT = 'Resumí brevemente este PDF enviado por un comprador en una conversación post-venta de Mercado Libre: ' +
  'qué tipo de documento es (factura, comprobante de pago, etiqueta de envío, constancia, etc.) y sus datos relevantes ' +
  '(números, montos, fechas, nombres). No inventes datos que no estén en el documento.';
const REFUSAL = /no puedo (ayudar|describir|analizar|procesar)|lo siento, no puedo|i can.?t help|i.?m sorry/i;
const REASONS = {
  download_failed: 'no se pudo descargar el archivo',
  heic: 'formato HEIC (foto de iPhone) no soportado',
  unsupported: 'tipo de archivo no soportado',
  vision_refused: 'la IA no quiso describir el archivo',
  vision_error: 'error de la IA al interpretar la imagen',
  pdf_error: 'error de la IA al leer el PDF',
  no_api_key: 'falta la clave de OpenAI'
};

// Tipo real según los primeros bytes; el declarado por ML/Chatwoot no siempre coincide (HEIC como image/jpeg).
function sniff(buf, declared) {
  const ascii = (a, b) => buf.slice(a, b).toString('latin1');
  if (buf.length >= 3 && buf[0] === 0xff && buf[1] === 0xd8 && buf[2] === 0xff) return 'image/jpeg';
  if (ascii(0, 4) === '\x89PNG') return 'image/png';
  if (ascii(0, 4) === 'GIF8') return 'image/gif';
  if (ascii(0, 4) === 'RIFF' && ascii(8, 12) === 'WEBP') return 'image/webp';
  if (ascii(0, 4) === '%PDF') return 'application/pdf';
  if (ascii(0, 4) === 'OggS') return 'audio/ogg';
  if (ascii(0, 3) === 'ID3') return 'audio/mpeg';
  if (ascii(4, 8) === 'ftyp') {
    const brand = ascii(8, 12).toLowerCase();
    if (HEIF_BRANDS.includes(brand)) return 'image/heic';
    if (brand === 'avif') return 'image/avif';
    if (brand.startsWith('m4a')) return 'audio/mp4';
  }
  return String(declared || 'application/octet-stream').toLowerCase();
}

function kindOf(mime) {
  if (mime.startsWith('image/')) return 'imagen';
  if (mime.includes('pdf')) return 'PDF';
  if (mime.startsWith('audio/')) return 'audio';
  return 'archivo';
}

// 1) Archivos: los que bajó download_attachments (mensaje real) o los del simulador.
const files = [];
const results = [];
if (simulation) {
  const atts = Array.isArray(body.attachments) ? body.attachments : [];
  for (const att of atts) {
    const url = typeof att === 'string' ? att : (att.url || att.id);
    const name = (typeof att === 'object' && (att.filename || att.name)) || decodeURIComponent(String(url || '').split('/').pop().split('?')[0]) || 'adjunto';
    const r = url ? await fetch(url) : { ok: false };
    if (!r.ok) { results.push({ name, mime: '', ok: false, reason: 'download_failed' }); continue; }
    files.push({ name, declared: (typeof att === 'object' && (att.mime_type || att.type)) || '', buf: Buffer.from(await r.arrayBuffer()) });
  }
} else if ($('download_attachments').isExecuted) {
  for (const item of $('download_attachments').all()) {
    const bin = item.binary && item.binary.data;
    if (!bin || !bin.data) { results.push({ name: 'adjunto', mime: '', ok: false, reason: 'download_failed' }); continue; }
    files.push({ name: bin.fileName || 'adjunto', declared: bin.mimeType, buf: Buffer.from(bin.data, 'base64') });
  }
}

// 2) Interpretación de cada archivo.
async function interpret(file) {
  const mime = sniff(file.buf, file.declared);
  const base = { name: file.name, mime, kind: kindOf(mime) };
  if (mime === 'image/heic') return { ...base, ok: false, reason: 'heic' };
  const isPdf = mime === 'application/pdf';
  if (!VISION_TYPES.includes(mime) && !isPdf) return { ...base, ok: false, reason: 'unsupported' };
  if (!OPENAI_KEY) return { ...base, ok: false, reason: 'no_api_key' };
  // Todo va como JSON (base64): los Code nodes de n8n 2.x corren en un task runner y un
  // Buffer en el body de httpRequest llega serializado, por eso no se usa Tika ni multipart.
  const dataUrl = `data:${mime};base64,${file.buf.toString('base64')}`;
  const part = isPdf
    ? { type: 'file', file: { filename: file.name.toLowerCase().endsWith('.pdf') ? file.name : `${file.name}.pdf`, file_data: dataUrl } }
    : { type: 'image_url', image_url: { url: dataUrl } };
  const r = await fetch('https://api.openai.com/v1/chat/completions', {
    method: 'POST',
    headers: { 'Content-Type': 'application/json', Authorization: `Bearer ${OPENAI_KEY}` },
    body: JSON.stringify({
      model: VISION_MODEL,
      max_tokens: isPdf ? 400 : 250,
      messages: [{ role: 'user', content: [{ type: 'text', text: isPdf ? PDF_PROMPT : VISION_PROMPT }, part] }]
    })
  });
  const failure = isPdf ? 'pdf_error' : 'vision_error';
  if (!r.ok) return { ...base, ok: false, reason: failure, detail: `HTTP ${r.status}` };
  const j = await r.json();
  const choice = (j.choices && j.choices[0] && j.choices[0].message) || {};
  const text = String(choice.content || '').trim();
  if (choice.refusal || !text || REFUSAL.test(text)) return { ...base, ok: false, reason: 'vision_refused', detail: String(choice.refusal || text).slice(0, 200) };
  return { ...base, ok: true, text, model: VISION_MODEL };
}
for (const file of files) {
  try { results.push(await interpret(file)); }
  catch (e) { results.push({ name: file.name, mime: file.declared || '', kind: kindOf(String(file.declared || '')), ok: false, reason: 'vision_error', detail: String(e.message || e).slice(0, 200) }); }
}

// 3) Contexto para la IA: también los no interpretados, así la respuesta sabe que hubo un adjunto.
const label = (res) => (res.kind || 'archivo').replace(/^./, (c) => c.toUpperCase());
const contextLines = results.map((res) => res.ok
  ? `${label(res)}: ${res.text}`
  : `El comprador envió ${{ imagen: 'una imagen', audio: 'un audio', PDF: 'un PDF' }[res.kind] || 'un archivo'} que no se pudo interpretar (${REASONS[res.reason] || res.reason}).`);

// 4) Nota privada para los agentes y eventos para el panel.
if (results.length && conv.id) {
  const noteLines = results.map((res) => res.ok
    ? `• ${label(res)} (${res.name}): ${res.text}`
    : `⚠️ ${label(res)} (${res.name}): no se interpretó — ${REASONS[res.reason] || res.reason}. Revisalo manualmente.`);
  try {
    await __ra_helpers.httpRequest({
      method: 'POST',
      url: `${CHATWOOT_BASE}/api/v1/accounts/${account.chatwoot_account_id}/conversations/${conv.id}/messages`,
      headers: { 'Content-Type': 'application/json', api_access_token: CHATWOOT_TOKEN },
      body: JSON.stringify({
        content: `📎 Interpretación del adjunto (IA):\n${noteLines.join('\n')}`,
        message_type: 'outgoing',
        private: true,
        content_attributes: { source: 'n8n_ai_attachment' }
      }),
      json: false,
      timeout: 15000
    });
  } catch (e) { /* la nota es informativa: no frena la respuesta */ }

  const msgId = msg.id || Date.now();
  const events = results.map((res, i) => ({
    category: res.ok ? 'bot' : 'error',
    kind: res.ok ? 'attachment_interpreted' : 'attachment_not_interpreted',
    summary: res.ok
      ? `Adjunto interpretado por IA: ${res.kind} (${res.name})`
      : `Adjunto no interpretado: ${REASONS[res.reason] || res.reason} (${res.name})`,
    payload: {
      file_name: res.name,
      mime_type: res.mime,
      attachment_kind: res.kind,
      reason: res.ok ? undefined : res.reason,
      detail: res.detail,
      model: res.model,
      interpretation: res.ok ? String(res.text).slice(0, 500) : undefined,
      chatwoot_message_id: ownMessageId,
      simulation: simulation || undefined
    },
    dedupe_key: `n8n-attachment-${conv.id}-${msgId}-${i}`
  }));
  try {
    await __ra_helpers.httpRequest({
      method: 'POST',
      url: EVENTS_URL,
      headers: { 'Content-Type': 'application/json', 'x-internal-secret': INTERNAL_SECRET },
      body: JSON.stringify({ account_id: account.chatwoot_account_id, conversation_id: conv.id, source: 'n8n', group_key: `n8n:${conv.id}:${msgId}`, events }),
      json: false,
      timeout: 15000
    });
  } catch (e) { /* el registro no frena la respuesta */ }
}

return { ...$input.first().json, attachment_context: contextLines.join('\n'), attachment_count: results.length };
"""

LOG_ATTACHMENT_SKIPPED = r"""
// Adjunto que no se interpreta porque el bot no actúa: deja constancia en Eventos.
const msg = $('normalize_message').first().json;
const body = $('Execute Workflow Trigger').first().json.body || {};
const count = body.simulation === true
  ? (Array.isArray(body.attachments) ? body.attachments.length : 0)
  : (msg.has_attachments ? (msg.attachments || []).length || 1 : 0);
if (!count) return $input.all();

const account = $('get_account_details').first().json;
const conv = $('get_or_create_conversation').first().json || {};
let reason = 'manual';
if ($('should_ai_respond?').isExecuted) reason = 'ai_gate';
else if ($('bot_active_pv?').isExecuted) reason = 'bot_inactive';
const texts = {
  manual: 'la conversación está en atención manual',
  bot_inactive: 'el bot está inactivo en esta conversación',
  ai_gate: 'el control de IA no permitió responder'
};
const msgId = msg.id || Date.now();
try {
  await this.helpers.httpRequest({
    method: 'POST',
    url: '__EVENTS_URL__',
    headers: { 'Content-Type': 'application/json', 'x-internal-secret': '__INTERNAL_SECRET__' },
    body: JSON.stringify({
      account_id: account.chatwoot_account_id,
      conversation_id: conv.id,
      source: 'n8n',
      group_key: `n8n:${conv.id}:${msgId}`,
      events: [{
        category: 'decision',
        kind: 'attachment_skipped',
        summary: `Adjunto sin interpretar: ${texts[reason]}`,
        payload: { reason, attachment_count: count },
        dedupe_key: `n8n-attachment-skipped-${conv.id}-${msgId}`
      }]
    }),
    json: false,
    timeout: 15000
  });
} catch (e) { /* el registro no frena el flujo */ }
return $input.all();
"""


def patch(wf):
    ctx_node = node(wf, 'context_assembler')
    ctx = ctx_node['parameters']['jsCode']
    chatwoot_base = one(r"`(https?://[^`$]+)/api/v1/accounts/\$\{account\.chatwoot_account_id\}/conversations/\$\{convDetails\.id\}/messages`", ctx, 'base Chatwoot')
    chatwoot_token = one(r"api_access_token: '([^']+)'", ctx, 'token Chatwoot')
    intent_code = node(wf, 'normalize_intent')['parameters']['jsCode']
    events_url = one(r"url: '([^']+/api/internal/conversation-events)'", intent_code, 'URL de eventos')
    secret = one(r"'x-internal-secret': '([^']+)'", intent_code, 'secreto interno')

    def fill(code):
        return (code.replace('__CHATWOOT_BASE__', chatwoot_base).replace('__CHATWOOT_TOKEN__', chatwoot_token)
                .replace('__EVENTS_URL__', events_url).replace('__INTERNAL_SECRET__', secret))

    # 1) process_attachments: conserva el helper fetch y reemplaza la lógica.
    pa = node(wf, 'process_attachments')
    code = pa['parameters']['jsCode']
    start = code.index("const msg = $('normalize_message').first().json;")
    assert '__ra_helpers' in code[:start], 'process_attachments sin helper fetch'
    pa['parameters']['jsCode'] = code[:start].rstrip() + '\n\n' + fill(PROCESS_ATTACHMENTS).strip() + '\n'

    # 2) context_assembler: la nota ya la crea process_attachments.
    start = ctx.index('// Registro de la interpretaci')
    end = ctx.index('// Bloque de contexto')
    block = ctx[start:end]
    assert 'api_access_token' in block and block.count('await fetch(') == 1, 'bloque de nota inesperado'
    ctx = ctx[:start] + (
        "const attachmentInfo = getSafe('process_attachments');\n"
        "const attachmentCtx = attachmentInfo.attachment_context || '';\n"
        "const attachmentCount = Math.max(Number(attachmentInfo.attachment_count || 0), Number(burst.pending_with_attachments || 0));\n\n"
    ) + ctx[end:]
    ctx = replace_once(ctx, "  attachment_context:    attachmentCtx,\n",
                       "  attachment_context:    attachmentCtx,\n  attachment_count:      attachmentCount,\n", 'context_assembler return')
    ctx_node['parameters']['jsCode'] = ctx

    # 3) Intención: indica si hubo adjunto.
    ni = node(wf, 'normalize_intent')
    code = replace_once(ni['parameters']['jsCode'],
                        "(Number(ctx.burst_count || 1) > 1 ? ' · agrupó ' + ctx.burst_count + ' mensajes' : ''),",
                        "(Number(ctx.burst_count || 1) > 1 ? ' · agrupó ' + ctx.burst_count + ' mensajes' : '') +\n"
                        "          (Number(ctx.attachment_count || 0) > 0 ? ' · con adjunto' : ''),",
                        'normalize_intent summary')
    code = replace_once(code, "burst_count: Number(ctx.burst_count || 1) },",
                        "burst_count: Number(ctx.burst_count || 1), attachment_count: Number(ctx.attachment_count || 0) },",
                        'normalize_intent payload')
    ni['parameters']['jsCode'] = code

    # 4) Ráfaga agrupada: indica si el mensaje agrupado traía adjunto.
    hc = node(wf, 'handle_ai_cancel')
    code = replace_once(hc['parameters']['jsCode'],
                        "summary: 'Respuesta agrupada: el comprador siguió escribiendo; se responde junto con su último mensaje',\n"
                        "          payload: { reason: check.reason },",
                        "summary: 'Respuesta agrupada: el comprador siguió escribiendo; se responde junto con su último mensaje' +\n"
                        "            ($('normalize_message').first().json.has_attachments ? ' · este mensaje traía un adjunto' : ''),\n"
                        "          payload: { reason: check.reason, has_attachments: $('normalize_message').first().json.has_attachments === true },",
                        'handle_ai_cancel burst_grouped')
    hc['parameters']['jsCode'] = code

    # 5) Adjunto sin interpretar porque el bot no actúa.
    assert not any(n['name'] == 'log_attachment_skipped' for n in wf['nodes']), 'ya existe log_attachment_skipped'
    pos = node(wf, 'set_manual_label')['position']
    wf['nodes'].append({
        'parameters': {'jsCode': fill(LOG_ATTACHMENT_SKIPPED).strip() + '\n'},
        'id': str(uuid.uuid4()),
        'name': 'log_attachment_skipped',
        'type': 'n8n-nodes-base.code',
        'typeVersion': 2,
        'position': [pos[0] + 260, pos[1]],
        'onError': 'continueRegularOutput'
    })
    conns = wf['connections']
    target = [{'node': 'log_attachment_skipped', 'type': 'main', 'index': 0}]
    manual = conns.setdefault('set_manual_label', {}).setdefault('main', [[]])
    assert manual == [[]] or manual == [], 'set_manual_label ya tiene salida'
    conns['set_manual_label']['main'] = [target]
    gate = conns['should_ai_respond?']['main']
    assert len(gate) == 2 and gate[1] == [], 'should_ai_respond? salida false ocupada'
    gate[1] = list(target)
    return wf


if __name__ == '__main__':
    wf = json.load(open(sys.argv[1]))
    json.dump(patch(wf), open(sys.argv[2], 'w'), ensure_ascii=False, indent=2)
    print('ok')
