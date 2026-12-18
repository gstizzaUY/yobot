module ReplyAi
  # Arma el payload JSON que consume la Dashboard App "Eventos": combina eventos
  # estructurados, mensajes de la conversación y timeline de reclamos.
  class ConversationLogPanel
    DEFAULT_LIMIT = 250
    MAX_LIMIT = 400
    MESSAGE_CONTENT_LIMIT = 6000

    def initialize(account:, conversation:, before: nil, limit: nil)
      @account = account
      @conversation = conversation
      @before_raw = before
      @limit = normalize_limit(limit)
    end

    def payload
      items = build_items
      {
        conversation: conversation_summary,
        items: items,
        has_more: @has_more || false,
        oldest_cursor: @oldest_cursor,
        generated_at: Time.current.utc.iso8601(6)
      }
    end

    private

    def normalize_limit(value)
      number = value.to_i
      return DEFAULT_LIMIT if number <= 0

      number.clamp(20, MAX_LIMIT)
    end

    def before_time
      return @before_time if defined?(@before_time)

      @before_time = parse_time(@before_raw)
    end

    def parse_time(value)
      return nil if value.blank?
      return value if value.is_a?(Time) || value.is_a?(DateTime) || value.is_a?(ActiveSupport::TimeWithZone)

      Time.zone.parse(value.to_s)
    rescue StandardError
      nil
    end

    def iso(time)
      return nil unless time

      time.to_time.utc.iso8601(6)
    end

    def build_items
      events = fetch_events
      messages = fetch_messages
      claims = fetch_claim_items
      combined = events + messages + claims
      combined.sort_by! { |item| [item[:ts].to_s, item_rank(item), item[:key].to_s] }
      @has_more = combined.size > @limit
      selected = @has_more ? combined.last(@limit) : combined
      @oldest_cursor = selected.first&.fetch(:ts, nil)
      selected
    end

    def item_rank(item)
      case item[:type]
      when 'message' then 0
      when 'claim_event' then 1
      else 2
      end
    end

    def fetch_events
      scope = ReplyAiConversationEvent
              .where(account_id: @account.id, conversation_id: @conversation.id)
              .visible_in_panel
      scope = scope.where('occurred_at <= ?', before_time) if before_time
      scope.order(occurred_at: :desc, id: :desc).limit(@limit + 1).map { |event| serialize_event(event) }
    end

    def fetch_messages
      scope = @conversation.messages.where.not(message_type: :activity).includes(:sender, :attachments)
      scope = scope.where('created_at <= ?', before_time) if before_time
      scope.reorder(created_at: :desc, id: :desc).limit(@limit + 1).map { |message| serialize_message(message) }
    end

    def serialize_event(event)
      {
        type: 'event',
        key: "e-#{event.id}",
        id: event.id,
        ts: iso(event.occurred_at),
        category: event.category,
        kind: event.kind,
        source: event.source,
        actor_name: event.actor_name,
        actor_type: event.actor_type,
        group_key: event.group_key,
        summary: event.summary,
        payload: event.payload || {}
      }
    end

    def serialize_message(message)
      content_attributes = message.content_attributes || {}
      role = message_role(message, content_attributes)
      content = message.content.to_s
      truncated = content.length > MESSAGE_CONTENT_LIMIT
      content = "#{content[0, MESSAGE_CONTENT_LIMIT]}…" if truncated
      attachments = message.attachments.map(&:file_type)

      {
        type: 'message',
        key: "m-#{message.id}",
        id: message.id,
        ts: iso(message.created_at),
        role: role,
        author_name: message_author(message, role),
        content: content,
        content_truncated: truncated,
        private: message.private?,
        status: message.status,
        attachments_count: attachments.size,
        attachments: attachments,
        metadata: message_metadata(role, content_attributes),
        raw_metadata: raw_message_metadata(content_attributes)
      }
    end

    def message_role(message, content_attributes)
      return 'internal_note' if message.private?
      return 'buyer' if message.message_type == 'incoming'
      return 'template' if message.message_type == 'template'

      source = content_attributes['source'].to_s
      return 'ai' if source == 'n8n_ai'
      return 'external_app' if message.sender_type.to_s == 'AgentBot' || source == 'ml_sync'

      'agent'
    end

    def message_author(message, role)
      case role
      when 'buyer'
        @conversation.contact&.name.presence || 'Comprador'
      when 'ai'
        'IA Reply-AI'
      when 'external_app'
        message.sender&.name.presence || 'App externa'
      when 'internal_note'
        message.sender&.name.presence || 'Sistema'
      when 'agent'
        message.sender&.name.presence || 'Agente'
      else
        message.sender&.name.presence || 'Sistema'
      end
    rescue StandardError
      'Sistema'
    end

    def message_metadata(role, content_attributes)
      pairs = []
      if role == 'external_app'
        source = content_attributes['source'].presence
        pairs << { label: 'Origen', value: external_source_label(source) } if source
        return pairs
      end

      return pairs unless %w[ai internal_note].include?(role) || content_attributes.present?

      intent = content_attributes['n8n_intent'].presence
      pairs << { label: 'Intención', value: intent.to_s } if intent

      if truthy?(content_attributes['n8n_standard_response_applied'])
        name = content_attributes['n8n_standard_response_name'].presence
        pairs << { label: 'Respuesta estándar', value: name ? name.to_s : 'Aplicada' }
      end

      pairs << { label: 'Logística', value: content_attributes['n8n_shipping_modality'].to_s } if content_attributes['n8n_shipping_modality'].present?
      pairs << { label: 'ETA', value: content_attributes['n8n_eta_status'].to_s } if content_attributes['n8n_eta_status'].present?

      if truthy?(content_attributes['n8n_logistics_handoff_required'])
        reason = content_attributes['n8n_logistics_handoff_reason'].presence
        pairs << { label: 'Handoff', value: reason ? reason.to_s : 'Requerido' }
      end

      if content_attributes['n8n_integration_error'].present?
        pairs << { label: 'Error de integración', value: content_attributes['n8n_integration_error'].to_s.truncate(120) }
      end

      pairs.map { |pair| { label: pair[:label], value: pair[:value].to_s.truncate(160) } }
    end

    def external_source_label(source)
      source = source.to_s
      return 'Sincronización de Mercado Libre (ml_sync)' if source == 'ml_sync'

      source
    end

    def raw_message_metadata(content_attributes)
      allowed_prefixes = %w[n8n_]
      allowed_keys = %w[source ml_message_id automation_rule_id]
      raw = (content_attributes || {}).select do |key, value|
        value.present? && (allowed_keys.include?(key.to_s) || allowed_prefixes.any? { |prefix| key.to_s.start_with?(prefix) })
      end
      raw.transform_values { |value| value.is_a?(String) ? value.truncate(500) : value }
    end

    def truthy?(value)
      value == true || value.to_s == 'true'
    end

    def fetch_claim_items
      claim = claim_record
      return [] unless claim

      entries = claim.timeline.is_a?(Array) ? claim.timeline : []
      entries.each_with_index.filter_map do |entry, index|
        at = parse_time(entry['at'] || entry[:at])
        next unless at
        next if before_time && at > before_time

        evento = entry['evento'] || entry[:evento] || 'Evento del reclamo'
        {
          type: 'claim_event',
          key: "c-#{claim.id}-#{index}",
          ts: iso(at),
          category: 'claim',
          kind: 'claim_timeline',
          source: 'reply_ai',
          group_key: nil,
          actor_name: nil,
          actor_type: 'system',
          summary: "Reclamo ##{claim.claim_id}: #{evento}",
          payload: { claim_id: claim.claim_id, tipo: entry['tipo'] || entry[:tipo] }
        }
      end
    end

    def claim_record
      return @claim_record if defined?(@claim_record)

      scope = @account.meli_claims
      @claim_record = scope.where(cw_conversation_id: [@conversation.display_id, @conversation.id]).first ||
                      scope.find_by(claim_id: @conversation.contact_inbox&.source_id.to_s.presence)
    rescue StandardError
      @claim_record = nil
    end

    def order_record
      return @order_record if defined?(@order_record)

      scope = @account.meli_orders
      pack_id = @conversation.additional_attributes.to_h['pack_id'].to_s
      @order_record = scope.find_by(cw_conversation_id: @conversation.display_id) ||
                      scope.find_by(cw_conversation_id: @conversation.id) ||
                      (pack_id.present? ? scope.find_by(pack_id: pack_id) : nil)
    rescue StandardError
      @order_record = nil
    end

    def order_summary
      order = order_record
      return nil unless order

      raw = {
        id: order.ml_order_id,
        pack_id: order.pack_id,
        order_status: order.order_status,
        shipping_mode: order.shipping_mode,
        estado_conversacion: order.estado_conversacion,
        handoff_reason: order.handoff_reason,
        last_sentiment: order.last_sentiment,
        item_title: order.item_title,
        buyer_nickname: order.buyer_nickname
      }
      clean = raw.reject { |_key, value| value.blank? || %w[undefined null].include?(value.to_s.downcase) }
      clean.presence
    end

    def conversation_summary
      conv = @conversation
      claim = claim_record
      {
        id: conv.display_id,
        db_id: conv.id,
        status: conv.status,
        status_label: ConversationEventText.status_label(conv.status),
        inbox: conv.inbox&.name,
        contact: {
          name: conv.contact&.name,
          identifier: conv.contact&.identifier
        },
        assignee_name: conv.assignee&.name,
        team_name: conv.team&.name,
        labels: Array(conv.label_list),
        created_at: iso(conv.created_at),
        last_activity_at: iso(conv.last_activity_at),
        order: order_summary,
        claim: claim ? { id: claim.claim_id, status: claim.status, stage: claim.stage, claim_type: claim.claim_type } : nil
      }
    end
  end
end
