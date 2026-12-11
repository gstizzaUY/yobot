class ReplyAiPvDocument < ApplicationRecord
  belongs_to :account
  has_one_attached :file
  has_neighbors :embedding

  # Niveles de jerarquía: global > category > sub > product
  LEVELS = %w[global category sub product].freeze

  STOPWORDS = %w[a al algo como con de del el en es esa este la las lo los mi me para por que se sin su un una y o].freeze

  before_validation :normalize_reference_level

  # Busca los top-N documentos más relevantes para una query, filtrando por cuenta.
  # Primero recupera un pool semántico amplio y después lo reordena por intención,
  # modalidad logística y coincidencia de términos. Así una respuesta aprobada de
  # ME2 no queda fuera del top 5 por un fragmento semánticamente cercano de otra
  # modalidad.
  def self.search_for(account_id:, embedding:, reference_ids: [], limit: 5, query: nil, modality: nil, intent: nil)
    scope = where(account_id: account_id).where.not(embedding: nil)
    scope = scope.where(reference_id: reference_ids.map(&:to_s)) if reference_ids.any?
    candidates = scope.nearest_neighbors(:embedding, embedding, distance: 'cosine')
                      .limit([limit * 4, 20].max)
                      .to_a

    return candidates.first(limit) if query.blank? && modality.blank? && intent.blank?

    terms = query_terms(query)
    modality_key = normalize_modality(modality)
    ranked = candidates.each_with_index.map do |doc, index|
      [relevance_score(doc, index, candidates.size, terms, modality_key, intent.to_s), doc]
    end
    ranked.sort_by { |score, doc| [-score, doc.id] }.first(limit).map(&:last)
  end

  def self.query_terms(query)
    query.to_s.downcase.scan(/[[:alnum:]]+/).uniq.select do |term|
      term.length >= 4 && !STOPWORDS.include?(term)
    end
  end

  def self.normalize_modality(modality)
    value = modality.to_s.downcase
    return 'full' if value.include?('fulfillment') || value == 'full'
    return 'flex' if value.include?('self_service') || value.include?('flex')
    return 'me2' if value.include?('cross_docking') || value == 'me2'
    return 'me1' if value.include?('xd_drop_off') || value.include?('drop_off') || value == 'me1'

    value
  end

  def self.relevance_score(doc, index, total, terms, modality, intent)
    content = doc.content.to_s.downcase
    score = ((total - index).to_f / total) * 10

    if modality.present?
      score += 12 if content.include?(modality)
      score += 4 if modality == 'me2' && content.match?(/demora|retras|no lleg|no recib/)
      score -= 4 if modality == 'me2' && content.match?(/me1|oca|log[ií]stica propia/)
      score -= 3 if modality == 'flex' && content.match?(/me1|oca|log[ií]stica propia/)
    end

    if intent.present?
      score += 3 if intent == 'logistica' && content.match?(/log[ií]stica|env[ií]o|entrega|demora|seguimiento/)
      if intent.to_s == 'soporte'
        score += 8 if doc.level.to_s == 'product'
        score += 5 if doc.level.to_s == 'category'
        score -= 6 if doc.level.to_s == 'global' && content.match?(/log[ií]stica|env[ií]o|entrega|demora|seguimiento|tracking|me1|me2/)
      end
    end

    terms.each do |term|
      score += content.include?(term) ? 1.5 : 0
    end
    score
  end
  private_class_method :relevance_score, :query_terms, :normalize_modality

  private

  def normalize_reference_level
    self.level = 'global' if reference_id.to_s == 'global'
  end
end
