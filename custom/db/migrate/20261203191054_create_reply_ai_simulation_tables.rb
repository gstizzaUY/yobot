class CreateReplyAiSimulationTables < ActiveRecord::Migration[7.2]
  def change
    create_table :reply_ai_simulation_sessions do |t|
      t.bigint :account_id, null: false
      t.bigint :user_id
      t.string :mode, null: false, default: 'free'
      t.string :scenario_key
      t.string :status, null: false, default: 'active'
      t.jsonb :context, null: false, default: {}
      t.jsonb :config_snapshot, null: false, default: {}
      t.string :n8n_execution_id
      t.text :last_error
      t.timestamps
    end
    add_index :reply_ai_simulation_sessions, :account_id
    add_index :reply_ai_simulation_sessions, %i[account_id created_at]

    create_table :reply_ai_simulation_messages do |t|
      t.bigint :simulation_session_id, null: false
      t.string :role, null: false
      t.text :content
      t.jsonb :metadata, null: false, default: {}
      t.timestamps
    end
    add_index :reply_ai_simulation_messages, :simulation_session_id

    create_table :reply_ai_simulation_attachments do |t|
      t.bigint :simulation_message_id, null: false
      t.string :file_name
      t.string :content_type
      t.bigint :byte_size
      t.string :kind
      t.timestamps
    end
    add_index :reply_ai_simulation_attachments, :simulation_message_id
  end
end
