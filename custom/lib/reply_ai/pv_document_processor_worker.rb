module ReplyAi
  class PvDocumentProcessorWorker
    include Sidekiq::Worker
    sidekiq_options queue: 'default'

    def perform(doc_id)
      doc = ReplyAiPvDocument.find(doc_id)
      return unless doc.file.attached?

      raw_bytes = read_file(doc)
      content_type = doc.file.blob.content_type.to_s

      text = ReplyAi::DocumentTextExtractor.extract(raw_bytes, content_type: content_type).strip
      doc.update_columns(content: text)

      ReplyAiPvDocument.where(source_doc_id: doc.id).delete_all
      chunks = ReplyAi::TextChunker.chunks(text)
      chunks.each_with_index do |chunk, index|
        row = ReplyAiPvDocument.create!(
          account_id: doc.account_id,
          level: doc.level,
          reference_id: doc.reference_id,
          file_name: "#{doc.file_name} [#{index + 1}/#{chunks.size}]",
          content: chunk,
          source: doc.source,
          source_doc_id: doc.id,
          chunk_index: index
        )
        RestClient.post(embedding_webhook_url, { doc_id: row.id, doc_type: 'pv' }.to_json, { content_type: :json })
      end
    end

    private

    def read_file(doc)
      doc.file.download
    rescue StandardError => e
      Rails.logger.warn("[PvDocumentProcessorWorker] No se pudo leer el archivo local para doc #{doc.id}: #{e.class}: #{e.message}")
      fetch_file_from_app(doc)
    end

    def fetch_file_from_app(doc)
      uri = URI.join(internal_app_base, "api/internal/pv-documents/#{doc.id}/file")
      request = Net::HTTP::Get.new(uri)
      request['x-internal-secret'] = internal_api_secret

      http = Net::HTTP.new(uri.host, uri.port)
      http.use_ssl = uri.scheme == 'https'
      http.open_timeout = 10
      http.read_timeout = 60
      response = http.start { |connection| connection.request(request) }

      raise "No se pudo obtener el archivo desde la app (HTTP #{response.code})" unless response.is_a?(Net::HTTPSuccess)

      response.body
    end

    def internal_app_base
      base = ENV['INTERNAL_BASE_URL'].presence&.sub(%r{/$}, '')
      base = nil if Rails.env.production? && base == 'http://localhost:3000'
      base ||= Rails.env.production? ? 'http://yobot_cw_yobot-app:3000' : 'http://localhost:3000'
      "#{base}/"
    end

    def internal_api_secret
      ENV['INTERNAL_API_SECRET'].presence || 'reply_ai_internal_2026'
    end

    def embedding_webhook_url
      ENV['N8N_PV_EMBEDDING_WEBHOOK_URL'].presence ||
        'https://yobot-cw-n8n-main.bsj9p0.easypanel.host/webhook/pv-embeddings'
    end
  end
end
