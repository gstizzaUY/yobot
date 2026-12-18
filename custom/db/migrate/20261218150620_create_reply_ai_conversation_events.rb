class CreateReplyAiConversationEvents < ActiveRecord::Migration[7.2]
  def change
    create_table :reply_ai_conversation_events do |t|
      t.bigint :account_id, null: false
      t.bigint :conversation_id, null: false
      t.datetime :occurred_at, null: false, default: -> { 'CURRENT_TIMESTAMP' }
      t.string :category, null: false
      t.string :kind, null: false
      t.string :source, null: false, default: 'reply_ai'
      t.string :actor_name
      t.string :actor_type
      t.string :group_key
      t.string :dedupe_key
      t.text :summary, null: false
      t.jsonb :payload, null: false, default: {}

      t.timestamps
    end

    add_index :reply_ai_conversation_events, [:conversation_id, :occurred_at, :id],
              name: 'idx_reply_ai_conv_events_timeline'
    add_index :reply_ai_conversation_events, [:account_id, :conversation_id, :occurred_at],
              name: 'idx_reply_ai_conv_events_account_timeline'
    add_index :reply_ai_conversation_events, [:account_id, :dedupe_key], unique: true,
              where: 'dedupe_key IS NOT NULL', name: 'idx_reply_ai_conv_events_dedupe'
    add_index :reply_ai_conversation_events, [:account_id, :kind, :occurred_at],
              name: 'idx_reply_ai_conv_events_kind'
  end
end
