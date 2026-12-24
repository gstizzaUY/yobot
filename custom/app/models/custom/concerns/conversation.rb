module Custom
  module Concerns
    module Conversation
      extend ActiveSupport::Concern

      TRACKED_ATTRIBUTES = %w[
        status priority assignee_id team_id label_list custom_attributes additional_attributes sla_policy_id
      ].freeze
      INITIAL_ATTRIBUTE_KEYS = %w[pack_id ml_item_id ml_order_id ml_question_id ml_buyer_id type].freeze

      included do
        has_many :reply_ai_conversation_events, class_name: 'ReplyAiConversationEvent', dependent: :delete_all
        after_create_commit :log_reply_ai_conversation_created
        after_update_commit :release_billing_ai_handoff
        after_update_commit :return_postsale_to_ai, if: :postsale_returned_to_reply_agent?
        before_save :assign_human_handoff, if: :human_handoff_label_added?
        after_update_commit :log_reply_ai_conversation_changes
      end

      private

      def log_reply_ai_conversation_created
        ReplyAi::ConversationEventLogger.log!(
          conversation: self,
          category: 'session',
          kind: 'session_started',
          source: 'chatwoot',
          summary: "Conversación iniciada (#{ReplyAi::ConversationEventText.status_label(status)})",
          payload: {
            status: status,
            inbox: inbox&.name,
            contact_name: contact&.name,
            contact_identifier: contact&.identifier,
            labels: label_list,
            additional_attributes: additional_attributes.to_h.slice(*INITIAL_ATTRIBUTE_KEYS)
          }
        )
      rescue StandardError => e
        Rails.logger.warn("[reply_ai][events] session_started falló conversation=#{id}: #{e.class}: #{e.message}")
      end

      def log_reply_ai_conversation_changes
        changes = saved_changes.to_h
        return if (changes.keys & TRACKED_ATTRIBUTES).empty?

        log_reply_ai_status_change(changes['status']) if changes.key?('status')
        log_reply_ai_priority_change(changes['priority']) if changes.key?('priority')
        log_reply_ai_assignee_change(changes['assignee_id']) if changes.key?('assignee_id')
        log_reply_ai_team_change(changes['team_id']) if changes.key?('team_id')
        log_reply_ai_label_changes(changes['label_list']) if changes.key?('label_list')
        if changes.key?('custom_attributes')
          ReplyAi::ConversationEventLogger.log_attribute_changes(self, :custom_attributes, changes['custom_attributes'][0],
                                                                 changes['custom_attributes'][1])
        end
        return unless changes.key?('additional_attributes')

        ReplyAi::ConversationEventLogger.log_attribute_changes(self, :additional_attributes,
                                                               changes['additional_attributes'][0],
                                                               changes['additional_attributes'][1])
      rescue StandardError => e
        Rails.logger.warn("[reply_ai][events] cambios fallaron conversation=#{id}: #{e.class}: #{e.message}")
      end

      def log_reply_ai_status_change(status_change)
        old_status, new_status = Array(status_change).map(&:to_s)
        return if old_status == new_status

        kind, summary = reply_ai_status_event(old_status, new_status)
        ReplyAi::ConversationEventLogger.log!(
          conversation: self,
          category: 'status',
          kind: kind,
          source: 'chatwoot',
          summary: summary,
          payload: {
            from: old_status,
            to: new_status,
            labels: label_list,
            assignee: reply_ai_user_name(assignee_id),
            team: reply_ai_team_name(team_id)
          }
        )
      end

      def reply_ai_status_event(old_status, new_status)
        if new_status == 'resolved'
          ['conversation_resolved', 'Conversación marcada como resuelta']
        elsif old_status == 'resolved'
          ['conversation_reopened', 'Conversación reabierta']
        else
          ['status_changed',
           "Estado cambiado: #{ReplyAi::ConversationEventText.status_label(old_status)} → " \
           "#{ReplyAi::ConversationEventText.status_label(new_status)}"]
        end
      end

      def log_reply_ai_priority_change(priority_change)
        old_priority, new_priority = Array(priority_change).map(&:to_s)
        old_label = ReplyAi::ConversationEventText.priority_label(old_priority)
        new_label = ReplyAi::ConversationEventText.priority_label(new_priority)
        summary = if new_priority.blank?
                    "Prioridad quitada (antes #{old_label})"
                  elsif old_priority.blank?
                    "Prioridad establecida: #{new_label}"
                  else
                    "Prioridad cambiada: #{old_label} → #{new_label}"
                  end

        ReplyAi::ConversationEventLogger.log!(
          conversation: self,
          category: 'status',
          kind: 'priority_changed',
          source: 'chatwoot',
          summary: summary,
          payload: { from: old_priority.presence, to: new_priority.presence }
        )
      end

      def log_reply_ai_assignee_change(assignee_change)
        old_id, new_id = Array(assignee_change)
        return if old_id == new_id

        old_name = reply_ai_user_name(old_id)
        new_name = reply_ai_user_name(new_id)
        kind, summary = reply_ai_assignee_event(old_id, new_id, old_name, new_name)
        ReplyAi::ConversationEventLogger.log!(
          conversation: self,
          category: 'assignment',
          kind: kind,
          source: 'chatwoot',
          summary: summary,
          payload: { from_id: old_id, to_id: new_id, from_name: old_name, to_name: new_name }
        )
      end

      def reply_ai_assignee_event(old_id, new_id, old_name, new_name)
        if new_id.present? && old_id.present?
          ['assignee_reassigned', "Agente reasignado: #{old_name || "##{old_id}"} → #{new_name || "##{new_id}"}"]
        elsif new_id.present?
          ['assignee_assigned', "Agente asignado: #{new_name || "##{new_id}"}"]
        else
          ['assignee_removed', "Agente quitado: #{old_name || "##{old_id}"}"]
        end
      end

      def log_reply_ai_team_change(team_change)
        old_id, new_id = Array(team_change)
        return if old_id == new_id

        old_name = reply_ai_team_name(old_id)
        new_name = reply_ai_team_name(new_id)
        kind, summary = if new_id.present? && old_id.present?
                          ['team_reassigned', "Equipo cambiado: #{old_name || "##{old_id}"} → #{new_name || "##{new_id}"}"]
                        elsif new_id.present?
                          ['team_assigned', "Equipo asignado: #{new_name || "##{new_id}"}"]
                        else
                          ['team_removed', "Equipo quitado: #{old_name || "##{old_id}"}"]
                        end
        ReplyAi::ConversationEventLogger.log!(
          conversation: self,
          category: 'assignment',
          kind: kind,
          source: 'chatwoot',
          summary: summary,
          payload: { from_id: old_id, to_id: new_id, from_name: old_name, to_name: new_name }
        )
      end

      def log_reply_ai_label_changes(label_change)
        previous_labels, current_labels = Array(label_change)
        previous_labels = Array(previous_labels).map(&:to_s)
        current_labels = Array(current_labels).map(&:to_s)
        added = current_labels - previous_labels
        removed = previous_labels - current_labels

        added.each do |label|
          log_reply_ai_label_event(label, 'added', current_labels)
        end
        removed.each do |label|
          log_reply_ai_label_event(label, 'removed', current_labels)
        end
      end

      def log_reply_ai_label_event(label, change, current_labels)
        ReplyAi::ConversationEventLogger.log!(
          conversation: self,
          category: 'label',
          kind: change == 'added' ? 'label_added' : 'label_removed',
          source: 'chatwoot',
          summary: ReplyAi::ConversationEventText.label_summary(label, change),
          payload: { label: label, change: change, labels: current_labels, color: account.labels.find_by(title: label)&.color }
        )
      end

      def reply_ai_user_name(user_id)
        return nil if user_id.blank?

        User.find_by(id: user_id)&.name.presence || "Usuario ##{user_id}"
      rescue StandardError
        "Usuario ##{user_id}"
      end

      def reply_ai_team_name(team_id)
        return nil if team_id.blank?

        Team.find_by(id: team_id)&.name.presence || "Equipo ##{team_id}"
      rescue StandardError
        "Equipo ##{team_id}"
      end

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

      # Derivación a humano (se agrega una etiqueta de atención humana): reparto entre los representantes.
      def human_handoff_label_added?
        previous_labels, current_labels = changes['label_list']
        (Array(current_labels) - Array(previous_labels)).intersect?(ReplyAi::HumanHandoffAssignment::HANDOFF_LABELS)
      end

      def assign_human_handoff
        ReplyAi::HumanHandoffAssignment.new(self).assign
      end

      # Un agente reasigna una post-venta derivada al agente Reply: la venta vuelve a la IA.
      # n8n y Rails no asignan Reply a una derivada (salvo al liberar facturación, que ya
      # vuelve a la IA), así que este cambio viene de una persona.
      def postsale_returned_to_reply_agent?
        saved_change_to_assignee_id? && assignee.present? &&
          assignee.email.casecmp?(ENV.fetch('REPLY_AGENT_EMAIL', 'usuario-reply@replylatam.com')) &&
          additional_attributes.to_h['type'] == 'post-venta' &&
          label_list.intersect?(ReplyAi::HumanHandoffAssignment::HANDOFF_LABELS)
      end

      # Una venta bloqueada (p. ej. reclamo en disputa) no vuelve a la IA: se deja como está.
      def return_postsale_to_ai
        order = billing_handoff_order
        return if order.nil? || order.estado_conversacion == 'bloqueada'

        order.update!(estado_conversacion: 'activa', handoff_reason: nil) if order.estado_conversacion == 'needs_human'
        update!(label_list: label_list - ReplyAi::HumanHandoffAssignment::HANDOFF_LABELS)
      end

      def billing_handoff_order
        order = account.meli_orders.find_by(cw_conversation_id: display_id.to_s)
        return order if order

        pack_id = additional_attributes.to_h['pack_id'].to_s
        return if pack_id.blank?

        account.meli_orders.find_by(pack_id: pack_id)
      end

      # La conversación vuelve a la IA: agente Reply con el equipo Post-Venta.
      def restore_billing_assignment
        reply_agent = account.users.find_by(email: ENV.fetch('REPLY_AGENT_EMAIL', 'usuario-reply@replylatam.com'))
        update!(team: account.teams.find_by('LOWER(name) = ?', 'post-venta'), assignee: reply_agent)
      rescue StandardError => e
        Rails.logger.error("[billing_ai_handoff] conversation=#{id} release failed: #{e.class}: #{e.message}")
      end
    end
  end
end
