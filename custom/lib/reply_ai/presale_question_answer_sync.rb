# Sincroniza respuestas de preguntas de pre-venta enviadas fuera de Reply
# (normalmente desde Mercado Libre) hacia la conversación de Chatwoot.
class ReplyAi::PresaleQuestionAnswerSync
  Result = Struct.new(
    :ok, :question_id, :question_status, :conversation_id, :message_id,
    :created, :label_updated, :resolved, :skipped, :reason, :error,
    keyword_init: true
  ) do
    def skipped?
      skipped == true
    end

    def to_h
      {
        ok: ok == true,
        question_id: question_id,
        question_status: question_status,
        conversation_id: conversation_id,
        message_id: message_id,
        created: created == true,
        label_updated: label_updated == true,
        resolved: resolved == true,
        skipped: skipped == true,
        reason: reason,
        error: error
      }
    end
  end

  SYNC_SENDER_NAME = 'Respondido desde app externa'.freeze

  def self.perform(account:, question_id:)
    new(account: account, question_id: question_id).perform
  end

  def initialize(account:, question_id:)
    @account = account
    @question_id = question_id.to_s
  end

  def perform
    api = ReplyAi::MeliApi.for(@account)
    unless api.respond_to?(:question)
      return result(ok: false, error: 'question_fetch_not_supported')
    end

    raw = api.question(@question_id)
    question_status = raw['status'].to_s.upcase
    answer = raw['answer'].is_a?(Hash) ? raw['answer'] : {}
    answer_text = answer['text'].to_s.strip

    unless question_status == 'ANSWERED' && answer_text.present?
      return result(ok: true, skipped: true, reason: 'not_answered', question_status: question_status)
    end

    question = MeliQuestion.find_by(question_id: @question_id)
    conversation = find_conversation(question)
    return result(ok: false, error: 'conversation_not_found', question_status: question_status) unless conversation

    labels = conversation.label_list
    blocking_labels = %w[respondida_con_ia respondida_manualmente procesando_con_ia bot-procesando
                         esperando_tiempo_retraso_programado]
    if labels.intersect?(blocking_labels)
      return result(
        ok: true, skipped: true, reason: 'conversation_in_progress_or_answered', question_status: question_status,
        conversation_id: conversation.display_id
      )
    end

    existing = existing_answer_message(conversation, answer_text)

    if existing.nil? && question&.status == 'completed'
      return result(
        ok: true, skipped: true, reason: 'already_answered', question_status: question_status,
        conversation_id: conversation.display_id, message_id: nil
      )
    end

    created_message = existing || create_answer_message(conversation, answer, answer_text)
    label_updated = update_labels(conversation, labels)
    resolved = resolve_conversation(conversation)
    update_question_status(question, conversation, 'completed') if question.present?

    result(
      ok: true,
      question_id: @question_id,
      question_status: question_status,
      conversation_id: conversation.display_id,
      message_id: created_message&.id,
      created: existing.nil?,
      label_updated: label_updated,
      resolved: resolved
    )
  rescue ReplyAi::MeliApi::Error => e
    result(ok: false, error: e.message)
  rescue StandardError => e
    Rails.logger.error "[PresaleQuestionAnswerSync] question=#{@question_id}: #{e.class} #{e.message}"
    result(ok: false, error: e.message)
  end

  private

  def find_conversation(question)
    if question&.cw_conversation_id.present?
      cid = question.cw_conversation_id
      conversation = @account.conversations.find_by(display_id: cid) ||
                     @account.conversations.find_by(id: cid)
      return conversation if conversation
    end

    @account.conversations
            .where("additional_attributes->>'ml_question_id' = ?", @question_id)
            .order(created_at: :desc)
            .first
  end

  def existing_answer_message(conversation, answer_text)
    normalized_answer = normalize_content(answer_text)
    conversation.messages
                .where(message_type: :outgoing, private: false)
                .detect do |message|
      attrs = message.content_attributes.to_h
      attrs['ml_question_id'].to_s == @question_id ||
        normalize_content(message.content) == normalized_answer
    end
  end

  def normalize_content(value)
    value.to_s.strip.gsub(/\s+/, ' ')
  end

  def create_answer_message(conversation, answer, answer_text)
    answer_date = parse_answer_date(answer['date_created'])
    message = conversation.messages.create!(
      account: @account,
      inbox: conversation.inbox,
      conversation: conversation,
      content: answer_text.truncate(150_000),
      message_type: :outgoing,
      private: false,
      sender: sync_sender,
      created_at: answer_date || Time.current,
      content_attributes: {
        source: 'ml_sync',
        ml_question_id: @question_id,
        ml_answer_date: answer_date&.iso8601
      }
    )
    preserve_conversation_activity(conversation, message)
    message
  end

  def parse_answer_date(value)
    return if value.blank?

    Time.zone.parse(value.to_s)
  rescue ArgumentError
    nil
  end

  def sync_sender
    @sync_sender ||= @account.agent_bots.find_or_create_by!(name: SYNC_SENDER_NAME) do |bot|
      bot.description = 'Respuestas enviadas directamente desde Mercado Libre'
    end
  end

  def preserve_conversation_activity(conversation, message)
    last_activity = conversation.messages.maximum(:created_at)
    updates = {
      last_activity_at: [conversation.last_activity_at, last_activity].compact.max,
      updated_at: Time.current
    }
    updates[:first_reply_created_at] = message.created_at if conversation.first_reply_created_at.blank?
    conversation.update_columns(updates)
  rescue StandardError => e
    Rails.logger.warn "[PresaleQuestionAnswerSync] actividad conversation=#{conversation.id}: #{e.message}"
  end

  def update_labels(conversation, current_labels)
    new_labels = current_labels - ['esperando_respuesta_manual']
    unless new_labels.include?('respondida_manualmente') || new_labels.include?('respondida_con_ia')
      new_labels << 'respondida_manualmente'
    end
    return false if new_labels == current_labels

    conversation.update_labels(new_labels)
    true
  end

  def resolve_conversation(conversation)
    return false unless conversation.open?

    conversation.update!(status: :resolved)
    true
  rescue StandardError => e
    Rails.logger.warn "[PresaleQuestionAnswerSync] resolve conversation=#{conversation.id}: #{e.message}"
    false
  end

  def update_question_status(question, conversation, status)
    question.update!(
      status: status,
      cw_conversation_id: question.cw_conversation_id.presence || conversation.display_id.to_i
    )
  rescue StandardError => e
    Rails.logger.warn "[PresaleQuestionAnswerSync] meli_question=#{@question_id}: #{e.message}"
  end

  def result(**attrs)
    Result.new(**{ question_id: @question_id }.merge(attrs))
  end
end
