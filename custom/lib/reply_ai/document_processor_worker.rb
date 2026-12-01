module ReplyAi
  class DocumentProcessorWorker
    include Sidekiq::Worker
    sidekiq_options queue: 'default'

    def perform(doc_id)
      doc = ReplyAiDocument.find(doc_id)

      text = doc.content.to_s
      if doc.file.attached?
        # 1. Extraer texto del archivo
        raw_bytes = doc.file.download
        content_type = doc.file.blob.content_type.to_s
        text = ReplyAi::DocumentTextExtractor.extract(raw_bytes, content_type: content_type).strip

        # 2. Guardar el texto completo en el doc padre (queda sin embedding: el search lo saltea)
        doc.update_columns(content: text)
      end
      # Sin archivo adjunto: el contenido ya viene cargado (ej: respuesta humana aprendida,
      # A1 2026-10-16) — se saltea la extracción y va directo al chunking.

      # 3. Chunking: 1 fila por chunk con embedding propio + webhook por chunk
      ReplyAiDocument.where(source_doc_id: doc.id).delete_all
      chunks = ReplyAi::TextChunker.chunks(text)
      chunks.each_with_index do |chunk, index|
        row = ReplyAiDocument.create!(
          account_id: doc.account_id,
          level: doc.level,
          reference_id: doc.reference_id,
          file_name: "#{doc.file_name} [#{index + 1}/#{chunks.size}]",
          content: chunk,
          source: doc.source,
          source_doc_id: doc.id,
          chunk_index: index
        )
        RestClient.post(ENV.fetch('N8N_EMBEDDING_WEBHOOK_URL'), { doc_id: row.id }.to_json, { content_type: :json })
      end
    end
  end
end