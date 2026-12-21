# Ráfaga de post-venta: mensajes públicos del comprador que todavía no tienen
# respuesta (pública, o de la IA aunque sea nota privada en modo solo recepción).
# n8n la usa como consulta a responder, así la respuesta al último mensaje tiene
# en cuenta los anteriores, incluida la interpretación de sus adjuntos.
class ReplyAi::PostsalePendingBurst
  MAX_MESSAGES = 10
  # Nota privada que n8n crea con la interpretación de los adjuntos (process_attachments).
  ATTACHMENT_NOTE_SOURCE = 'n8n_ai_attachment'.freeze

  Result = Struct.new(:messages, :attachment_notes, keyword_init: true) do
    def to_h
      {
        pending_count: messages.size,
        pending_message_ids: messages.map(&:id),
        last_incoming_id: messages.last&.id,
        pending_text: messages.filter_map { |message| message.content.to_s.strip.presence }.join("\n"),
        pending_with_attachments: messages.count { |message| message.attachments.any? },
        attachment_notes: attachment_notes.join("\n")
      }
    end
  end

  def self.perform(conversation:)
    new(conversation: conversation).perform
  end

  def initialize(conversation:)
    @conversation = conversation
  end

  def perform
    answered_at = last_answer&.created_at
    incoming = scoped(@conversation.messages.where(message_type: :incoming, private: false), answered_at)
    messages = incoming.includes(:attachments).reorder(created_at: :desc, id: :desc).limit(MAX_MESSAGES).to_a.reverse
    Result.new(messages: messages, attachment_notes: attachment_notes(answered_at))
  end

  private

  def scoped(relation, answered_at)
    answered_at ? relation.where('created_at > ?', answered_at) : relation
  end

  def last_answer
    @conversation.messages.where(message_type: :outgoing)
                 .reorder(created_at: :desc, id: :desc)
                 .limit(50)
                 .detect { |message| !message.private || message.content_attributes.to_h['source'] == 'n8n_ai' }
  end

  def attachment_notes(answered_at)
    scoped(@conversation.messages.where(message_type: :outgoing, private: true), answered_at)
      .reorder(created_at: :asc, id: :asc)
      .select { |message| message.content_attributes.to_h['source'] == ATTACHMENT_NOTE_SOURCE }
      .filter_map { |message| message.content.to_s.split("\n", 2).last.to_s.strip.presence }
  end
end
