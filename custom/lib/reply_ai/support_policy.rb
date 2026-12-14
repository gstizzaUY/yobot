class ReplyAi::SupportPolicy
  def initialize(account:, intent:, message:, context:, standard_response: nil)
    @account = account
    @intent = intent.to_s.downcase
    @message = message.to_s
    @context = context.to_h.with_indifferent_access
    @standard_response = standard_response
  end

  def perform
    return { handoff: false } unless @intent == 'soporte'

    product = @account.meli_products.find_by(meli_item_id: @context[:item_id].to_s)
    brand = (@context[:brand].presence || product&.brand).to_s
    knowledge = ReplyAi::ProductKnowledge.new(
      account: @account,
      product: product,
      selected_documents: @context[:rag_documents] || []
    ).perform
    normalized_message = @message.unicode_normalize(:nfd).gsub(/\p{Mn}/, '').downcase
    warranty = normalized_message.match?(/garantia|falla|defecto|reclamo/)
    technical = normalized_message.match?(/cuid|uso|mantenimiento|lav|limpi|mancha|armado|patas|sommier|instruccion|material|firmeza|ruido|olor|humedad|garantia/)
    human_request = normalized_message.match?(/hablar con (una )?persona|representante|humano|operador|agente|persona real/)
    compatibility = ReplyAi::ProductCompatibility.new(product: product, message: @message).perform

    if human_request
      return result(handoff: true, reason: 'solicitud_humano', brand: brand, knowledge: knowledge, warranty: warranty, technical: technical, compatibility: compatibility)
    end

    if compatibility[:incompatible]
      return result(handoff: true, reason: 'producto_incompatible', brand: brand, knowledge: knowledge, warranty: warranty, technical: technical, compatibility: compatibility)
    end

    if normalized_brand(brand) == 'serta' && warranty
      return result(handoff: true, reason: 'garantia_serta', brand: brand, knowledge: knowledge, warranty: warranty, compatibility: compatibility)
    end

    if technical && @standard_response.blank? && !knowledge[:specific_selected]
      return result(handoff: true, reason: 'sin_conocimiento_tecnico', brand: brand, knowledge: knowledge, warranty: warranty, compatibility: compatibility)
    end

    result(handoff: false, brand: brand, knowledge: knowledge, warranty: warranty, technical: technical, compatibility: compatibility)
  end

  private

  def result(handoff:, brand:, knowledge:, warranty:, reason: nil, technical: false, compatibility: nil)
    {
      handoff: handoff,
      handoff_reason: reason,
      brand: brand,
      warranty: warranty,
      technical: technical,
      knowledge: knowledge,
      compatibility: compatibility
    }
  end

  def normalized_brand(value)
    value.to_s.unicode_normalize(:nfd).gsub(/\p{Mn}/, '').strip.downcase
  end
end
