# config/initializers/reply_ai_account_associations.rb
# Extiende Account con las asociaciones Reply-AI sin tocar el modelo core.

Rails.application.config.to_prepare do
  Account.class_eval do
    has_many :meli_products,    dependent: :destroy, class_name: 'MeliProduct'
    has_many :meli_categories,  dependent: :destroy, class_name: 'MeliCategory'
    has_many :meli_credentials, dependent: :destroy, class_name: 'MeliCredential'
    has_many :meli_orders,      dependent: :destroy, class_name: 'MeliOrder'
    has_many :meli_official_stores, dependent: :destroy, class_name: 'MeliOfficialStore'
    has_many :reply_ai_documents,    dependent: :destroy, class_name: 'ReplyAiDocument'
    has_many :reply_ai_pv_documents, dependent: :destroy, class_name: 'ReplyAiPvDocument'
    has_many :reply_ai_ml_messages,  dependent: :destroy, class_name: 'ReplyAiMlMessage'
    has_many :reply_ai_simulation_sessions, dependent: :destroy, class_name: 'ReplyAiSimulationSession'
    has_many :reply_ai_standard_responses, dependent: :destroy, class_name: 'ReplyAiStandardResponse'
    has_many :meli_claims,           dependent: :destroy, class_name: 'MeliClaim'
    has_many :reply_ai_conversation_events, dependent: :delete_all, class_name: 'ReplyAiConversationEvent'
  end
end
