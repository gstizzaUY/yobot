class CreateReplyAiStandardResponses < ActiveRecord::Migration[7.2]
  def change
    create_table :reply_ai_standard_responses do |t|
      t.bigint :account_id, null: false
      t.string :name, null: false
      t.string :intent, null: false
      t.string :modality
      t.string :scenario, null: false
      t.jsonb :conditions, null: false, default: {}
      t.text :content, null: false
      t.boolean :enabled, null: false, default: true
      t.integer :priority, null: false, default: 100
      t.string :source, null: false, default: 'manual'
      t.jsonb :metadata, null: false, default: {}
      t.timestamps
    end

    add_index :reply_ai_standard_responses, %i[account_id name], unique: true
    add_index :reply_ai_standard_responses, %i[account_id enabled priority]
  end
end
