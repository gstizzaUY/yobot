require 'net/http'
require 'stringio'
require 'uri'

# Sincroniza los mensajes que el vendedor envía directamente desde Mercado Libre.
#
# Los mensajes se leen con mark_as_read=false para no alterar el estado de lectura
# del comprador. Se insertan como salientes visibles en la conversación de Reply,
# con origen ml_sync, y se deduplican por ml_message_id.
#
# Con forward_buyer_messages, en cuentas gestionadas por Yobot (bridge puro o migradas),
# los mensajes recientes del comprador que todavía no entraron al flujo post-venta se
# envían a n8n igual que el forward de Yobot. n8n los deduplica por id de mensaje
# (check_idempotency), así que el forward que llegue después se descarta. En cuentas
# directas n8n deduplica por id de aviso, por eso no aplica.
class ReplyAi::PostsaleMlMessageSync
  Result = Struct.new(:new_messages, :existing_messages, :failed_messages, :forwarded_messages, :error, keyword_init: true) do
    def ok?
      error.blank?
    end

    def to_h
      {
        ok: ok?,
        new_messages: new_messages.to_i,
        existing_messages: existing_messages.to_i,
        failed_messages: failed_messages.to_i,
        forwarded_messages: forwarded_messages.to_i,
        error: error
      }
    end
  end

  SYNC_SENDER_NAME = 'Respondido desde app externa'.freeze
  MAX_ATTACHMENTS = Message::NUMBER_OF_PERMITTED_ATTACHMENTS
  # Solo mensajes del comprador recientes: los importados de Yobot nunca pasaron por n8n
  # y no deben disparar respuestas.
  BUYER_FORWARD_WINDOW = 15.minutes

  def self.enabled_for?(account)
    config = account.custom_attributes&.dig('config', 'post_venta_ia') || {}
    config = JSON.parse(config) if config.is_a?(String)
    config.dig('logistica', 'ml_sync_enabled') == true
  rescue StandardError
    false
  end

  def self.perform(account:, conversation:, forward_buyer_messages: false)
    return Result.new(new_messages: 0, existing_messages: 0, failed_messages: 0, error: 'ml_sync_disabled') unless enabled_for?(account)

    new(account: account, conversation: conversation, forward_buyer_messages: forward_buyer_messages).perform
  end

  def initialize(account:, conversation:, forward_buyer_messages: false)
    @account = account
    @conversation = conversation
    @forward_buyer_messages = forward_buyer_messages
    @api = ReplyAi::MeliApi.for(account)
    @pack_id = conversation.additional_attributes&.dig('pack_id').presence ||
               conversation.additional_attributes&.dig('order_id').presence
  end

  def perform
    return Result.new(new_messages: 0, existing_messages: 0, failed_messages: 0, error: 'pack_id ausente') if @pack_id.blank?

    raw_messages = fetch_messages
    seller_messages = raw_messages.select { |message| seller_message?(message) }

    counts = { new: 0, existing: 0, failed: 0 }
    seller_messages.each do |raw|
      case sync_message(raw)
      when :new then counts[:new] += 1
      when :existing then counts[:existing] += 1
      when :failed then counts[:failed] += 1
      end
    end

    Result.new(
      new_messages: counts[:new],
      existing_messages: counts[:existing],
      failed_messages: counts[:failed],
      forwarded_messages: forward_buyer_messages? ? forward_pending_buyer_messages(raw_messages) : 0,
      error: nil
    )
  rescue ReplyAi::MeliApi::Error => e
    Rails.logger.error "[PostsaleMlMessageSync] cuenta=#{@account.id} conversacion=#{@conversation.id} ML: #{e.message}"
    Result.new(new_messages: 0, existing_messages: 0, failed_messages: 0, error: e.message)
  rescue StandardError => e
    Rails.logger.error "[PostsaleMlMessageSync] cuenta=#{@account.id} conversacion=#{@conversation.id}: #{e.class} #{e.message}"
    Result.new(new_messages: 0, existing_messages: 0, failed_messages: 0, error: e.message)
  end

  private

  def fetch_messages
    response = @api.pack_messages(@pack_id, mark_as_read: false)
    list = if response.is_a?(Hash)
             response['messages'] || response[:messages] || []
           else
             response
           end
    Array(list)
  end

  def forward_buyer_messages?
    @forward_buyer_messages && @account.meli_credentials.yobot_managed.exists?
  end

  def forward_pending_buyer_messages(raw_messages)
    pending = raw_messages.select { |raw| pending_buyer_message?(raw) }.sort_by { |raw| ml_created_at(raw) }
    return 0 if pending.empty?

    order, shipment = order_and_shipment(pending)
    pending.each { |raw| post_to_postsale_flow(raw, order, shipment) }
    pending.size
  end

  def pending_buyer_message?(raw)
    return false if seller_message?(raw)

    ml_message_id = raw['id'].to_s
    created_at = ml_created_at(raw)
    ml_message_id.present? && created_at.present? && created_at > BUYER_FORWARD_WINDOW.ago &&
      !MeliQuestion.exists?(question_id: "ms_#{ml_message_id}")
  end

  def ml_created_at(raw)
    value = raw.dig('message_date', 'created') || raw.dig('message_date', 'received')
    value.present? ? Time.zone.parse(value.to_s) : nil
  end

  # En cuentas bridge n8n no consulta ML: la orden y el envío viajan en el payload, como en el
  # forward de Yobot. Si fallan, el mensaje igual entra al flujo sin ese contexto.
  def order_and_shipment(messages)
    resources = messages.flat_map { |raw| Array(raw['message_resources']) }
    order_id = resources.find { |resource| resource['name'] == 'orders' }&.dig('id') || @pack_id
    order = @api.order(order_id)
    shipment_id = order.is_a?(Hash) ? order.dig('shipping', 'id') : nil
    [order, shipment_id.present? ? @api.shipment(shipment_id) : nil]
  rescue ReplyAi::MeliApi::Error => e
    Rails.logger.warn "[PostsaleMlMessageSync] orden pack=#{@pack_id}: #{e.message}"
    [nil, nil]
  end

  def post_to_postsale_flow(raw, order, shipment)
    ml_message_id = raw['id'].to_s
    RestClient.post(
      ENV.fetch('N8N_POSTSALE_WEBHOOK_URL', 'https://n8nn.w1206-app.site/webhook/chatwoot-postsale'),
      {
        event: 'ml_sync_buyer_message',
        topic: 'messages',
        resource: ml_message_id,
        user_id: @api.ml_user_id,
        _id: ml_message_id,
        account_id: @account.id,
        ml_user_id: @api.ml_user_id,
        pack_id: @pack_id,
        message: raw,
        order: order,
        shipment: shipment,
        attachments: raw['message_attachments'] || []
      }.to_json, { content_type: :json, accept: :json }
    )
    Rails.logger.info "[PostsaleMlMessageSync] conversacion=#{@conversation.id}: mensaje del comprador #{ml_message_id} enviado al flujo"
  end

  def seller_message?(raw)
    from = raw['from'] || raw[:from] || {}
    from_id = from['user_id'] || from[:user_id]
    from_id.present? && from_id.to_s == @api.ml_user_id.to_s
  end

  def sync_message(raw)
    ml_message_id = (raw['id'] || raw[:id]).to_s
    return :failed if ml_message_id.blank?

    existing_message = find_existing_message(ml_message_id)
    if existing_message
      record_for_existing(ml_message_id, existing_message)
      return :existing
    end

    result = nil
    new_message = nil
    @conversation.with_lock do
      record = @account.reply_ai_ml_messages.find_or_initialize_by(ml_message_id: ml_message_id)
      record.assign_attributes(
        conversation: @conversation,
        ml_message_date: ml_message_date(raw),
        sender_ml_user_id: (raw.dig('from', 'user_id') || raw.dig(:from, :user_id)).to_s,
        direction: 'seller',
        sync_status: record.message_id.present? ? record.sync_status : 'pending'
      )
      record.save!

      if record.message_id.present? && record.message.present?
        sync_attachments(record, raw)
        result = :existing
        next
      end

      message = create_reply_message(raw, record)
      if message
        record.update!(message_id: message.id, sync_status: 'synced', error_message: nil)
        sync_attachments(record, raw)
        new_message = message
        result = :new
      else
        record.update!(sync_status: 'failed', error_message: 'No se pudo crear el mensaje en Reply')
        result = :failed
      end
    end
    preserve_conversation_activity(new_message) if new_message
    result || :failed
  rescue ActiveRecord::RecordNotUnique
    # Otra ejecución creó el registro; si el mensaje ya existe, es idempotente.
    find_existing_message(ml_message_id) ? :existing : :failed
  rescue StandardError => e
    Rails.logger.error "[PostsaleMlMessageSync] ml_message_id=#{ml_message_id}: #{e.class} #{e.message}"
    @account.reply_ai_ml_messages.where(ml_message_id: ml_message_id).update_all(
      sync_status: 'failed',
      error_message: e.message,
      updated_at: Time.current
    )
    :failed
  end

  def find_existing_message(ml_message_id)
    pattern = "%#{ActiveRecord::Base.sanitize_sql_like(ml_message_id.to_s)}%"
    @conversation.messages
                 .where('content_attributes::text LIKE ?', pattern)
                 .detect { |message| message.content_attributes.to_h['ml_message_id'].to_s == ml_message_id.to_s }
  end

  def record_for_existing(ml_message_id, existing_message)
    record = @account.reply_ai_ml_messages.find_or_initialize_by(ml_message_id: ml_message_id)
    return if record.persisted? && record.message_id.present?

    record.update!(
      conversation: @conversation,
      message_id: existing_message.id,
      ml_message_date: existing_message.created_at,
      direction: 'seller',
      sync_status: 'existing',
      error_message: nil
    )
  rescue ActiveRecord::RecordNotUnique
    nil
  end

  def create_reply_message(raw, record)
    text = raw['text'].to_s.strip
    attachments = message_attachments(raw)
    return nil if text.blank? && attachments.empty?

    content = text.presence || 'Adjunto enviado desde Mercado Libre'
    @conversation.messages.create!(
      account: @account,
      inbox: @conversation.inbox,
      conversation: @conversation,
      content: content.truncate(150_000),
      message_type: :outgoing,
      private: false,
      sender: sync_sender,
      created_at: reply_created_at(record.ml_message_date),
      content_attributes: {
        source: 'ml_sync',
        ml_message_id: record.ml_message_id,
        ml_message_date: record.ml_message_date&.iso8601
      }
    )
  end

  # En vivo, Chatwoot ordena por segundo y, si empatan, por orden de llegada: el mensaje sincronizado
  # llega después que uno más nuevo del mismo segundo y quedaba debajo hasta recargar.
  # Se guarda al final del segundo anterior para que se vea igual en vivo y al recargar.
  def reply_created_at(ml_date)
    return Time.current unless ml_date

    second = ml_date.change(usec: 0)
    later_same_second = @conversation.messages.where(created_at: second...(second + 1.second)).where.not(created_at: ..ml_date).exists?
    later_same_second ? second - 0.000001 : ml_date
  end

  def sync_attachments(record, raw)
    message = record.message
    return unless message

    attachments = message_attachments(raw)
    if attachments.empty?
      record.update!(attachment_status: 'none', error_message: nil) if record.attachment_status != 'none'
      return
    end

    failed = []
    failed << "más de #{MAX_ATTACHMENTS} adjuntos" if attachments.size > MAX_ATTACHMENTS
    attachments.first(MAX_ATTACHMENTS).each do |attachment|
      attach_one(message, attachment, raw)
    rescue StandardError => e
      failed << "#{attachment_filename(attachment)}: #{e.message}"
    end

    status = if failed.empty?
               'synced'
             elsif failed.size == attachments.size
               'failed'
             else
               'partial'
             end
    record.update!(
      attachment_status: status,
      error_message: failed.presence&.join(' | ')
    )
  rescue StandardError => e
    record.update!(attachment_status: 'failed', error_message: e.message)
  end

  def attach_one(message, attachment, raw)
    filename = attachment_filename(attachment)
    content_type = attachment_content_type(attachment)
    return if message.attachments.any? { |attached| attached.file.attached? && attached.file.filename.to_s == filename }

    body = download_attachment(attachment, raw)
    record = message.attachments.create!(
      account: @account,
      file_type: attachment_file_type(content_type)
    )
    record.file.attach(
      io: StringIO.new(body),
      filename: filename,
      content_type: content_type
    )
  rescue StandardError
    record&.destroy
    raise
  end

  def download_attachment(attachment, raw)
    url = attachment['url'].presence || attachment[:url].presence
    if url.blank?
      key = attachment['filename'] || attachment[:filename] || attachment['id'] || attachment[:id]
      raise 'adjunto sin identificador' if key.blank?
      raise 'adjunto bridge sin URL de descarga' if @api.is_a?(ReplyAi::BridgeApi)

      site_id = raw['site_id'] || raw[:site_id] || account_site_id
      url = "https://api.mercadolibre.com/messages/attachments/#{URI.encode_www_form_component(key.to_s)}?tag=post_sale&site_id=#{site_id}"
    end

    uri = URI.parse(url)
    request = Net::HTTP::Get.new(uri)
    request['Authorization'] = "Bearer #{@api.token}" if !@api.is_a?(ReplyAi::BridgeApi) && @api.token.present?
    http = Net::HTTP.new(uri.host, uri.port)
    http.use_ssl = uri.scheme == 'https'
    http.read_timeout = 20
    response = http.request(request)
    raise "descarga HTTP #{response.code}" unless response.is_a?(Net::HTTPSuccess)

    response.body
  end

  def message_attachments(raw)
    list = raw['message_attachments'] || raw[:message_attachments] || raw['attachments'] || raw[:attachments] || []
    Array(list).map { |attachment| attachment.is_a?(Hash) ? attachment : { 'url' => attachment } }
  end

  def attachment_filename(attachment)
    (attachment['original_filename'] || attachment[:original_filename] ||
      attachment['filename'] || attachment[:filename] ||
      attachment['id'] || attachment[:id] || 'adjunto').to_s
  end

  def attachment_content_type(attachment)
    value = attachment['mime_type'] || attachment[:mime_type] ||
            attachment['content_type'] || attachment[:content_type] ||
            attachment['type'] || attachment[:type]
    value = 'application/octet-stream' if value.blank? || value.to_s == 'image'
    value.to_s
  end

  def attachment_file_type(content_type)
    case content_type.to_s
    when %r{\Aimage/} then :image
    when %r{\Aaudio/} then :audio
    when %r{\Avideo/} then :video
    else :file
    end
  end

  def ml_message_date(raw)
    value = raw.dig('message_date', 'received') || raw.dig(:message_date, :received) ||
            raw.dig('message_date', 'read') || raw.dig(:message_date, :read)
    return Time.current if value.blank?

    Time.zone.parse(value.to_s) || Time.current
  rescue ArgumentError
    Time.current
  end

  def account_site_id
    @account.custom_attributes&.dig('mercadolibre', 'user', 'site_id')
  end

  def sync_sender
    @sync_sender ||= @account.agent_bots.find_or_create_by!(name: SYNC_SENDER_NAME) do |bot|
      bot.description = 'Mensajes enviados directamente desde Mercado Libre'
    end
  end

  def preserve_conversation_activity(message)
    last_activity = @conversation.messages.maximum(:created_at)
    updates = {
      last_activity_at: [@conversation.last_activity_at, last_activity].compact.max,
      updated_at: Time.current
    }
    updates[:waiting_since] = nil if @conversation.waiting_since.present?
    updates[:first_reply_created_at] = message.created_at if @conversation.first_reply_created_at.blank?
    @conversation.update_columns(updates)
  rescue StandardError => e
    Rails.logger.warn "[PostsaleMlMessageSync] actividad conversacion=#{@conversation.id}: #{e.message}"
    message
  end
end
