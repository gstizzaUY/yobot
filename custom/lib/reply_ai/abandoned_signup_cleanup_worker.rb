# Borra los registros abandonados de /signup: cuentas marcadas con
# custom_attributes.signup.source = 'landing' que, pasado el plazo, nunca conectaron
# Mercado Libre ni tuvieron conversaciones (bots o registros sin terminar).
# También borra al usuario del registro si no pertenece a ninguna otra cuenta.
# Nunca toca cuentas sin esa marca (anteriores, bridge o internas).
class ReplyAi::AbandonedSignupCleanupWorker
  include Sidekiq::Worker
  sidekiq_options queue: 'low', retry: 1

  def perform
    cutoff = ENV.fetch('REPLY_AI_ABANDONED_SIGNUP_DAYS', '7').to_i.days.ago
    Account.where(created_at: ...cutoff).find_each do |account|
      next unless abandoned_signup?(account)

      user = User.find_by(id: account.custom_attributes.dig('signup', 'user_id'))
      user = nil unless user&.account_ids == [account.id]
      Rails.logger.info "[reply_ai][signup] borrando registro abandonado cuenta=#{account.id} usuario=#{user&.id}"
      DeleteObjectJob.perform_later(account)
      DeleteObjectJob.perform_later(user) if user
    end
  end

  private

  def abandoned_signup?(account)
    account.custom_attributes.to_h.dig('signup', 'source') == 'landing' &&
      !account.meli_credentials.exists? &&
      !account.conversations.exists?
  end
end
