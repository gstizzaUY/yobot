class ReplyAiSimulationSession < ApplicationRecord
  MODES = %w[free scenario].freeze
  STATUSES = %w[active finished error].freeze

  belongs_to :account
  belongs_to :user, optional: true

  has_many :messages,
           -> { order(:created_at) },
           class_name: 'ReplyAiSimulationMessage',
           foreign_key: :simulation_session_id,
           inverse_of: :simulation_session,
           dependent: :destroy

  validates :mode, inclusion: { in: MODES }
  validates :status, inclusion: { in: STATUSES }

  def context_value(key)
    context.to_h[key.to_s]
  end
end
