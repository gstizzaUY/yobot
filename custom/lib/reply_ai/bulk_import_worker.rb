require 'fileutils'
require 'net/http'
require 'uri'

module ReplyAi
  class BulkImportWorker
    include Sidekiq::Worker
    sidekiq_options queue: 'default'

    # Parámetros:
    #   account_id    – ID de la cuenta
    #   file_path     – ruta absoluta al archivo temporal (CSV o XLSX)
    #   item_id_col   – nombre de la columna que contiene el item_id de MercadoLibre
    #   content_cols  – array de nombres de columnas que forman el contenido del documento
    #   mode          – 'pre' (reply_ai_documents) o 'pv' (reply_ai_pv_documents)
    def perform(account_id, file_path, item_id_col, content_cols, mode)
      account = Account.find_by(id: account_id)
      return Rails.logger.warn("BulkImportWorker: account #{account_id} no encontrada") unless account

      file_path = ensure_file_available(file_path)

      model_class = mode == 'pv' ? ReplyAiPvDocument : ReplyAiDocument
      webhook_url = if mode == 'pv'
                      ENV.fetch('N8N_PV_EMBEDDING_WEBHOOK_URL', ENV['N8N_EMBEDDING_WEBHOOK_URL'])
                    else
                      ENV['N8N_EMBEDDING_WEBHOOK_URL']
                    end

      rows = parse_file(file_path)
      imported = 0
      skipped  = 0

      rows.each do |row|
        item_id = row[item_id_col].to_s.strip
        if item_id.blank?
          skipped += 1
          next
        end

        # Armar el contenido concatenando las columnas seleccionadas como "col: valor"
        content = content_cols.filter_map do |col|
          val = row[col].to_s.strip
          "#{col}: #{val}" unless val.blank?
        end.join("\n")

        if content.blank?
          skipped += 1
          next
        end

        doc = model_class.create!(
          account:      account,
          level:        'product',
          reference_id: item_id,
          file_name:    File.basename(file_path),
          content:      content,
          source:       'bulk_import'
        )

        begin
          payload = mode == 'pv' ? { doc_id: doc.id, doc_type: 'pv' } : { doc_id: doc.id }
          RestClient.post(webhook_url, payload.to_json, { content_type: :json })
        rescue StandardError => e
          Rails.logger.error "BulkImportWorker: embedding doc=#{doc.id} mode=#{mode} #{e.class}: #{e.message}"
        end

        imported += 1
      end

      Rails.logger.info "BulkImportWorker: cuenta=#{account_id} mode=#{mode} importados=#{imported} omitidos=#{skipped}"
    ensure
      File.delete(file_path) if file_path.present? && File.exist?(file_path.to_s)
    end

    private

    # El archivo se escribe en el contenedor de la app. En producción el worker
    # corre en otro contenedor, así que si no ve la ruta la pide a la app.
    def ensure_file_available(file_path)
      path = file_path.to_s
      return path if File.exist?(path)

      token = File.basename(path, '.*')
      raise "BulkImportWorker: token de archivo inválido #{token.inspect}" unless token.match?(/\A[0-9a-f]{32}\z/)

      content = fetch_file_from_app(token)
      FileUtils.mkdir_p(File.dirname(path))
      File.binwrite(path, content)
      Rails.logger.info("BulkImportWorker: archivo #{token} descargado desde la app")
      path
    end

    def fetch_file_from_app(token)
      uri = URI.join(internal_app_base, "api/internal/bulk-import/#{token}/file")
      request = Net::HTTP::Get.new(uri)
      request['x-internal-secret'] = internal_api_secret

      http = Net::HTTP.new(uri.host, uri.port)
      http.use_ssl = uri.scheme == 'https'
      http.open_timeout = 10
      http.read_timeout = 60
      response = http.start { |connection| connection.request(request) }

      raise "BulkImportWorker: no se pudo obtener el archivo desde la app (HTTP #{response.code})" unless response.is_a?(Net::HTTPSuccess)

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

    def parse_file(path)
      ext = File.extname(path).downcase

      if ext == '.csv'
        require 'csv'
        sample    = File.binread(path, 4096)
        encoding  = sample.dup.force_encoding('UTF-8').valid_encoding? ? 'BOM|UTF-8' : 'Windows-1252:UTF-8'
        first_line = sample.encode('UTF-8', 'Windows-1252', invalid: :replace, undef: :replace).lines.first.to_s
        col_sep   = first_line.count(';') >= first_line.count(',') ? ';' : ','
        CSV.read(path, headers: true, encoding: encoding, col_sep: col_sep).map(&:to_h)
      else
        require 'roo'
        xlsx  = Roo::Spreadsheet.open(path, extension: ext.delete('.').to_sym)
        sheet = xlsx.sheet(0)
        return [] if sheet.last_row.nil? || sheet.last_row < 2

        headers = sheet.row(1).map { |h| h.to_s.strip }
        (2..sheet.last_row).map do |i|
          headers.zip(sheet.row(i).map { |v| v.to_s }).to_h
        end
      end
    end
  end
end
