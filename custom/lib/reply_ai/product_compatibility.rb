class ReplyAi::ProductCompatibility
  FAMILIES = {
    'sommier' => /sommier|base|patas|tablas|armado|estructura/,
    'colchon' => /colch|resorte|espuma|firmeza/,
    'almohada' => /almohada/,
    'funda' => /funda|protector/
  }.freeze

  def initialize(product:, message:)
    @product = product
    @message = normalize(message)
  end

  def perform
    purchased_families = families_for(@product&.title)
    requested_family = family_for(@message)
    incompatible = purchased_families.any? && requested_family.present? && !purchased_families.include?(requested_family)

    {
      purchased_families: purchased_families,
      requested_family: requested_family,
      incompatible: incompatible
    }
  end

  private

  def families_for(text)
    normalized = normalize(text)
    FAMILIES.select { |_family, pattern| normalized.match?(pattern) }.keys
  end

  def family_for(text)
    families_for(text).first
  end

  def normalize(value)
    value.to_s.unicode_normalize(:nfd).gsub(/\p{Mn}/, '').downcase
  end
end
