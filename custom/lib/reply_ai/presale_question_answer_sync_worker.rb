class ReplyAi::PresaleQuestionAnswerSyncWorker
  include Sidekiq::Worker
  sidekiq_options queue: 'low', retry: 1

  MAX_CONVERSATIONS = 200
  LOOKBACK = 14.days

  def perform
    questions = MeliQuestion.where(status: 'processing')
                            .where.not(cw_conversation_id: nil)
                            .where('created_at > ?', LOOKBACK.ago)
                            .order(created_at: :desc)
                            .limit(MAX_CONVERSATIONS)
                            .to_a

    questions.each do |question|
      account = Account.find_by(id: question.account_id)
      next unless account

      begin
        result = ReplyAi::PresaleQuestionAnswerSync.perform(account: account, question_id: question.question_id)
        unless result.skipped?
          Rails.logger.info(
            "[PresaleQuestionAnswerSyncWorker] cuenta=#{account.id} pregunta=#{question.question_id} " \
            "resultado=#{result.to_h.inspect}"
          )
        end
      rescue StandardError => e
        Rails.logger.error "[PresaleQuestionAnswerSyncWorker] cuenta=#{question.account_id} pregunta=#{question.question_id}: #{e.class} #{e.message}"
      end
    end
  end
end
