require 'base64'
require 'json'
require 'net/http'
require 'rest-client'
require 'tempfile'
require 'uri'

module ReplyAi
  module PostSaleSimulation
    # Motor aislado de simulación. No llama a Mercado Libre, Yobot ni Chatwoot:
    # usa la configuración y los documentos RAG de la cuenta y OpenAI solo para
    # generar la respuesta de prueba.
    class Runner
      MODEL = 'gpt-4o-mini'
      EMBEDDING_MODEL = 'text-embedding-ada-002'
      MAX_HISTORY = 10
      MAX_ATTACHMENT_CHARS = 12_000

      def initialize(session, message)
        @session = session
        @account = session.account
        @message = message
      end

      def perform
        docs = rag_documents
        attachment_context, image_urls = attachments_context
        intent = detect_intent(@message.content.to_s)
        sentiment = detect_sentiment(@message.content.to_s)
        answer = generate_answer(
          docs: docs,
          intent: intent,
          attachment_context: attachment_context,
          image_urls: image_urls
        )

        result = {
          'answer' => answer,
          'intent' => intent,
          'sentiment' => sentiment,
          'route' => route_for(intent),
          'rag_docs' => docs.map { |doc| document_trace(doc) },
          'actions' => simulated_actions(intent),
          'attachment_context' => attachment_context,
          'engine' => 'simulation',
          'outbound' => {
            'mercadolibre' => 0,
            'yobot' => 0,
            'chatwoot' => 0
          }
        }
        result
      end

      private

      def context
        @session.context.to_h
      end

      def post_sale_config
        @account.custom_attributes.to_h.dig('config', 'post_venta_ia') || {}
      end

      def prompts
        post_sale_config['prompts'] || {}
      end

      def base_prompt(intent)
        prompt = case intent
                 when 'facturacion' then prompts['facturacion'] || prompts['soporte']
                 when 'logistica' then prompts['logistica']
                 when 'cierre' then prompts['cierre']
                 else prompts['soporte']
                 end

        [
          prompt.presence,
          prompts['tono'].presence
        ].compact.join("\n\n")
      end

      def generate_answer(docs:, intent:, attachment_context:, image_urls:)
        system_prompt = <<~PROMPT
          Sos el asistente de posventa de #{@account.name}.
          Estás en un simulador interno: no tenés que enviar nada a Mercado Libre ni a Yobot.
          Respondé al comprador en español, de forma clara, breve y útil.
          No inventes datos ni confirmes acciones que no figuren en el contexto.
          Si falta información, indicá que un representante puede revisarlo.
          Si hay estado, tracking o fecha estimada de envío en el contexto, usalos.
          Si no hay datos particulares del envío, usá los plazos generales del RAG y pedí el número de pedido;
          no respondas solamente que no tenés información.
          No reveles que estás en un simulador.

          Instrucciones del vendedor:
          #{base_prompt(intent)}

          Contexto de la compra:
          #{purchase_context}

          Conocimiento RAG:
          #{rag_context(docs)}

          Información extraída de adjuntos:
          #{attachment_context.presence || '(sin adjuntos)'}
        PROMPT

        messages = [{ role: 'system', content: system_prompt }]
        history.each do |item|
          next if item.id == @message.id

          messages << { role: item.role == 'assistant' ? 'assistant' : 'user', content: item.content.to_s }
        end

        user_content = @message.content.presence || 'El comprador envió un archivo.'
        if image_urls.any?
          content = [{ type: 'text', text: user_content }]
          image_urls.each { |url| content << { type: 'image_url', image_url: { url: url } } }
          messages << { role: 'user', content: content }
        else
          messages << { role: 'user', content: user_content }
        end

        chat_completion(messages)
      end

      def history
        @session.messages.order(:created_at).last(MAX_HISTORY)
      end

      def purchase_context
        item_id = context['item_id'].to_s.presence
        category_id = context['category_id'].to_s.presence
        product = item_id && @account.meli_products.find_by(meli_item_id: item_id)
        category = category_id && @account.meli_categories.find_by(meli_category_id: category_id)

        lines = []
        lines << "Producto: #{product.title} (#{item_id})" if product
        lines << "Categoría: #{category.name} (#{category_id})" if category

        order = context['order'].to_h
        shipment = context['shipment'].to_h
        lines << "Venta: #{order.to_json}" if order.any?
        lines << "Envío: #{shipment.to_json}" if shipment.any?
        lines.presence&.join("\n") || '(sin contexto de compra)'
      end

      def route_for(intent)
        human = %w[facturacion handoff].include?(intent)
        {
          'decision' => human ? 'derivacion_humana' : 'respuesta_ia',
          'ai_responds' => !human,
          'human_handoff' => human,
          'reason' => human ? intent : 'respuesta_generada'
        }
      end

      def rag_documents
        query = @message.content.to_s.strip
        return [] if query.blank?

        reference_ids = rag_reference_ids(context['item_id'], context['category_id'])
        embedding = openai_embedding(query)
        ReplyAiPvDocument.search_for(
          account_id: @account.id,
          embedding: embedding,
          reference_ids: reference_ids,
          limit: 5,
          query: query,
          modality: rag_modality,
          intent: detect_intent(query)
        )
      end

      def rag_modality
        shipment = context['shipment'].to_h
        shipment['logistic_type'].presence || shipment['mode'].presence
      end

      def rag_reference_ids(item_id, category_id)
        ids = ['global']
        if category_id.present?
          ids << category_id.to_s
          current = @account.meli_categories.find_by(meli_category_id: category_id.to_s)
          while current&.parent_id.present?
            ids << current.parent_id
            current = @account.meli_categories.find_by(meli_category_id: current.parent_id)
          end
        end
        ids << item_id.to_s if item_id.present?
        ids.uniq
      end

      def rag_context(docs)
        return '(sin documentos RAG)' if docs.empty?

        docs.map do |doc|
          "[#{doc.level}/#{doc.reference_id}] #{doc.content.to_s.truncate(1_500)}"
        end.join("\n---\n")
      end

      def document_trace(doc)
        {
          'doc_id' => doc.id,
          'level' => doc.reference_id.to_s == 'global' ? 'global' : doc.level,
          'reference_id' => doc.reference_id,
          'content' => doc.content.to_s,
          'content_length' => doc.content.to_s.length,
          'chunk_index' => doc.chunk_index,
          'source_doc_id' => doc.source_doc_id
        }
      end

      def attachments_context
        texts = []
        images = []
        @message.attachments.includes(file_attachment: :blob).each do |attachment|
          blob = attachment.file.blob
          next unless blob

          bytes = blob.download
          content_type = blob.content_type.to_s
          if content_type.start_with?('image/')
            images << "data:#{content_type};base64,#{Base64.strict_encode64(bytes)}"
          elsif content_type.start_with?('audio/')
            texts << "Audio transcripto: #{transcribe_audio(bytes, content_type)}"
          else
            texts << "Adjunto #{attachment.file_name}: #{ReplyAi::DocumentTextExtractor.extract(bytes, content_type: content_type)}"
          end
        rescue StandardError => e
          texts << "No se pudo leer #{attachment.file_name}: #{e.message}"
        end

        [texts.join("\n\n").truncate(MAX_ATTACHMENT_CHARS), images]
      end

      def transcribe_audio(bytes, content_type)
        tempfile = Tempfile.new(['post_sale_audio', extension_for(content_type)])
        tempfile.binmode
        tempfile.write(bytes)
        tempfile.rewind

        response = RestClient::Request.execute(
          method: :post,
          url: 'https://api.openai.com/v1/audio/transcriptions',
          headers: { Authorization: "Bearer #{openai_api_key}" },
          payload: {
            file: tempfile,
            model: 'whisper-1'
          },
          timeout: 120
        )
        JSON.parse(response.body)['text'].to_s
      ensure
        tempfile&.close!
      end

      def extension_for(content_type)
        { 'audio/mpeg' => '.mp3', 'audio/mp4' => '.m4a', 'audio/wav' => '.wav', 'audio/ogg' => '.ogg' }[content_type] || '.audio'
      end

      def openai_embedding(text)
        response = openai_request(
          'https://api.openai.com/v1/embeddings',
          { model: EMBEDDING_MODEL, input: text }
        )
        response.dig('data', 0, 'embedding')
      end

      def chat_completion(messages)
        response = openai_request(
          'https://api.openai.com/v1/chat/completions',
          { model: MODEL, temperature: 0.2, messages: messages }
        )
        response.dig('choices', 0, 'message', 'content').to_s.strip
      end

      def openai_request(url, body)
        uri = URI(url)
        request = Net::HTTP::Post.new(uri)
        request['Authorization'] = "Bearer #{openai_api_key}"
        request['Content-Type'] = 'application/json'
        request.body = JSON.generate(body)
        response = Net::HTTP.start(uri.host, uri.port, use_ssl: true, read_timeout: 120) do |http|
          http.request(request)
        end
        raise "OpenAI error: HTTP #{response.code} #{response.body}" unless response.is_a?(Net::HTTPSuccess)

        JSON.parse(response.body)
      end

      def openai_api_key
        ENV.fetch('OPENAI_API_KEY') { raise 'OPENAI_API_KEY no configurada' }
      end

      def detect_intent(text)
        normalized = ActiveSupport::Inflector.transliterate(text.to_s).downcase
        return 'facturacion' if normalized.match?(/factura|comprobante|iva|datos fiscales|percepcion|link de pago|importe.*abon/)
        return 'handoff' if normalized.match?(/reclamo|devolucion|abogado|defensa al consumidor|roto|falla|mal estado/)
        logistics_terms = /envio|entrega|llega|despacho|seguimiento|tracking|correo|pedido|orden|
                           transporte|subir|escalera|ascensor|departamento|piso|franja|horario|
                           reprogram|reagendar|domicilio/x
        return 'logistica' if normalized.match?(logistics_terms)
        return 'cierre' if normalized.match?(/gracias|listo|perfecto|chau|hasta luego|resuelto/)

        'soporte'
      end

      def detect_sentiment(text)
        normalized = ActiveSupport::Inflector.transliterate(text.to_s).downcase
        return 'negativo' if normalized.match?(/enojad|furios|harto|malisimo|pesimo|terrible|reclamo/)
        return 'positivo' if normalized.match?(/gracias|genial|perfecto|excelente|buenisimo/)

        'neutral'
      end

      def simulated_actions(intent)
        case intent
        when 'facturacion'
          [{ 'tipo' => 'derivar', 'destino' => 'postventa', 'motivo' => 'facturacion', 'simulado' => true }]
        when 'handoff'
          [{ 'tipo' => 'derivar', 'destino' => 'humano', 'motivo' => 'reclamo', 'etiqueta' => 'atencion-humana', 'simulado' => true }]
        when 'logistica'
          [{ 'tipo' => 'responder', 'canal' => 'mercadolibre', 'motivo' => 'logistica', 'simulado' => true }]
        when 'cierre'
          [{ 'tipo' => 'cerrar_conversacion', 'simulado' => true }]
        else
          [{ 'tipo' => 'responder', 'canal' => 'mercadolibre', 'motivo' => 'soporte', 'simulado' => true }]
        end
      end
    end
  end
end
