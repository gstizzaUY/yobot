module ReplyAi
  class DocumentTextExtractor
    TIKA_TIMEOUT = 120

    class ExtractionError < StandardError; end

    def self.extract(bytes, content_type:)
      return decode_text(bytes) if content_type.to_s.start_with?('text/plain')

      errors = []
      tika_candidates.each do |base_url|
        begin
          return extract_with_tika(base_url, bytes, content_type)
        rescue StandardError => e
          errors << "#{base_url}: #{e.class}: #{e.message}"
          Rails.logger.warn("[DocumentTextExtractor] Tika failed at #{base_url}: #{e.class}: #{e.message}")
        end
      end

      raise ExtractionError, "No se pudo extraer el texto con Tika (#{errors.join(' | ')})"
    end

    def self.decode_text(bytes)
      candidate = bytes.dup.force_encoding('UTF-8')
      return candidate if candidate.valid_encoding?

      bytes.encode('UTF-8', 'Windows-1252', invalid: :replace, undef: :replace, replace: '')
    end

    def self.extract_with_tika(base_url, bytes, content_type)
      uri = URI.parse("#{base_url.chomp('/')}/tika")
      request = Net::HTTP::Put.new(uri)
      request['Accept'] = 'text/plain; charset=utf-8'
      request['Content-Type'] = content_type.presence || 'application/octet-stream'
      request.body = bytes

      http = Net::HTTP.new(uri.host, uri.port)
      http.use_ssl = uri.scheme == 'https'
      http.open_timeout = 10
      http.read_timeout = TIKA_TIMEOUT
      response = http.start { |connection| connection.request(request) }

      raise ExtractionError, "Tika respondió HTTP #{response.code}" unless response.is_a?(Net::HTTPSuccess)

      decode_text(response.body.to_s)
    end
    private_class_method :decode_text, :extract_with_tika

    def self.tika_candidates
      urls = [ENV['TIKA_URL'].presence]
      urls << 'http://yobot_cw_tika:9998' if Rails.env.production?
      urls << 'http://localhost:9998'
      urls.compact.uniq
    end
    private_class_method :tika_candidates
  end
end
