# Reparte entre los representantes las conversaciones que la IA deriva a un humano.
#
# Mientras atiende la IA, la conversación queda asignada al usuario Reply y sin equipo.
# Al derivar se asigna el equipo de la bandeja (Pre-Venta en la bandeja de pre-venta;
# Post-Venta en post-venta y reclamos) y un agente del equipo elegido por turnos entre
# los que están en línea, con el round-robin de Chatwoot. Si no hay nadie en línea, la
# conversación queda sin asignar para que la tome el primero que entre.
#
# No toca conversaciones que ya tienen un agente humano ni las del simulador. El usuario
# Reply no debe ser miembro de los equipos: es un usuario genérico, no un representante.
class ReplyAi::HumanHandoffAssignment
  HANDOFF_LABELS = %w[atencion-humana esperando_respuesta_manual].freeze
  SIMULATION_PACK_PREFIX = 'SIM-'.freeze

  def initialize(conversation)
    @conversation = conversation
  end

  # Fija equipo y agente en la conversación sin guardarla: se llama desde su before_save, así
  # la derivación se guarda en un solo cambio (una actividad y una notificación de asignación).
  def assign
    return if simulation? || assigned_to_human?

    team = handoff_team
    return unless team

    @conversation.team = team
    @conversation.assignee = team.allow_auto_assign ? round_robin_agent(team) : nil
  end

  private

  def simulation?
    attributes = @conversation.additional_attributes.to_h
    attributes['pack_id'].to_s.start_with?(SIMULATION_PACK_PREFIX) || attributes['simulation_session_id'].present?
  end

  def assigned_to_human?
    assignee = @conversation.assignee
    assignee.present? && assignee.email.to_s.casecmp(reply_agent_email).nonzero?
  end

  def handoff_team
    name = @conversation.inbox.name.to_s.match?(/pre-venta/i) ? 'pre-venta' : 'post-venta'
    @conversation.account.teams.find_by('LOWER(name) = ?', name)
  end

  def round_robin_agent(team)
    allowed_agent_ids = @conversation.inbox.member_ids_with_assignment_capacity & team.members.ids
    AutoAssignment::AgentAssignmentService.new(conversation: @conversation, allowed_agent_ids: allowed_agent_ids).find_assignee
  end

  def reply_agent_email
    ENV.fetch('REPLY_AGENT_EMAIL', 'usuario-reply@replylatam.com')
  end
end
