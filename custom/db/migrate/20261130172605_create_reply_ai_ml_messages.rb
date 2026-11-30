class CreateReplyAiMlMessages < ActiveRecord::Migration[7.1]
  def change
    create_table :reply_ai_ml_messages do |t|
      t.bigint  :account_id, null: false
      t.bigint  :conversation_id, null: false
      t.bigint  :message_id
      t.string  :ml_message_id, null: false
      t.datetime :ml_message_date
      t.string  :sender_ml_user_id
      t.string  :direction, null: false, default: 'seller'
      t.string  :sync_status, null: false, default: 'pending'
      t.string  :attachment_status, null: false, default: 'none'
      t.text    :error_message
      t.jsonb   :metadata, null: false, default: {}
      t.timestamps
    end

    add_index :reply_ai_ml_messages, [:account_id, :ml_message_id], unique: true
    add_index :reply_ai_ml_messages, :conversation_id
    add_index :reply_ai_ml_messages, :message_id
  end
end
