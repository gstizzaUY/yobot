class ReplyAiStandardResponse < ApplicationRecord
  belongs_to :account

  INTENTS = %w[logistica soporte facturacion reclamo cierre].freeze
  SCENARIOS = %w[delay home_access tracking reschedule return warranty schedule general other].freeze
  SOURCES = %w[manual imported_document].freeze
  MODALITIES = ['', 'ME1', 'ME2', 'Full', 'Flex', 'Colecta'].freeze

  validates :name, :intent, :scenario, :content, presence: true
  validates :name, uniqueness: { scope: :account_id }
  validates :intent, inclusion: { in: INTENTS }
  validates :scenario, inclusion: { in: SCENARIOS }
  validates :source, inclusion: { in: SOURCES }
  validates :priority, numericality: { only_integer: true, greater_than_or_equal_to: 0 }
  validates :content, length: { maximum: 4000 }
  validate :conditions_must_be_a_hash
  validate :modality_must_be_supported

  before_validation :normalize_fields

  scope :enabled, -> { where(enabled: true) }
  scope :ordered, -> { order(:priority, :created_at) }

  def self.split_terms(value)
    value.to_s.split(',').map(&:strip).reject(&:blank?).uniq
  end

  def self.normalize_modality(value)
    case value.to_s.strip.downcase
    when 'me1' then 'ME1'
    when 'me2' then 'ME2'
    when 'full' then 'Full'
    when 'flex' then 'Flex'
    when 'colecta', 'colecta/retiro' then 'Colecta'
    else value.to_s.strip
    end
  end

  def conditions_hash
    conditions.is_a?(Hash) ? conditions : {}
  end

  private

  def normalize_fields
    self.name = name.to_s.strip
    self.intent = intent.to_s.strip.downcase
    self.scenario = scenario.to_s.strip.downcase
    self.modality = self.class.normalize_modality(modality)
    self.source = source.presence || 'manual'
  end

  def conditions_must_be_a_hash
    errors.add(:conditions, 'debe ser un objeto JSON') unless conditions.is_a?(Hash)
  end

  def modality_must_be_supported
    errors.add(:modality, 'no es una modalidad válida') unless MODALITIES.include?(modality.to_s)
  end
end
