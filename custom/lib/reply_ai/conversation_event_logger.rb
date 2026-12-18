module ReplyAi
  # Punto único de escritura del log de conversación. Nunca debe romper el flujo
  # principal: cualquier error se registra en Rails.logger y se devuelve nil.
  class ConversationEventLogger
    MAX_STRING = 2000
    MAX_DEPTH = 6
    MAX_ARRAY = 60
    MAX_PAYLOAD_BYTES = 30_000

    class << self
      def log!(conversation:, category:, kind:, summary:, occurred_at: Time.current, source: 'reply_ai',
               payload: {}, actor_name: nil, actor_type: nil, group_key: nil, dedupe_key: nil)
        return nil unless conversation

        category = category.to_s
        source = source.to_s
        unless ReplyAiConversationEvent::CATEGORIES.include?(category)
          Rails.logger.warn "[reply_ai][events] categoría inválida #{category.inspect} (conversation=#{conversation.id})"
          return nil
        end
        source = 'reply_ai' unless ReplyAiConversationEvent::SOURCES.include?(source)

        if actor_name.nil? || actor_type.nil?
          current_name, current_type = ConversationEventText.actor_from_current
          actor_name = current_name if actor_name.nil?
          actor_type = current_type if actor_type.nil?
        end

        if dedupe_key.present?
          existing = ReplyAiConversationEvent.find_by(account_id: conversation.account_id, dedupe_key: dedupe_key.to_s)
          return existing if existing
        end

        ReplyAiConversationEvent.create!(
          account_id: conversation.account_id,
          conversation_id: conversation.id,
          occurred_at: occurred_at || Time.current,
          category: category,
          kind: kind.to_s,
          source: source,
          actor_name: actor_name.presence,
          actor_type: actor_type.presence,
          group_key: group_key.presence,
          dedupe_key: dedupe_key.presence,
          summary: summary.to_s.truncate(1200),
          payload: sanitize_payload(payload)
        )
      rescue ActiveRecord::RecordNotUnique
        dedupe_key.present? ? ReplyAiConversationEvent.find_by(account_id: conversation.account_id, dedupe_key: dedupe_key.to_s) : nil
      rescue StandardError => e
        Rails.logger.warn "[reply_ai][events] no se pudo registrar evento conversation=#{conversation&.id} kind=#{kind}: #{e.class}: #{e.message}"
        nil
      end

      def log_attribute_changes(conversation, attribute_name, before, after, occurred_at: Time.current)
        before_hash = normalize_hash(before)
        after_hash = normalize_hash(after)
        return [] if before_hash == after_hash

        keys = before_hash.keys | after_hash.keys
        events = []
        keys.each do |key|
          next if attribute_name.to_sym == :additional_attributes && ConversationEventText.noisy_additional_attribute?(key)

          old_value = before_hash[key]
          new_value = after_hash[key]
          next if old_value == new_value

          cleared = ConversationEventText.empty_value?(new_value) && !ConversationEventText.empty_value?(old_value)
          events << log!(
            conversation: conversation,
            category: 'variable',
            kind: cleared ? 'variable_cleared' : 'variable_changed',
            source: 'chatwoot',
            occurred_at: occurred_at,
            summary: ConversationEventText.conversation_attribute_summary(key, old_value, new_value),
            payload: {
              attribute: attribute_name.to_s,
              key: key,
              label: ConversationEventText.variable_label(key),
              from: old_value,
              to: new_value
            }
          )
        end
        events.compact
      end

      def record_variables_snapshot(conversation:, variables:, occurred_at: Time.current, group_key: nil,
                                    source: 'n8n', actor_name: 'Contexto de la IA', actor_type: 'bot')
        return [] unless conversation
        return [] unless variables.is_a?(Hash)

        snapshot = normalize_hash(variables)
        last_snapshot = ReplyAiConversationEvent
                        .where(conversation_id: conversation.id, kind: 'variables_snapshot')
                        .order(occurred_at: :desc, id: :desc)
                        .first
        previous = normalize_hash(last_snapshot&.payload&.dig('variables'))

        created = []
        if last_snapshot.nil? || previous != snapshot
          keys = previous.keys | snapshot.keys
          keys.each do |key|
            old_value = previous[key]
            new_value = snapshot[key]
            next if old_value == new_value
            next if old_value.nil? && new_value.nil?

            cleared = ConversationEventText.empty_value?(new_value) && !ConversationEventText.empty_value?(old_value)
            event = log!(
              conversation: conversation,
              category: 'variable',
              kind: cleared ? 'variable_cleared' : 'variable_changed',
              source: source,
              occurred_at: occurred_at,
              group_key: group_key,
              actor_name: actor_name,
              actor_type: actor_type,
              summary: ConversationEventText.variable_summary(key, old_value, new_value),
              payload: { key: key, label: ConversationEventText.variable_label(key), from: old_value, to: new_value, context: true }
            )
            created << event if event
          end

          snapshot_event = log!(
            conversation: conversation,
            category: 'system',
            kind: 'variables_snapshot',
            source: source,
            occurred_at: occurred_at,
            group_key: group_key,
            actor_name: actor_name,
            actor_type: actor_type,
            summary: 'Contexto de la conversación actualizado',
            payload: { variables: snapshot }
          )
          created << snapshot_event if snapshot_event
        end
        created
      end

      private

      def normalize_hash(value)
        return {} unless value.respond_to?(:to_h)

        value.to_h.transform_keys(&:to_s)
      rescue StandardError
        {}
      end

      def sanitize_payload(value)
        sanitized = sanitize_value(value)
        sanitized = {} unless sanitized.is_a?(Hash)
        json = sanitized.to_json
        return sanitized if json.bytesize <= MAX_PAYLOAD_BYTES

        { '_truncated' => true, 'preview' => json[0, 6000] }
      rescue StandardError
        {}
      end

      def sanitize_value(value, depth = 0)
        return { '_truncated' => true } if depth > MAX_DEPTH

        case value
        when Hash
          result = {}
          value.each do |k, v|
            break if result.size >= MAX_ARRAY

            result[k.to_s] = sanitize_value(v, depth + 1)
          end
          result
        when Array
          value.first(MAX_ARRAY).map { |v| sanitize_value(v, depth + 1) }
        when String
          value.length > MAX_STRING ? "#{value[0, MAX_STRING]}…" : value
        when Time, DateTime, ActiveSupport::TimeWithZone
          value.iso8601
        when Date
          value.iso8601
        when Symbol
          value.to_s
        when Numeric, TrueClass, FalseClass, NilClass
          value
        else
          value.respond_to?(:to_s) ? value.to_s[0, MAX_STRING] : nil
        end
      end
    end
  end
end
