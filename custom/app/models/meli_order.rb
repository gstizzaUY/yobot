class MeliOrder < ApplicationRecord
  belongs_to :account

  ESTADOS_CONVERSACION = %w[activa cerrada needs_human bloqueada].freeze
  SENTIMIENTOS = %w[POSITIVO NEUTRAL INSATISFECHO ENOJADO].freeze
  REPLY_AI_TRACKED_FIELDS = %w[
    estado_conversacion handoff_reason last_sentiment consecutive_enojado repeat_count close_response_count
    blocked_substatus order_status shipping_mode item_title buyer_nickname total_amount currency_id quantity
    message_sent
  ].freeze

  validates :ml_order_id, presence: true, uniqueness: { scope: :account_id }
  validates :estado_conversacion, inclusion: { in: ESTADOS_CONVERSACION }

  scope :for_account,     ->(account_id) { where(account_id: account_id) }
  scope :message_pending, -> { where(message_sent: false) }
  scope :with_questions,  -> { where(had_questions: true) }
  scope :activas,         -> { where(estado_conversacion: 'activa') }
  scope :needs_human,     -> { where(estado_conversacion: 'needs_human') }
  scope :bloqueadas,      -> { where(estado_conversacion: 'bloqueada') }
  scope :inactivas_desde, ->(hours) { activas.where('last_message_at < ?', hours.hours.ago) }

  after_update_commit :log_reply_ai_order_changes

  # Etiqueta visible del tipo de envío de ML (ME1, ME2, Flex, Full...) a partir de mode/logistic_type.
  def self.shipping_modality_label(mode, logistic_type)
    mode = mode.to_s.downcase
    logistic_type = logistic_type.to_s.downcase
    return 'Full' if logistic_type == 'fulfillment'
    return 'Flex' if %w[self_service flex].include?(logistic_type)
    return 'ME2' if mode == 'me2' || %w[cross_docking me2].include?(logistic_type)
    return 'ME1' if mode == 'me1' || %w[xd_drop_off drop_off me1].include?(logistic_type)
    return 'Colecta/Retiro' if %w[not_specified colecta].include?(logistic_type) || mode == 'not_specified'
    return 'Custom' if mode == 'custom' || logistic_type == 'custom'

    nil
  end

  def cerrar!
    update!(estado_conversacion: 'cerrada')
  end

  def reabrir!
    update!(estado_conversacion: 'activa', handoff_reason: nil, blocked_substatus: nil)
  end

  def derivar_a_humano!(razon)
    update!(estado_conversacion: 'needs_human', handoff_reason: razon)
  end

  def bloquear!(substatus)
    update!(estado_conversacion: 'bloqueada', blocked_substatus: substatus)
  end

  def actualizar_sentimiento!(sentimiento)
    consecutivo = sentimiento == 'ENOJADO' ? consecutive_enojado + 1 : 0
    update!(last_sentiment: sentimiento, consecutive_enojado: consecutivo)
  end

  def registrar_mensaje_comprador!(texto)
    ultimos = (ultimos_mensajes_comprador + [texto]).last(3)
    update!(ultimos_mensajes_comprador: ultimos, last_message_at: Time.current)
  end

  def registrar_loop!
    update!(repeat_count: repeat_count + 1)
  end

  private

  def log_reply_ai_order_changes
    changes = saved_changes.slice(*REPLY_AI_TRACKED_FIELDS)
    return if changes.empty?

    conversation = reply_ai_log_conversation
    return unless conversation

    changes.each do |field, (old_value, new_value)|
      next if old_value == new_value

      log_reply_ai_order_field(conversation, field, old_value, new_value)
    end
  rescue StandardError => e
    Rails.logger.warn("[reply_ai][events] meli_order cambios fallaron order=#{id}: #{e.class}: #{e.message}")
  end

  def log_reply_ai_order_field(conversation, field, old_value, new_value)
    category, kind, summary = reply_ai_order_event(field, old_value, new_value)
    return if category.blank? || summary.blank?

    ReplyAi::ConversationEventLogger.log!(
      conversation: conversation,
      category: category,
      kind: kind,
      source: 'reply_ai',
      summary: summary,
      payload: {
        field: field,
        key: field,
        label: ReplyAi::ConversationEventText.variable_label(field),
        from: old_value,
        to: new_value,
        order_db_id: id,
        ml_order_id: ml_order_id
      }
    )
  end

  def reply_ai_order_event(field, old_value, new_value)
    text = ReplyAi::ConversationEventText
    case field
    when 'estado_conversacion'
      ['bot', 'bot_state_changed',
       "Estado del bot: #{text.bot_state_label(old_value)} → #{text.bot_state_label(new_value)}"]
    when 'handoff_reason'
      reply_ai_handoff_event(old_value, new_value)
    when 'last_sentiment'
      ['bot', 'sentiment_changed',
       "Sentimiento detectado: #{text.sentiment_label(old_value)} → #{text.sentiment_label(new_value)}"]
    when 'consecutive_enojado'
      ['bot', 'anger_streak_changed', "Cliente enojado consecutivo: #{old_value.to_i} → #{new_value.to_i}"]
    when 'repeat_count'
      ['bot', 'repeat_count_changed', "Mensajes repetidos detectados: #{old_value.to_i} → #{new_value.to_i}"]
    when 'close_response_count'
      ['bot', 'close_response_count_changed', "Respuestas de cierre usadas: #{old_value.to_i} → #{new_value.to_i}"]
    when 'blocked_substatus'
      reply_ai_blocked_event(old_value, new_value)
    when 'message_sent'
      return [nil, nil, nil] if new_value == false

      ['system', 'initial_message_sent', 'Mensaje inicial de post-venta enviado al comprador']
    else
      cleared = text.empty_value?(new_value) && !text.empty_value?(old_value)
      ['variable', cleared ? 'variable_cleared' : 'variable_changed',
       text.variable_summary(field, old_value, new_value)]
    end
  end

  def reply_ai_handoff_event(old_value, new_value)
    text = ReplyAi::ConversationEventText
    if new_value.blank?
      return ['handoff', 'handoff_reason_cleared',
              "Motivo de derivación quitado (antes: #{text.handoff_reason_label(old_value)})"]
    end

    reason = text.handoff_reason_label(new_value)
    summary = if old_value.present? && old_value != new_value
                "Derivación a humano actualizada: #{text.handoff_reason_label(old_value)} → #{reason}"
              else
                "Derivada a humano: #{reason}"
              end
    ['handoff', 'handoff_reason_changed', summary]
  end

  def reply_ai_blocked_event(old_value, new_value)
    if new_value.blank?
      ['system', 'messaging_unblocked', 'Mensajería desbloqueada']
    else
      ['system', 'messaging_blocked', "Mensajería bloqueada: #{new_value}"]
    end
  end

  def reply_ai_log_conversation
    return nil if account_id.blank?

    scope = account.conversations
    if cw_conversation_id.present?
      conversation = scope.find_by(display_id: cw_conversation_id.to_i) || scope.find_by(id: cw_conversation_id.to_i)
      return conversation if conversation
    end

    return nil if pack_id.blank?

    scope.where("additional_attributes->>'pack_id' = ?", pack_id.to_s).order(created_at: :desc).first
  end
end
