require 'json'
require 'rest-client'
require 'securerandom'
require 'uri'

# Ejecuta el workflow real de n8n en modo simulación y lee la respuesta
# desde la conversación de prueba que el propio workflow crea en Chatwoot.
class ReplyAi::PostSaleSimulation::N8nRunner < ReplyAi::PostSaleSimulation::Runner
  POLL_INTERVAL = 0.5

  def perform
    pack_id = simulation_pack
    request_id = "sim-#{@session.id}-#{@message.id}-#{SecureRandom.hex(4)}"
    started_at = Time.current

    ensure_simulation_order
    initial_order_state = @simulation_order.reload.estado_conversacion
    @initial_order_state = initial_order_state
    post_to_n8n(pack_id: pack_id, request_id: request_id)
    conversation = wait_for_conversation(pack_id)
    answer_message = wait_for_answer(conversation, started_at)

    labels = conversation.reload.label_list
    state = @simulation_order&.reload&.estado_conversacion
    handoff_reason = @simulation_order&.reload&.handoff_reason
    n8n_intent = answer_message&.content_attributes&.dig('n8n_intent').presence
    intent = if n8n_intent.present?
               n8n_intent.to_s
             elsif labels.include?('facturacion')
               'facturacion'
             else
               detect_intent(@message.content.to_s)
             end
    route = route_for(labels, intent, state, handoff_reason)
    route['already_handoff'] = initial_order_state == 'needs_human'
    if route['already_handoff'] && answer_message.nil?
      route = route.merge('decision' => 'derivacion_existente', 'reason' => handoff_reason.presence || 'derivacion_existente')
    end
    close_without_reply = answer_message.nil? && intent == 'cierre' &&
                          @simulation_order&.close_response_count.to_i >= 2 &&
                          state != 'needs_human' && !labels.include?('atencion-humana')
    courtesy_close = answer_message.nil? && state == 'cerrada' && initial_order_state != 'cerrada'
    if courtesy_close
      route = route.merge(
        'decision' => 'cierre_cortesia',
        'ai_responds' => false,
        'human_handoff' => false,
        'already_handoff' => false,
        'reason' => 'cortesia'
      )
    end
    if close_without_reply
      route = route.merge(
        'decision' => 'cierre_sin_respuesta',
        'ai_responds' => false,
        'human_handoff' => false,
        'already_handoff' => false,
        'reason' => 'close_limit'
      )
    end
    docs = safe_rag_documents
    @current_answer_message = answer_message
    presentation = if answer_message
                     {
                       'kind' => answer_message.private ? 'internal_note' : 'outgoing',
                       'private' => answer_message.private,
                       'message_type' => answer_message.message_type
                     }
                   elsif close_without_reply || courtesy_close
                     { 'kind' => 'internal_note', 'private' => true }
                   else
                     { 'kind' => 'handoff', 'private' => false }
                   end
    fallback_answer = if courtesy_close
                        'La conversación se cerró por un mensaje de cortesía del comprador; no se envió respuesta.'
                      elsif close_without_reply
                        'La conversación se cerró sin generar un mensaje saliente.'
                      elsif route['already_handoff']
                        'La conversación ya estaba derivada a una persona. No se generó una nueva acción.'
                      else
                        'La IA derivó la conversación a una persona.'
                      end

    {
      'answer' => answer_message&.content.presence || fallback_answer,
      'intent' => intent,
      'sentiment' => detect_sentiment(@message.content.to_s),
      'route' => route,
      'rag_docs' => docs.map { |doc| document_trace(doc) },
      'actions' => actions_for(route, intent),
      'presentation' => presentation,
      'engine' => 'n8n',
      'n8n_context' => n8n_context(answer_message),
      'sale' => sale_context&.summary,
      'n8n' => {
        'pack_id' => pack_id,
        'request_id' => request_id,
        'conversation_id' => conversation.id,
        'conversation_display_id' => conversation.display_id,
        'answer_message_id' => answer_message&.id
      }
    }.tap do |result|
      result['outbound'] = {
        'mercadolibre' => 0,
        'yobot' => 0,
        'chatwoot' => answer_message ? 1 : 0
      }
    end
  end

  private

  def wait_timeout
    @wait_timeout ||= begin
      configured = @session.config_snapshot.to_h.dig('delay', 'seconds').to_i
      [configured + 30, 30].max
    end
  end

  def simulation_pack
    @simulation_pack ||= "SIM-#{@session.account_id}-#{@session.id}"
  end

  def simulation_sale
    return @simulation_sale if defined?(@simulation_sale)

    @simulation_sale = if context['sale_id'].present?
                         @account.meli_orders.find_by(id: context['sale_id'])
                       end
  end

  def sale_context
    return @sale_context if defined?(@sale_context)

    @sale_context = simulation_sale && ReplyAi::PostSaleSimulation::SaleContext.new(@account, simulation_sale)
  end

  def ensure_simulation_order
    return @simulation_order if defined?(@simulation_order)

    @simulation_order = @account.meli_orders.find_by(pack_id: simulation_pack) || begin
      order = order_payload
      sale = sale_context&.sale
      item_id = sale&.item_id.presence || context['item_id'].to_s
      product = @account.meli_products.find_by(meli_item_id: item_id)
      @account.meli_orders.create!(
        ml_order_id: "SIM-ORDER-#{@session.id}",
        pack_id: simulation_pack,
        ml_buyer_id: simulation_buyer_id.to_s,
        buyer_nickname: sale&.buyer_nickname.presence || simulation_buyer_nickname,
        item_id: item_id.presence,
        item_title: sale&.item_title.presence || product&.title,
        quantity: sale&.quantity || 1,
        total_amount: sale&.total_amount,
        currency_id: sale&.currency_id.presence || 'ARS',
        order_status: order['status'].presence || context.dig('order', 'status').presence || 'paid',
        shipping_mode: simulation_order_shipping_mode(order),
        date_created: sale&.date_created || Time.current,
        estado_conversacion: 'activa'
      )
    end
  end

  # Igual que meli_orders en producción: mode del envío, o logistic_type si no hay mode.
  def simulation_order_shipping_mode(order)
    shipment = shipment_payload.to_h.with_indifferent_access
    shipping = order.to_h.with_indifferent_access[:shipping].to_h
    shipment[:mode].presence || shipping[:mode].presence || shipment[:logistic_type].presence || shipping[:logistic_type].presence
  end

  def simulation_buyer_nickname
    sale_context&.sale&.buyer_nickname.presence || 'Comprador de prueba'
  end

  def n8n_payload(pack_id, request_id)
    {
      event: 'bridge_message',
      topic: 'messages',
      user_id: credential.ml_user_id,
      account_id: @account.id,
      ml_user_id: credential.ml_user_id,
      _id: request_id,
      pack_id: pack_id,
      message: {
        id: request_id,
        text: @message.content.to_s,
        from: { user_id: simulation_buyer_id, nickname: simulation_buyer_nickname },
        to: { user_id: credential.ml_user_id },
        status: 'paid',
        site_id: 'MLU',
        message_resources: [],
        message_attachments: []
      },
      order: order_payload,
      shipment: shipment_payload,
      conversation_status: 'open',
      attachments: attachment_urls,
      simulation_history: simulation_history,
      simulation_integration_failure: simulation_shipment_failure?,
      simulation: true
    }
  end

  def simulation_history
    @session.messages
            .where.not(id: @message.id)
            .order(:created_at)
            .last(20)
            .map do |message|
              {
                'role' => message.role,
                'content' => message.content.to_s,
                'created_at' => message.created_at.iso8601
              }
            end
  end

  def simulation_shipment_failure?
    ActiveModel::Type::Boolean.new.cast(context['simulate_shipment_failure'])
  end

  def attachment_urls
    base = ENV.fetch('FRONTEND_URL', 'http://localhost:3000')
    protocol = base.start_with?('https') ? 'https' : 'http'
    @message.attachments.includes(file_attachment: :blob).filter_map do |attachment|
      blob = attachment.file.blob
      next unless blob

      Rails.application.routes.url_helpers.rails_blob_url(
        blob,
        host: URI(base).host,
        protocol: protocol
      )
    end
  end

  def post_to_n8n(pack_id:, request_id:)
    RestClient::Request.execute(
      method: :post,
      url: webhook_url,
      payload: n8n_payload(pack_id, request_id).to_json,
      headers: { content_type: :json, accept: :json },
      timeout: 30,
      open_timeout: 10
    )
  rescue RestClient::ExceptionWithResponse => e
    raise "n8n simulation webhook error (#{e.http_code}): #{e.response}"
  rescue RestClient::Exception => e
    raise "n8n simulation webhook error: #{e.message}"
  end

  def wait_for_conversation(pack_id)
    deadline = Time.current + wait_timeout
    loop do
      conversation = ActiveRecord::Base.uncached do
        @account.conversations
                .where(inbox_id: post_sale_inbox.id)
                .where("additional_attributes ->> 'pack_id' = ?", pack_id)
                .order(:id)
                .last
      end
      return conversation if conversation
      raise "n8n no creó la conversación de prueba (pack #{pack_id}) dentro de #{wait_timeout}s" if Time.current > deadline

      sleep POLL_INTERVAL
    end
  end

  def wait_for_answer(conversation, started_at)
    deadline = Time.current + wait_timeout
    loop do
      labels = ActiveRecord::Base.uncached { conversation.reload.label_list }
      return nil if labels.include?('atencion-humana')

      answer = ActiveRecord::Base.uncached do
        conversation.messages
                    .where(message_type: :outgoing)
                    .where.not(content: [nil, ''])
                    .where('created_at >= ?', started_at)
                    .order(:id)
                    .to_a
                    .reverse
                    .find { |message| message.content_attributes['source'] == 'n8n_ai' }
      end
      return answer if answer
      return nil if @simulation_order&.reload&.close_response_count.to_i >= 2
      # Cierre por cortesía: n8n resuelve la conversación sin responder.
      return nil if @initial_order_state != 'cerrada' && @simulation_order&.estado_conversacion == 'cerrada'

      raise "n8n no escribió una respuesta en la conversación de prueba dentro de #{wait_timeout}s" if Time.current > deadline

      sleep POLL_INTERVAL
    end
  end

  def order_payload
    payload = if sale_context
                sale_context.order_payload
              else
                context_order = context['order'].to_h
                context_shipment = context['shipment'].to_h
                product = @account.meli_products.find_by(meli_item_id: context['item_id'].to_s)
                {
                  id: "SIM-ORDER-#{@session.id}",
                  status: context_order['status'].presence || 'paid',
                  currency_id: 'ARS',
                  total_amount: 0,
                  order_items: [
                    {
                      item: {
                        id: context['item_id'].to_s,
                        title: product&.title.presence || 'Producto de prueba',
                        condition: product&.condition.presence || 'new'
                      },
                      quantity: 1
                    }
                  ],
                  shipping: {
                    logistic_type: context_shipment['logistic_type'].to_s,
                    mode: context_shipment['mode'].to_s,
                    tags: Array(context_shipment['tags']),
                    status: context_shipment['status'].to_s,
                    tracking_number: context_shipment['tracking'].to_s
                  }
                }
              end

    apply_simulation_shipment_failure(payload)
  end

  def shipment_payload
    return nil if simulation_shipment_failure?
    return sale_context.shipment_payload if sale_context

    context_shipment = context['shipment'].to_h
    {
      id: "SIM-SHIPMENT-#{@session.id}",
      status: context_shipment['status'].to_s,
      tracking_number: context_shipment['tracking'].to_s,
      logistic_type: context_shipment['logistic_type'].to_s,
      mode: context_shipment['mode'].to_s,
      tags: Array(context_shipment['tags']),
      shipping_option: {
        estimated_delivery_final: { date: context_shipment['estimated_delivery'].to_s }
      }
    }
  end

  def apply_simulation_shipment_failure(payload)
    return payload unless simulation_shipment_failure?

    shipping_key = payload.key?(:shipping) ? :shipping : 'shipping'
    shipping = payload[shipping_key] ||= {}
    id_key = shipping_key == :shipping ? :id : 'id'
    status_key = shipping_key == :shipping ? :status : 'status'
    tracking_key = shipping_key == :shipping ? :tracking_number : 'tracking_number'
    substatus_key = shipping_key == :shipping ? :substatus : 'substatus'
    shipping[id_key] ||= "SIM-SHIPMENT-FAIL-#{@session.id}"
    shipping[status_key] = nil
    shipping[tracking_key] = nil
    shipping[substatus_key] = nil
    payload
  end

  def n8n_context(answer_message)
    attributes = answer_message&.content_attributes || {}
    context = attributes.slice(
      'n8n_intent',
      'n8n_shipping_modality',
      'n8n_current_date',
      'n8n_eta_status',
      'n8n_integration_error',
      'n8n_standard_response_applied',
      'n8n_standard_response_name',
      'n8n_standard_response_source'
    )
    context.merge(
      'n8n_modality_context' => {
        'current_date' => context['n8n_current_date'] || Time.zone.today.iso8601,
        'shipping_modality' => context['n8n_shipping_modality'] || simulation_shipping_modality,
        'eta_status' => context['n8n_eta_status'] || simulation_eta_status,
        'integration_error' => context['n8n_integration_error'] || simulation_shipment_failure?
      }
    )
  end

  def simulation_shipping_modality
    shipment = context['shipment'].to_h
    logistic_type = shipment['logistic_type'].to_s.downcase
    mode = shipment['mode'].to_s.downcase
    tags = Array(shipment['tags']).map(&:to_s).map(&:downcase)

    if logistic_type == 'fulfillment'
      'Full'
    elsif logistic_type == 'self_service' || tags.include?('self_service_in') || tags.include?('flex')
      'Flex'
    elsif mode == 'me2' || logistic_type == 'cross_docking'
      'ME2'
    elsif mode == 'me1' || %w[xd_drop_off drop_off].include?(logistic_type)
      'ME1'
    else
      'No informada'
    end
  end

  def simulation_eta_status
    estimated = if sale_context
                  sale_context.shipment_payload['shipping_option']&.dig('estimated_delivery_final', 'date')
                else
                  context.dig('shipment', 'estimated_delivery')
                end
    return 'sin fecha confirmada' if estimated.blank?

    estimated.to_date == Time.zone.today ? 'vence hoy' : (estimated.to_date < Time.zone.today ? 'vencida' : 'vigente')
  rescue StandardError
    'sin fecha confirmada'
  end

  def route_for(labels, intent, state = nil, handoff_reason = nil)
    handoff_label = labels.include?('atencion-humana')
    state_handoff = state == 'needs_human'
    human = handoff_label || state_handoff || %w[facturacion handoff].include?(intent)
    reason = if handoff_label || state_handoff
               handoff_reason.presence || 'n8n_handoff'
             elsif human
               intent
             else
               'n8n_response'
             end
    {
      'decision' => human ? 'derivacion_humana' : 'respuesta_ia',
      'ai_responds' => !human,
      'human_handoff' => human,
      'already_handoff' => handoff_label || state_handoff,
      'reason' => reason
    }
  end

  def actions_for(route, intent)
    return [{ 'tipo' => 'cerrar_sin_respuesta', 'motivo' => 'close_limit', 'simulado' => true }] if route['decision'] == 'cierre_sin_respuesta'
    return [{ 'tipo' => 'cerrar_conversacion', 'motivo' => 'cortesia', 'simulado' => true }] if route['decision'] == 'cierre_cortesia'

    if route['human_handoff']
      return [] if route['already_handoff']

      return [{ 'tipo' => 'derivar', 'destino' => 'humano', 'motivo' => route['reason'], 'simulado' => true }]
    end

    case intent
    when 'logistica' then [{ 'tipo' => 'responder', 'canal' => 'mercadolibre', 'motivo' => 'logistica', 'simulado' => true }]
    when 'cierre'
      return [] if @current_answer_message.blank? && @simulation_order&.close_response_count.to_i >= 2

      auto_resolve = (@session.config_snapshot || {}).to_h.dig('cierre', 'auto_resolve') != false
      [{ 'tipo' => auto_resolve ? 'cerrar_conversacion' : 'responder', 'motivo' => 'cierre', 'simulado' => true }]
    else [{ 'tipo' => 'responder', 'canal' => 'mercadolibre', 'motivo' => intent, 'simulado' => true }]
    end
  end

  def safe_rag_documents
    rag_documents
  rescue StandardError => e
    Rails.logger.warn("[post_sale_simulation] RAG trace unavailable: #{e.message}")
    []
  end

  def post_sale_inbox
    @post_sale_inbox ||= @account.inboxes.find_by('name ILIKE ?', '%Post-venta (MercadoLibre)%') ||
                         raise('No se encontró el inbox Post-venta (MercadoLibre) para la cuenta')
  end

  def credential
    @credential ||= @account.meli_credentials.where(status: %w[active bridge]).order(:id).last ||
                    raise('La cuenta no tiene credenciales de Mercado Libre activas')
  end

  def simulation_buyer_id
    @simulation_buyer_id ||= 9_000_000_000 + @session.id
  end

  def webhook_url
    ENV['N8N_SIMULATION_WEBHOOK_URL'].presence ||
      if Rails.env.production?
        'http://yobot_cw_n8n-main:5678/webhook/chatwoot-postsale'
      else
        ENV.fetch('N8N_POSTSALE_WEBHOOK_URL', 'https://n8nn.w1206-app.site/webhook/chatwoot-postsale')
      end
  end
end
