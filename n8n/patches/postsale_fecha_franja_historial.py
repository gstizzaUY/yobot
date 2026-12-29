#!/usr/bin/env python3
"""Fecha y franja confirmadas por el representante en el historial (2026-12-29).

Uso: postsale_fecha_franja_historial.py <workflow.json> <salida.json>

Aplica sobre reply_ai_postsale_main (nodo context_assembler). Caso de origen: pruebas de
regresión ME1 de la cuenta 9 con logística propia. Con "La fecha de entrega confirmada es el
30/12/2026. La franja horaria confirmada es de 08:00 a 13:00 hs." la IA derivaba por
horario_no_confirmado: la franja solo se buscaba en la misma oración que la fecha y exigía
"hs" al final. Tampoco reconocía "entre las 8 y las 13" ni fechas como "miércoles 30 de
diciembre". Ahora:
- la fecha sale de una oración que habla de la entrega: dd/mm[/aa], aaaa-mm-dd o
  "[día] dd de <mes> [de aaaa]"; sin año, toma el del mensaje (o el siguiente si la fecha
  quedó más de dos meses antes del mensaje, como un 2/1 escrito en diciembre);
- la franja se busca en todo el mensaje (primero en la oración de la fecha): "de 8 a 13 hs",
  "entre las 8 y las 13 horas", "08:00 a 13:00", "8-13 hs". Sin "hs"/"horas" se acepta solo
  con formato hh:mm o con "las", para no tomar plazos como "de 3 a 7 días".
Falla (assert) si el nodo no tiene el código esperado.
"""
import json
import sys

START = 'const extractHistoryConfirmedDelivery = () => {'
END = '// Transportista ME1 que informó el representante'

NEW = r"""const DELIVERY_MONTHS = { enero: 1, febrero: 2, marzo: 3, abril: 4, mayo: 5, junio: 6, julio: 7, agosto: 8,
  septiembre: 9, setiembre: 9, octubre: 10, noviembre: 11, diciembre: 12 };
const DELIVERY_DATE_REGEX = new RegExp('\\b(\\d{4})-(\\d{2})-(\\d{2})\\b|\\b(\\d{1,2})\\/(\\d{1,2})(?:\\/(\\d{2,4}))?\\b|' +
  '\\b(\\d{1,2})\\s+de\\s+(' + Object.keys(DELIVERY_MONTHS).join('|') + ')(?:\\s+(?:de\\s+|del\\s+)?(\\d{4}))?\\b');
// Franja: "de 8 a 13 hs", "entre las 8 y las 13 horas", "08:00 a 13:00", "8-13 hs".
const DELIVERY_WINDOW_REGEX = /\b(?:(de|entre)\s+)?(las\s+)?(\d{1,2})(?:[:.](\d{2}))?\s*(?:hs?\.?|horas?)?\s*(?:a|y|-|hasta)\s*(las\s+)?(\d{1,2})(?:[:.](\d{2}))?\s*(hs?\b\.?|horas?\b)?/g;
const findDeliveryWindow = (text) => {
  for (const match of text.matchAll(DELIVERY_WINDOW_REGEX)) {
    const [, , las1, h1, m1, las2, h2, m2, suffix] = match;
    if (!(suffix || (m1 && m2) || las1 || las2)) continue;
    const start = Number(h1) * 60 + Number(m1 || 0);
    const end = Number(h2) * 60 + Number(m2 || 0);
    if (Number(h1) > 23 || Number(h2) > 24 || start >= end) continue;
    const fmt = (h, m) => `${h}${m ? ':' + m : ''}`;
    return `${fmt(h1, m1)} a ${fmt(h2, m2)} hs`;
  }
  return '';
};
const extractHistoryConfirmedDelivery = () => {
  for (let i = historyEntries.length - 1; i >= 0; i--) {
    const entry = historyEntries[i];
    if (!entry.isSeller || !entry.content) continue;
    const text = normalizeHistoryText(entry.content);
    const sentences = text.split(/\n+|[.!?]+\s+/).filter(Boolean);
    for (let j = sentences.length - 1; j >= 0; j--) {
      const sentence = sentences[j];
      if (!/(fecha de entrega|entrega|llega|llegar|entregan|programad)/.test(sentence)) continue;
      const dateMatch = sentence.match(DELIVERY_DATE_REGEX);
      if (!dateMatch) continue;
      const entryDate = entry.createdAt
        ? new Date(typeof entry.createdAt === 'number' ? entry.createdAt * 1000 : entry.createdAt)
        : null;
      const entryUtc = entryDate && !isNaN(entryDate)
        ? Date.UTC(entryDate.getFullYear(), entryDate.getMonth(), entryDate.getDate())
        : todayUtc;
      let year;
      let month;
      let day;
      if (dateMatch[1]) {
        [year, month, day] = [Number(dateMatch[1]), Number(dateMatch[2]), Number(dateMatch[3])];
      } else if (dateMatch[4]) {
        [day, month, year] = [Number(dateMatch[4]), Number(dateMatch[5]), Number(dateMatch[6] || 0)];
      } else {
        [day, month, year] = [Number(dateMatch[7]), DELIVERY_MONTHS[dateMatch[8]], Number(dateMatch[9] || 0)];
      }
      if (year && year < 100) year += 2000;
      if (!year) {
        year = new Date(entryUtc).getUTCFullYear();
        if (Date.UTC(year, month - 1, day) < entryUtc - 60 * 86400000) year += 1;
      }
      if (month < 1 || month > 12 || day < 1 || day > 31) continue;
      const dateIso = `${year}-${String(month).padStart(2, '0')}-${String(day).padStart(2, '0')}`;
      const dateUtc = parseDateOnly(dateIso);
      if (dateUtc === null) continue;
      const windowText = findDeliveryWindow(sentence) ||
        (/(horario|franja|hs\b|horas?\b|entre las|de las)/.test(text) ? findDeliveryWindow(text) : '');
      const displayDate = `${String(day).padStart(2, '0')}/${String(month).padStart(2, '0')}`;
      return {
        dateIso,
        display: windowText ? `${displayDate} de ${windowText}` : displayDate,
        relative: relativeDateLabel(dateUtc),
        isUsable: dateUtc >= todayUtc
      };
    }
  }
  return null;
};
"""


def patch(wf):
    node = next((n for n in wf['nodes'] if n['name'] == 'context_assembler'), None)
    assert node, 'nodo no encontrado: context_assembler'
    code = node['parameters']['jsCode']
    assert code.count(START) == 1 and code.count(END) == 1, 'context_assembler: no se encontró la función esperada'
    a = code.index(START)
    b = code.index(END)
    assert a < b, 'context_assembler: orden inesperado'
    node['parameters']['jsCode'] = code[:a] + NEW + code[b:]
    return wf


if __name__ == '__main__':
    source, target = sys.argv[1], sys.argv[2]
    with open(source, encoding='utf-8') as f:
        workflow = json.load(f)
    with open(target, 'w', encoding='utf-8') as f:
        json.dump(patch(workflow), f, ensure_ascii=False, indent=2)
