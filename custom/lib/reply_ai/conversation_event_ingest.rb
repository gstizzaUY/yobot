module ReplyAi
  # Ingesta de eventos emitidos por n8n (u otro proceso interno) hacia el log
  # de conversación. Valida la forma del request y delega en ConversationEventLogger.
  class ConversationEventIngest
    class ValidationError < StandardError; end

    MAX_EVENTS = 100
    MAX_VARIABLES = 150
    DEFAULT_N8N_ACTOR = 'IA Reply-AI'.freeze

    def initialize(account:, params:)
      @account = account
      @params = params
    end

    def perform
      conversation = find_conversation
      raise ValidationError, 'Conversación no encontrada' unless conversation

      events = normalized_events
      variables = normalized_variables
      source = normalized_source
      occurred_at = parse_time(data['occurred_at']) || Time.current
      group_key = data['group_key'].presence&.to_s&.slice(0, 255)

      created = 0
      events.each do |event|
        logged = ConversationEventLogger.log!(
          conversation: conversation,
          category: event[:category],
          kind: event[:kind],
          summary: event[:summary],
          occurred_at: parse_time(event[:occurred_at]) || occurred_at,
          source: source,
          payload: event[:payload],
          actor_name: event[:actor_name] || default_actor_name(source),
          actor_type: event[:actor_type] || default_actor_type(source),
          group_key: event[:group_key] || group_key,
          dedupe_key: event[:dedupe_key]
        )
        created += 1 if logged&.previously_new_record?
      end

      if variables.present?
        snapshot_events = ConversationEventLogger.record_variables_snapshot(
          conversation: conversation,
          variables: variables,
          occurred_at: occurred_at,
          group_key: group_key,
          source: source,
          actor_name: default_actor_name(source),
          actor_type: 'bot'
        )
        created += snapshot_events.count { |event| event&.previously_new_record? && event.kind != 'variables_snapshot' }
      end

      { created: created, conversation_id: conversation.display_id, conversation_db_id: conversation.id }
    end

    private

    def data
      @data ||= begin
        raw = @params.respond_to?(:to_unsafe_h) ? @params.to_unsafe_h : @params.to_h
        raw.deep_stringify_keys
      rescue StandardError
        {}
      end
    end

    def find_conversation
      raw_id = data['conversation_id'].presence
      raise ValidationError, 'conversation_id requerido' if raw_id.blank?

      id_text = raw_id.to_s
      return nil unless id_text.match?(/\A\d+\z/)

      @account.conversations.find_by(display_id: id_text.to_i) || @account.conversations.find_by(id: id_text.to_i)
    rescue ValidationError
      raise
    rescue StandardError => e
      raise ValidationError, "No se pudo resolver la conversación: #{e.message}"
    end

    def normalized_events
      raw_events = data['events']
      return [] if raw_events.nil?
      raise ValidationError, 'events debe ser un arreglo' unless raw_events.is_a?(Array)
      raise ValidationError, "events admite como máximo #{MAX_EVENTS} elementos" if raw_events.size > MAX_EVENTS

      raw_events.each_with_index.map { |event, index| normalize_event(event, index) }
    end

    def normalize_event(event, index)
      raise ValidationError, "events[#{index}] debe ser un objeto" unless event.is_a?(Hash)

      category = event['category'].to_s
      unless ReplyAiConversationEvent::CATEGORIES.include?(category)
        raise ValidationError, "events[#{index}].category inválida: #{category.inspect}"
      end

      kind = event['kind'].to_s.strip
      raise ValidationError, "events[#{index}].kind requerido" if kind.blank?
      raise ValidationError, "events[#{index}].kind demasiado largo" if kind.length > 100

      summary = event['summary'].to_s.strip
      raise ValidationError, "events[#{index}].summary requerido" if summary.blank?
      raise ValidationError, "events[#{index}].summary demasiado largo" if summary.length > 1200

      payload = event['payload']
      raise ValidationError, "events[#{index}].payload debe ser un objeto" unless payload.nil? || payload.is_a?(Hash)

      actor_name = event['actor_name']
      raise ValidationError, "events[#{index}].actor_name inválido" unless actor_name.nil? || actor_name.is_a?(String)
      actor_type = event['actor_type']
      raise ValidationError, "events[#{index}].actor_type inválido" unless actor_type.nil? || actor_type.is_a?(String)

      occurred_at = nil
      if event['occurred_at'].present?
        occurred_at = parse_time(event['occurred_at'])
        raise ValidationError, "events[#{index}].occurred_at inválida" unless occurred_at
      end

      {
        category: category,
        kind: kind,
        summary: summary,
        payload: payload || {},
        actor_name: actor_name&.slice(0, 120),
        actor_type: actor_type&.slice(0, 40),
        occurred_at: occurred_at,
        group_key: event['group_key'].presence&.to_s&.slice(0, 255),
        dedupe_key: event['dedupe_key'].presence&.to_s&.slice(0, 255)
      }
    end

    def normalized_variables
      raw_variables = data['variables']
      return {} if raw_variables.nil?
      raise ValidationError, 'variables debe ser un objeto' unless raw_variables.is_a?(Hash)
      raise ValidationError, "variables admite como máximo #{MAX_VARIABLES} claves" if raw_variables.size > MAX_VARIABLES

      raw_variables.deep_stringify_keys
    end

    def normalized_source
      source = data['source'].presence&.to_s || 'n8n'
      raise ValidationError, "source inválida: #{source.inspect}" unless ReplyAiConversationEvent::SOURCES.include?(source)

      source
    end

    def default_actor_name(source)
      source == 'n8n' ? DEFAULT_N8N_ACTOR : nil
    end

    def default_actor_type(source)
      return nil unless source == 'n8n'

      'bot'
    end

    def parse_time(value)
      return nil if value.blank?
      return value if value.is_a?(Time) || value.is_a?(DateTime) || value.is_a?(ActiveSupport::TimeWithZone)

      Time.zone.parse(value.to_s)
    rescue StandardError
      nil
    end
  end
end
