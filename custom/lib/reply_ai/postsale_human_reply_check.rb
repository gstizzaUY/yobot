module ReplyAi
  # Revalida, justo antes de enviar una respuesta automática, si hubo una
  # intervención humana posterior a la última consulta del comprador.
  #
  # Cancelar este envío NO deriva la conversación: no cambia estado, etiquetas
  # ni asignación. Solo impide que la ejecución pendiente envíe su respuesta.
  class PostsaleHumanReplyCheck
    Result = Struct.new(:cancel, :reason, :last_human_message_id, :last_human_at, :sync, keyword_init: true) do
      def to_h
        {
          cancel: !!cancel,
          reason: reason,
          last_human_message_id: last_human_message_id,
          last_human_at: last_human_at&.iso8601,
          sync: sync
        }
      end
    end

    def self.perform(account:, conversation:)
      new(account: account, conversation: conversation).perform
    end

    def initialize(account:, conversation:)
      @account = account
      @conversation = conversation
    end

    def perform
      unless PostsaleMlMessageSync.enabled_for?(@account)
        return Result.new(cancel: false, reason: 'ml_sync_disabled', sync: { ok: false, error: 'ml_sync_disabled' })
      end

      sync = PostsaleMlMessageSync.perform(account: @account, conversation: @conversation)
      if sync.error.present?
        return Result.new(cancel: true, reason: 'ml_sync_error', sync: sync.to_h)
      end

      return Result.new(cancel: true, reason: 'conversation_resolved', sync: sync.to_h) if @conversation.resolved?

      if @conversation.label_list.include?('atencion-humana')
        return Result.new(cancel: true, reason: 'human_handover_label', sync: sync.to_h)
      end

      if assigned_to_human?
        return Result.new(cancel: true, reason: 'assigned_to_human', sync: sync.to_h)
      end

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
end
