require 'json'
require 'net/http'
require 'rest-client'
require 'securerandom'
require 'uri'

class ReplyAi::PreSaleSimulation::N8nRunner
  WAIT_TIMEOUT = 30

  def initialize(session, message)
    @session = session
    @account = session.account
    @message = message
  end

  def perform
    request_id = "sim-q-#{@session.id}-#{@message.id}-#{SecureRandom.hex(4)}"
    started_at = Time.current
    post_to_n8n(request_id)
    conversation = wait_for_conversation
    answer, retained = wait_for_result(conversation, started_at)
    docs = safe_rag_documents

    {
      'answer' => answer.presence || 'La pregunta quedó retenida para revisión humana.',
      'retained' => retained,
      'intent' => 'preventa',
      'sentiment' => 'neutral',
      'route' => {
        'decision' => retained ? 'retenida' : 'respuesta_ia',
        'ai_responds' => !retained,
        'human_handoff' => retained,
        'reason' => retained ? 'sin_informacion' : 'respuesta_generada'
      },
      'rag_docs' => docs.map { |doc| document_trace(doc) },
      'actions' => retained ? [{ 'tipo' => 'retener', 'destino' => 'humano', 'simulado' => true }] : [{ 'tipo' => 'responder', 'canal' => 'mercadolibre', 'simulado' => true }],
      'presentation' => { 'kind' => retained ? 'retained' : 'outgoing', 'private' => false },
      'engine' => 'n8n',
      'n8n' => {
        'session_id' => @session.id,
        'request_id' => request_id,
        'conversation_id' => conversation.id,
        'conversation_display_id' => conversation.display_id
      },
      'outbound' => { 'mercadolibre' => 0, 'yobot' => 0, 'chatwoot' => retained ? 0 : 1 }
    }
  end

  private

  def post_to_n8n(request_id)
    RestClient::Request.execute(
      method: :post,
      url: webhook_url,
      payload: payload(request_id).to_json,
      headers: { content_type: :json, accept: :json },
      timeout: 30,
      open_timeout: 10
    )
  rescue RestClient::ExceptionWithResponse => e
    raise "pre-sale n8n webhook error (#{e.http_code}): #{e.response}"
  rescue RestClient::Exception => e
    raise "pre-sale n8n webhook error: #{e.message}"
  end

  def payload(request_id)
    product = @account.meli_products.find_by(meli_item_id: @session.context_value('item_id').to_s)
    item = (product&.raw_data || {}).to_h.deep_stringify_keys
    item['id'] ||= product&.meli_item_id
    item['title'] ||= product&.title
    item['category_id'] ||= product&.category_id
    item['price'] ||= product&.price&.to_f
    item['currency_id'] ||= product&.currency_id
    item['condition'] ||= product&.condition
    item['attributes'] ||= product&.attributes_data || []
    item['pictures'] ||= product&.pictures || []
    item['shipping'] ||= product&.shipping_data || {}
    buyer_id = 9_000_000_000 + @session.id
    buyer = { 'id' => buyer_id, 'nickname' => product&.title.present? ? 'Comprador de prueba' : 'Comprador' }
    {
      'topic' => 'questions',
      'simulation' => true,
      'simulation_session_id' => @session.id,
      'user_id' => credential.ml_user_id,
      'buyer' => buyer,
      'question' => {
        'id' => request_id,
        'text' => @message.content.to_s,
        'item_id' => item['id'],
        'from' => buyer,
        'status' => 'active'
      },
      'item' => item
    }
  end

  def wait_for_conversation
    deadline = Time.current + WAIT_TIMEOUT
    loop do
      conversation = ActiveRecord::Base.uncached do
        @account.conversations
                .where("additional_attributes ->> 'simulation_session_id' = ?", @session.id.to_s)
                .order(:id)
                .last
      end
      return conversation if conversation
      raise "n8n no creó la conversación pre-venta de prueba dentro de #{WAIT_TIMEOUT}s" if Time.current > deadline

      sleep 0.5
    end
  end

  def wait_for_result(conversation, started_at)
    deadline = Time.current + WAIT_TIMEOUT
    loop do
      labels = ActiveRecord::Base.uncached { conversation.reload.label_list }
      answer = ActiveRecord::Base.uncached do
        conversation.messages
                    .where(message_type: :outgoing, private: false)
                    .where.not(content: [nil, ''])
                    .where('created_at >= ?', started_at)
                    .order(:id)
                    .last
      end
      return [answer.content.to_s, false] if answer

      if labels.include?('esperando_respuesta_manual')
        note = ActiveRecord::Base.uncached do
          conversation.messages
                      .where(message_type: :outgoing, private: true)
                      .where('created_at >= ?', started_at)
                      .order(:id)
                      .last
        end
        return [retained_answer(note&.content), true]
      end
      raise "n8n no escribió una respuesta pre-venta dentro de #{WAIT_TIMEOUT}s" if Time.current > deadline

      sleep 0.5
    end
  end

  def retained_answer(content)
    text = content.to_s
    suggestion = text.split('Sugerencia de la IA:', 2).last.to_s.strip
    suggestion.presence || text
  end

  def safe_rag_documents
    return [] if @message.content.blank?

    response = Net::HTTP.start('api.openai.com', 443, use_ssl: true, read_timeout: 60) do |http|
      request = Net::HTTP::Post.new('/v1/embeddings')
      request['Authorization'] = "Bearer #{ENV.fetch('OPENAI_API_KEY')}"
      request['Content-Type'] = 'application/json'
      request.body = { model: 'text-embedding-ada-002', input: @message.content }.to_json
      http.request(request)
    end
    raise "OpenAI embeddings HTTP #{response.code}" unless response.is_a?(Net::HTTPSuccess)

    embedding = JSON.parse(response.body).dig('data', 0, 'embedding')
    product = @account.meli_products.find_by(meli_item_id: @session.context_value('item_id').to_s)
    references = ['global', product&.category_id, product&.meli_item_id].compact.map(&:to_s).uniq
    ReplyAiDocument.search_for(account_id: @account.id, embedding: embedding, reference_ids: references, limit: 5)
  rescue StandardError => e
    Rails.logger.warn("[pre_sale_simulation] RAG trace unavailable: #{e.message}")
    []
  end

  def document_trace(doc)
    {
      'doc_id' => doc.id,
      'level' => doc.level,
      'reference_id' => doc.reference_id,
      'content' => doc.content.to_s.truncate(500)
    }
  end

  def credential
    @credential ||= @account.meli_credentials.where(status: %w[active bridge]).order(:id).last ||
                    raise('La cuenta no tiene credenciales de Mercado Libre activas')
  end

  def webhook_url
    ENV['N8N_QUESTIONS_SIMULATION_WEBHOOK_URL'].presence ||
      if Rails.env.production?
        'http://yobot_cw_n8n-main:5678/webhook/9979f346-6abc-46d1-a3e6-12db669f1b37'
      else
        ENV.fetch('N8N_QUESTIONS_WEBHOOK_URL', 'http://n8n-main:5678/webhook/9979f346-6abc-46d1-a3e6-12db669f1b37')
      end
  end
end
