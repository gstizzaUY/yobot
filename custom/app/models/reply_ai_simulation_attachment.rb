class ReplyAiSimulationAttachment < ApplicationRecord
  belongs_to :simulation_message,
             class_name: 'ReplyAiSimulationMessage',
             foreign_key: :simulation_message_id,
             inverse_of: :attachments

  has_one_attached :file
end
