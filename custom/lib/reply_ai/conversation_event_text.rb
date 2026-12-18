module ReplyAi
  module ConversationEventText
    CATEGORIES = ReplyAiConversationEvent::CATEGORIES
    SOURCES = ReplyAiConversationEvent::SOURCES

    STATUS_LABELS = {
      'open' => 'Abierta',
      'resolved' => 'Resuelta',
      'pending' => 'Pendiente',
      'snoozed' => 'Pospuesta'
    }.freeze

    PRIORITY_LABELS = {
      'low' => 'Baja',
      'medium' => 'Media',
      'high' => 'Alta',
      'urgent' => 'Urgente'
    }.freeze

    BOT_STATE_LABELS = {
      'activa' => 'Activa',
      'cerrada' => 'Cerrada',
      'needs_human' => 'Requiere humano',
      'bloqueada' => 'Bloqueada'
    }.freeze

    SENTIMENT_LABELS = {
      'POSITIVO' => 'Positivo',
      'NEUTRAL' => 'Neutral',
      'INSATISFECHO' => 'Insatisfecho',
      'ENOJADO' => 'Enojado'
    }.freeze

    VARIABLE_LABELS = {
      'pack_id' => 'pack id',
      'ml_order_id' => 'orden ML',
      'order_id' => 'id de orden',
      'orders_ids' => 'ids de órdenes',
      'ml_item_id' => 'producto ML',
      'ml_question_id' => 'pregunta ML',
      'ml_buyer_id' => 'comprador ML',
      'user_id' => 'id del comprador',
      'buyer_id' => 'id del comprador',
      'buyer_first_name' => 'nombre del comprador',
      'buyer_last_name' => 'apellido del comprador',
      'buyer_nickname' => 'nickname del comprador',
      'type' => 'tipo de conversación',
      'order_status' => 'estado de la orden',
      'order_currency' => 'moneda de la orden',
      'currency_id' => 'moneda',
      'shipping_mode' => 'modalidad de envío',
      'shipping_status' => 'estado del envío',
      'shipping_id' => 'id de envío',
      'site_id' => 'sitio de Mercado Libre',
      'items' => 'productos',
      'products' => 'productos',
      'meli_products' => 'productos de Mercado Libre',
      'estado_conversacion' => 'estado del bot',
      'handoff_reason' => 'motivo de derivación',
      'last_sentiment' => 'último sentimiento',
      'consecutive_enojado' => 'enojado consecutivo',
      'repeat_count' => 'mensajes repetidos',
      'close_response_count' => 'respuestas de cierre',
      'blocked_substatus' => 'bloqueo de mensajería',
      'item_title' => 'título del producto',
      'total_amount' => 'monto total',
      'quantity' => 'cantidad',
      'message_sent' => 'mensaje inicial enviado',
      'intent' => 'intención',
      'question_id' => 'id de pregunta',
      'shipping_type' => 'tipo de envío',
      'resolved_greeting' => 'saludo de la IA',
      'resolved_shipping' => 'mensaje de envío de la IA',
      'eta_status' => 'estado de la fecha estimada',
      'logistics_handoff_required' => 'derivación logística requerida',
      'logistics_handoff_reason' => 'motivo de derivación logística',
      'buyer_name' => 'nombre del comprador',
      'order_created_at' => 'fecha de la orden',
      'conversation_language' => 'idioma de la conversación'
    }.freeze

    LABEL_SUMMARIES = {
      'atencion-humana' => {
        'added' => 'Atención humana activada: la IA deja de responder',
        'removed' => 'Atención humana liberada: la IA puede volver a responder'
      },
      'atencion-prioritaria' => {
        'added' => 'Conversación marcada como prioritaria',
        'removed' => 'Conversación desmarcada como prioritaria'
      },
      'bot-procesando' => {
        'added' => 'La IA tomó el control de la conversación',
        'removed' => 'La IA dejó de procesar la conversación'
      },
      'mensajeria-bloqueada' => {
        'added' => 'Mensajería bloqueada por Mercado Libre',
        'removed' => 'Mensajería desbloqueada'
      },
      'esperando_respuesta_manual' => {
        'added' => 'Esperando respuesta manual de un agente',
        'removed' => 'Ya no espera respuesta manual'
      },
      'esperando_tiempo_retraso_programado' => {
        'added' => 'Esperando el tiempo de retraso programado',
        'removed' => 'Fin de la espera programada'
      },
      'procesando_con_ia' => {
        'added' => 'Procesando la consulta con IA',
        'removed' => 'Fin del procesamiento con IA'
      },
      'respondida_con_ia' => {
        'added' => 'Consulta respondida con IA',
        'removed' => 'Etiqueta “respondida con IA” quitada'
      },
      'respondida_manualmente' => {
        'added' => 'Consulta respondida manualmente',
        'removed' => 'Etiqueta “respondida manualmente” quitada'
      },
      'reclamo-abierto' => {
        'added' => 'Reclamo de Mercado Libre abierto',
        'removed' => 'Etiqueta “reclamo abierto” quitada'
      },
      'reclamo-mediacion' => {
        'added' => 'Reclamo en mediación',
        'removed' => 'Reclamo fuera de mediación'
      },
      'reclamo-cerrado' => {
        'added' => 'Reclamo de Mercado Libre cerrado',
        'removed' => 'Etiqueta “reclamo cerrado” quitada'
      },
      'reclamo-pendiente-accion' => {
        'added' => 'Reclamo pendiente de acción',
        'removed' => 'Reclamo sin acción pendiente'
      },
      'reclamo-derivado' => {
        'added' => 'Reclamo derivado a un operador',
        'removed' => 'Reclamo no derivado'
      }
    }.freeze

    GATE_REASONS = {
      'conversation_resolved' => 'La conversación está resuelta: la IA no responde',
      'assigned_to_human' => 'Asignada a un agente humano: la IA no responde',
      'human_handover_label' => 'Atención humana activa (etiqueta): la IA no responde',
      'postsale_ia_disabled' => 'La IA de post-venta está deshabilitada en la cuenta',
      'globally_disabled' => 'La IA está deshabilitada en la cuenta'
    }.freeze

    HANDOFF_REASONS = {
      'cliente_solicita_humano' => 'El cliente pidió hablar con un humano',
      'enojado_2_turnos' => 'Cliente enojado en dos turnos consecutivos',
      'loop_3_mensajes' => 'Tres mensajes repetidos (posible loop)',
      'mencion_legal' => 'Mención legal / abogado / defensa del consumidor',
      'fallback_logistica' => 'La IA no pudo resolver una consulta logística',
      'fallback_soporte' => 'La IA no pudo resolver una consulta de soporte',
      'facturacion' => 'Consulta de facturación derivada a un humano',
      'close_limit' => 'Límite de respuestas de cierre alcanzado'
    }.freeze

    NOISY_ADDITIONAL_ATTRIBUTE_KEYS = %w[referer browser_language].freeze

    module_function

    def status_label(status)
      STATUS_LABELS.fetch(status.to_s, status.to_s.humanize)
    end

    def priority_label(priority)
      return 'Sin prioridad' if priority.blank?

      PRIORITY_LABELS.fetch(priority.to_s, priority.to_s.humanize)
    end

    def bot_state_label(state)
      BOT_STATE_LABELS.fetch(state.to_s, state.to_s.humanize)
    end

    def sentiment_label(sentiment)
      return 'Sin dato' if sentiment.blank?

      SENTIMENT_LABELS.fetch(sentiment.to_s.upcase, sentiment.to_s.humanize)
    end

    def variable_label(key)
      key = key.to_s
      VARIABLE_LABELS[key].presence || key.tr('_', ' ')
    end

    def handoff_reason_label(reason)
      return nil if reason.blank?

      HANDOFF_REASONS[reason.to_s].presence || reason.to_s.tr('_', ' ').capitalize
    end

    def gate_reason_label(reason)
      GATE_REASONS.fetch(reason.to_s, reason.to_s.tr('_', ' ').capitalize)
    end

    def format_value(value)
      case value
      when nil
        'vacío'
      when String
        text = value.length > 120 ? "#{value[0, 117]}..." : value
        text.include?("\n") ? text.gsub("\n", ' ') : "“#{text}”"
      when Numeric, TrueClass, FalseClass
        value.to_s
      when Array, Hash
        json = value.to_json
        json.length > 140 ? "#{json[0, 137]}..." : json
      else
        "“#{value}”"
      end
    rescue StandardError
      value.to_s
    end

    def label_summary(label, change)
      label = label.to_s
      change = change.to_s
      special = LABEL_SUMMARIES.dig(label, change)
      return special if special.present?

      change == 'added' ? "Etiqueta agregada: “#{label}”" : "Etiqueta quitada: “#{label}”"
    end

    def empty_value?(value)
      value.nil? || value == '' || value == [] || value == {}
    end

    def variable_summary(key, before, after)
      name = variable_label(key)
      if empty_value?(after) && !empty_value?(before)
        "Variable “#{name}” limpiada (antes #{format_value(before)})"
      elsif empty_value?(before) && !empty_value?(after)
        "Variable “#{name}” actualizada: #{format_value(after)}"
      elsif empty_value?(before) && empty_value?(after)
        "Variable “#{name}” sin cambios"
      else
        "Variable “#{name}” actualizada: #{format_value(after)} (antes #{format_value(before)})"
      end
    end

    def conversation_attribute_summary(key, before, after)
      variable_summary(key, before, after)
    end

    def noisy_additional_attribute?(key)
      NOISY_ADDITIONAL_ATTRIBUTE_KEYS.include?(key.to_s)
    end

    def actor_from_current
      return [nil, 'system'] unless defined?(Current)

      if (user = Current.user) && user.respond_to?(:name) && user.name.present?
        return [user.name, 'agent']
      end

      if (executed = Current.executed_by)
        return [executed_by_name(executed), 'system']
      end

      if (contact = Current.contact) && contact.respond_to?(:name) && contact.name.present?
        return [contact.name, 'contact']
      end

      [nil, 'system']
    rescue StandardError
      [nil, 'system']
    end

    def executed_by_name(executed)
      case executed.class.name
      when 'AutomationRule'
        name = executed.try(:name).presence
        name ? "Automatización: #{name}" : 'Automatización'
      when 'Inbox'
        name = executed.try(:name).presence
        name ? "Asignación automática: #{name}" : 'Asignación automática'
      when 'AssignmentPolicy'
        name = executed.try(:name).presence
        name ? "Política de asignación: #{name}" : 'Política de asignación'
      when 'Contact'
        executed.try(:name).presence || 'Contacto'
      else
        executed.try(:name).presence || executed.class.name.demodulize
      end
    end
  end
end
