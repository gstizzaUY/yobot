class ReplyAiSimulationMessage < ApplicationRecord
  ROLES = %w[buyer representative assistant system].freeze

  belongs_to :simulation_session,
             class_name: 'ReplyAiSimulationSession',
             foreign_key: :simulation_session_id,
             inverse_of: :messages

  has_many :attachments,
           class_name: 'ReplyAiSimulationAttachment',
           foreign_key: :simulation_message_id,
           inverse_of: :simulation_message,
           dependent: :destroy

  validates :role, inclusion: { in: ROLES }
end
