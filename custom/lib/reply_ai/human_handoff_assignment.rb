# Reparte entre los representantes las conversaciones que la IA deriva a un humano.
#
# Mientras atiende la IA, la conversación está asignada al usuario Reply con el equipo de su
# bandeja (Pre-Venta en pre-venta; Post-Venta en post-venta y reclamos). Al derivar se asigna
# un agente del equipo elegido por turnos entre los que están en línea, con el round-robin de
# Chatwoot. Si no hay nadie en línea, la conversación queda sin asignar para que la tome el
# primero que entre.
#
# No toca conversaciones que ya tienen un agente humano ni las del simulador. El usuario Reply
# es miembro de los equipos (Chatwoot exige que el agente asignado lo sea) pero es genérico,
# no un representante: queda fuera del reparto.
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
    @conversation.assignee.present? && @conversation.assignee != reply_agent
  end

  def handoff_team
    name = @conversation.inbox.name.to_s.match?(/pre-venta/i) ? 'pre-venta' : 'post-venta'
    @conversation.account.teams.find_by('LOWER(name) = ?', name)
  end

  def round_robin_agent(team)
    allowed_agent_ids = (@conversation.inbox.member_ids_with_assignment_capacity & team.members.ids) - [reply_agent&.id]
    AutoAssignment::AgentAssignmentService.new(conversation: @conversation, allowed_agent_ids: allowed_agent_ids).find_assignee
  end

  def reply_agent
    @reply_agent ||= User.from_email(ENV.fetch('REPLY_AGENT_EMAIL', 'usuario-reply@replylatam.com'))
  end
end
