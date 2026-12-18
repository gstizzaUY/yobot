class ReplyAiConversationEvent < ApplicationRecord
  CATEGORIES = %w[session message bot decision variable assignment label status handoff claim system error].freeze
  SOURCES = %w[chatwoot reply_ai n8n bridge agent system].freeze

  belongs_to :account
  belongs_to :conversation

  validates :category, presence: true, inclusion: { in: CATEGORIES }
  validates :kind, presence: true
  validates :source, presence: true, inclusion: { in: SOURCES }
  validates :summary, presence: true
  validates :occurred_at, presence: true

  scope :timeline, -> { order(occurred_at: :asc, id: :asc) }
  scope :visible_in_panel, -> { where.not(kind: 'variables_snapshot') }
end
