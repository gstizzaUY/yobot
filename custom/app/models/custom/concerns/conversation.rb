module Custom
  module Concerns
    module Conversation
      extend ActiveSupport::Concern

      included do
        after_update_commit :release_billing_ai_handoff
      end

      private

      def release_billing_ai_handoff
        return unless saved_change_to_status? && resolved?

        order = billing_handoff_order
        return unless order
        return unless order.handoff_reason == 'facturacion'

        # La resolución es la liberación: la próxima consulta del comprador
        # vuelve a entrar por el flujo normal de la IA.
        order.update_columns(estado_conversacion: 'activa', handoff_reason: nil)

        labels = label_list
        update!(label_list: labels - ['atencion-humana']) if labels.include?('atencion-humana')

        restore_billing_assignment
      end

      def billing_handoff_order
        order = account.meli_orders.find_by(cw_conversation_id: display_id.to_s)
        return order if order

        pack_id = additional_attributes.to_h['pack_id'].to_s
        return if pack_id.blank?

        account.meli_orders.find_by(pack_id: pack_id)
      end

      def restore_billing_assignment
        team = account.teams.find_by('name ILIKE ?', '%Post-Venta%')
        reply_agent = account.users.find_by(email: ENV.fetch('REPLY_AGENT_EMAIL', 'usuario-reply@replylatam.com'))

        update!(team: team) if team && team_id != team.id

        return unless reply_agent && assignee_id != reply_agent.id

        Conversations::AssignmentService.new(conversation: self, assignee_id: reply_agent.id).perform
      rescue StandardError => e
        Rails.logger.error("[billing_ai_handoff] conversation=#{id} release failed: #{e.class}: #{e.message}")
      end
    end
  end
end
