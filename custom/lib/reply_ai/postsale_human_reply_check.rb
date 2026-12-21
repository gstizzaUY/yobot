# Revalida, justo antes de enviar una respuesta automática, si hubo una
# intervención humana posterior a la última consulta del comprador.
#
# Cancelar este envío NO deriva la conversación: no cambia estado, etiquetas
# ni asignación. Solo impide que la ejecución pendiente envíe su respuesta.
#
# Ráfagas: si n8n informa `last_incoming_id` (el último mensaje del comprador que
# vio antes de esperar) y llegó otro mensaje después, se cancela con
# `newer_buyer_message`: responde la ejecución del último mensaje, que ya incluye
# los anteriores en su consulta.
class ReplyAi::PostsaleHumanReplyCheck
  Result = Struct.new(:cancel, :reason, :last_human_message_id, :last_human_at, :sync, keyword_init: true) do
    def to_h
      {
        cancel: cancel == true,
        reason: reason,
        last_human_message_id: last_human_message_id,
        last_human_at: last_human_at&.iso8601,
        sync: sync
      }
    end
  end

  def self.perform(account:, conversation:, last_incoming_id: nil)
    new(account: account, conversation: conversation, last_incoming_id: last_incoming_id).perform
  end

  def initialize(account:, conversation:, last_incoming_id: nil)
    @account = account
    @conversation = conversation
    @last_incoming_id = last_incoming_id.presence&.to_i
  end

  def perform
    return Result.new(cancel: true, reason: 'newer_buyer_message') if newer_buyer_message?

    unless ReplyAi::PostsaleMlMessageSync.enabled_for?(@account)
      return Result.new(cancel: false, reason: 'ml_sync_disabled', sync: { ok: false, error: 'ml_sync_disabled' })
    end

    sync = ReplyAi::PostsaleMlMessageSync.perform(account: @account, conversation: @conversation)
    return Result.new(cancel: true, reason: 'ml_sync_error', sync: sync.to_h) if sync.error.present?

    return Result.new(cancel: true, reason: 'conversation_resolved', sync: sync.to_h) if @conversation.resolved?

    return Result.new(cancel: true, reason: 'human_handover_label', sync: sync.to_h) if @conversation.label_list.include?('atencion-humana')

    return Result.new(cancel: true, reason: 'assigned_to_human', sync: sync.to_h) if assigned_to_human?

    incoming = @conversation.messages
                            .where(message_type: :incoming, private: false)
                            .reorder(created_at: :desc)
                            .first
    return Result.new(cancel: false, reason: 'no_incoming_message', sync: sync.to_h) unless incoming

    human = @conversation.messages
                         .where(message_type: :outgoing, private: false)
                         .where('created_at > ?', incoming.created_at)
                         .reorder(created_at: :desc)
                         .detect { |message| human_message?(message) }

    if human
      Result.new(
        cancel: true,
        reason: 'human_reply_after_trigger',
        last_human_message_id: human.id,
        last_human_at: human.created_at,
        sync: sync.to_h
      )
    else
      Result.new(cancel: false, reason: 'ok', sync: sync.to_h)
    end
  rescue StandardError => e
    Rails.logger.error "[PostsaleHumanReplyCheck] cuenta=#{@account.id} conversacion=#{@conversation.id}: #{e.class} #{e.message}"
    Result.new(cancel: true, reason: "check_error: #{e.message}")
  end

  private

  # Por fecha y no por id: los mensajes importados de Yobot conservan ids más altos que los nuevos.
  def newer_buyer_message?
    return false unless @last_incoming_id

    reference = @conversation.messages.find_by(id: @last_incoming_id)
    return false unless reference

    @conversation.messages.where(message_type: :incoming, private: false).exists?(['created_at > ?', reference.created_at])
  end

  def human_message?(message)
    source = message.content_attributes.to_h['source'] || message.content_attributes.to_h[:source]
    source.to_s != 'n8n_ai'
  end

  def assigned_to_human?
    return false if @conversation.assignee_id.blank?

    reply_agent_email = ENV.fetch('REPLY_AGENT_EMAIL', 'usuario-reply@replylatam.com').to_s.downcase
    @conversation.assignee&.email.to_s.downcase != reply_agent_email
  end
end
