class ReplyAi::StandardResponseResolver
  # Resuelve respuestas predefinidas de post-venta de forma determinística.
  # La derivación silenciosa siempre tiene prioridad sobre cualquier respuesta.
  DISPATCHED_STATUSES = %w[shipped in_transit out_for_delivery].freeze

  def initialize(account:, intent:, message:, context:)
    @account = account
    @intent = normalize(intent)
    @message = normalize(message)
    @context = context.to_h.with_indifferent_access
  end

  def perform
    return nil if handoff_required?
    return nil if @intent.blank?

    candidates
      .select { |response| matches?(response) }
      .min_by { |response| [response.priority, -specificity(response), -response.updated_at.to_i] }
  end

  private

  def candidates
    @account.reply_ai_standard_responses.enabled.where(intent: @intent).to_a
  end

  def handoff_required?
    ActiveModel::Type::Boolean.new.cast(@context[:logistics_handoff_required])
  end

  def matches?(response)
    return false unless modality_matches?(response)

    conditions = response.conditions_hash.with_indifferent_access
    return false unless status_matches?(conditions, :eta_status, @context[:eta_status])
    return false unless status_matches?(conditions, :shipment_status, @context[:shipment_status])
    return false if terms_present?(conditions[:query_any]) && terms_present?(conditions[:query_any]).none? { |term| @message.include?(term) }
    return false if terms_present?(conditions[:query_all]).any? && !terms_present?(conditions[:query_all]).all? { |term| @message.include?(term) }

    terms_present?(conditions[:exclude_any]).none? { |term| @message.include?(term) }
  end

  def modality_matches?(response)
    response_modality = normalize(response.modality)
    return true if response_modality.blank?

    response_modality == normalize(@context[:shipping_modality] || @context[:modality])
  end

  def status_matches?(conditions, key, value)
    expected = terms_present?(conditions[key])
    return true if expected.empty?

    expected.include?(normalize(value))
  end

  def terms_present?(value)
    Array(value).map { |term| normalize(term) }.reject(&:blank?)
  end

  def specificity(response)
    conditions = response.conditions_hash.with_indifferent_access
    score = 0
    score += 2 if response.modality.present?
    score += 1 if Array(conditions[:query_any]).any?
    score += 1 if Array(conditions[:eta_status]).any?
    score += 1 if Array(conditions[:shipment_status]).any?
    score
  end

  def normalize(value)
    value.to_s.unicode_normalize(:nfd).gsub(/\p{Mn}/, '').strip.downcase
  end
end
