class ReplyAiMlMessage < ApplicationRecord
  SYNC_STATUSES = %w[pending synced existing failed].freeze
  ATTACHMENT_STATUSES = %w[none synced partial failed].freeze

  belongs_to :account
  belongs_to :conversation
  belongs_to :message, class_name: 'Message', optional: true

  validates :ml_message_id, presence: true, uniqueness: { scope: :account_id }
  validates :sync_status, inclusion: { in: SYNC_STATUSES }
  validates :attachment_status, inclusion: { in: ATTACHMENT_STATUSES }
end
