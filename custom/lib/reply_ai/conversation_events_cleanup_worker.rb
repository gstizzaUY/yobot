module ReplyAi
  # Purga eventos viejos del log de conversación según retención configurable.
  class ConversationEventsCleanupWorker
    include Sidekiq::Worker
    sidekiq_options queue: 'low', retry: 3

    def perform(retention_days = nil)
      days = retention_days.presence || ENV.fetch('REPLY_AI_EVENT_RETENTION_DAYS', '180')
      cutoff = days.to_i.days.ago
      deleted = ReplyAiConversationEvent.where('occurred_at < ?', cutoff).delete_all
      Rails.logger.info "[reply_ai][events] cleanup eliminó #{deleted} eventos anteriores a #{cutoff.iso8601}"
      deleted
    end
  end
end
