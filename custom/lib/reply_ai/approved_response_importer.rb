class ReplyAi::ApprovedResponseImporter
  # Importa secciones "Respuesta aprobada..." de los documentos de post-venta
  # como respuestas predefinidas editables. Las importa desactivadas para que el
  # seller las revise y active explícitamente.
  HEADING = /\A[#]{0,6}\s*\**\s*respuesta aprobada\b/i
  SALUTATION = /(saludos|atentamente)\s*[.!]?\z/i
  DISPATCHED_STATUSES = %w[shipped in_transit out_for_delivery].freeze

  def initialize(account)
    @account = account
  end

  def perform
    stats = { created: 0, updated: 0, skipped: 0 }
    @account.reply_ai_pv_documents.where(source_doc_id: nil).where.not(content: nil).find_each do |document|
      extract_sections(document.content).each do |section|
        import_section(document, section, stats)
      end
    end
    stats
  end

  private

  def extract_sections(content)
    lines = content.to_s.lines.map(&:strip).reject(&:blank?)
    sections = []

    lines.each_with_index do |line, index|
      next unless line.match?(HEADING)

      body = collect_body(lines, index + 1)
      next if body.blank?

      title = line.sub(/\A[#]{0,6}\s*\**\s*/, '').delete_suffix('**').strip
      sections << { title: title, content: body }
    end

    sections
  end

  def collect_body(lines, start_index)
    body = []
    started = false

    lines[start_index, 20].to_a.each do |line|
      break if line.match?(HEADING)

      greeting = line.match?(/\A(?:¡?hola\b|buenas\b|buen d[ií]a\b|estimad[oa]\b)/i)
      unless started
        next if !greeting && line.match?(/\A(aplica|no requiere|no autoriza|esta respuesta|la respuesta)\b/i)
        break if !greeting && line.match?(/\A(la fecha|si |cuando |no se )\b/i)

        started = true
      end

      body << line
      break if line.match?(SALUTATION)
    end

    body.join("\n").strip
  end

  def import_section(document, section, stats)
    existing = @account.reply_ai_standard_responses.find_by(name: section[:title])

    if existing && existing.source != 'imported_document'
      stats[:skipped] += 1
      return
    end

    response = existing || @account.reply_ai_standard_responses.new(
      name: section[:title],
      source: 'imported_document',
      enabled: false,
      priority: 100
    )
    response.assign_attributes(
      intent: 'logistica',
      modality: modality_for(section[:title]),
      scenario: scenario_for(section[:title]),
      conditions: conditions_for(section[:title]),
      content: section[:content],
      metadata: { 'source_doc_id' => document.id, 'source_file_name' => document.file_name }
    )

    response.save!
    existing ? stats[:updated] += 1 : stats[:created] += 1
  rescue ActiveRecord::RecordInvalid => e
    Rails.logger.warn("[ApprovedResponseImporter] #{section[:title]} no importada: #{e.message}")
    stats[:skipped] += 1
  end

  def modality_for(title)
    return 'ME1' if title.match?(/\bme1\b/i)
    return 'ME2' if title.match?(/\bme2\b/i)
    return 'Full' if title.match?(/\bfull\b/i)
    return 'Flex' if title.match?(/\bflex\b/i)

    'Colecta' if title.match?(/\bcolecta\b/i)
  end

  def scenario_for(title)
    normalized = title.unicode_normalize(:nfd).gsub(/\p{Mn}/, '').downcase
    return 'delay' if normalized.match?(/demora|retras/)
    return 'home_access' if normalized.match?(/domicilio|escalera|ascensor|ingreso|vivienda/)
    return 'return' if normalized.match?(/devoluc|reembolso/)
    return 'warranty' if normalized.match?(/garant/)
    return 'schedule' if normalized.match?(/horario|franja/)
    return 'tracking' if normalized.match?(/seguimiento|tracking/)

    'general'
  end

  def conditions_for(title)
    case scenario_for(title)
    when 'delay'
      {
        'eta_status' => ['vencida'],
        'shipment_status' => DISPATCHED_STATUSES,
        'query_any' => ['demora', 'demorado', 'retras', 'no lo recib', 'no recibi',
                        'todavia no', 'aun no', 'que paso', 'tenia que llegar',
                        'paso la fecha', 'vencid'],
        'exclude_any' => ['seguimiento', 'tracking', 'fecha exacta', 'cuando llega',
                          'cambio de fecha', 'reprogramar', 'reagendar']
      }
    when 'home_access'
      { 'query_any' => ['subir', 'ingreso', 'entrar', 'escalera', 'ascensor',
                        'domicilio', 'vivienda', 'departamento', 'puerta'] }
    else
      {}
    end
  end
end
