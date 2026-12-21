# Contexto de una venta real para el simulador. Solo lee el pedido y el envío;
# no usa la conversación real ni escribe en Mercado Libre/Yobot.
class ReplyAi::PostSaleSimulation::SaleContext
  # Mismos campos de envío que usa post-venta en producción (modalidad, subestado,
  # método y fechas), para que el simulador aplique las mismas reglas logísticas.
  SHIPMENT_FIELDS = %w[
    id status substatus tracking_number tracking_method logistic_type mode tags shipping_method
    local_pick_up estimated_delivery_final estimated_delivery_time estimated_handling_limit date_first_printed
  ].freeze

  def initialize(account, sale)
    @account = account
    @sale = sale
  end

  attr_reader :sale

  def order_payload
    remote = remote_order
    return normalize_order(remote) if remote.present?

    local_order_payload
  end

  def shipment_payload
    remote = remote_shipment
    return normalize_shipment(remote) if remote.present?

    {}
  end

  def source
    remote_order.present? ? 'mercadolibre' : 'local'
  end

  def summary
    {
      'id' => @sale.id,
      'ml_order_id' => @sale.ml_order_id,
      'pack_id' => @sale.pack_id,
      'item_id' => @sale.item_id,
      'item_title' => @sale.item_title,
      'buyer_nickname' => @sale.buyer_nickname,
      'ml_buyer_id' => @sale.ml_buyer_id,
      'order_status' => @sale.order_status,
      'total_amount' => @sale.total_amount&.to_f,
      'currency_id' => @sale.currency_id,
      'quantity' => @sale.quantity,
      'date_created' => @sale.date_created,
      'source' => source
    }
  end

  def to_h
    {
      'sale' => summary,
      'order' => order_payload,
      'shipment' => shipment_payload,
      'source' => source
    }
  end

  private

  def remote_order
    return @remote_order if defined?(@remote_order)

    @remote_order = begin
      native = api.order(@sale.ml_order_id) if @sale.ml_order_id.present?
      native.presence || bridge_order
    rescue StandardError => e
      Rails.logger.warn("[post_sale_simulation] real order unavailable (#{@sale.id}): #{e.class}: #{e.message}")
      bridge_order
    end
  end

  def remote_shipment
    return @remote_shipment if defined?(@remote_shipment)

    shipping_id = remote_order&.dig('shipping', 'id')
    @remote_shipment = begin
      native = api.shipment(shipping_id) if shipping_id.present?
      native.presence || bridge_shipment(shipping_id)
    rescue StandardError => e
      Rails.logger.warn("[post_sale_simulation] real shipment unavailable (#{@sale.id}): #{e.class}: #{e.message}")
      bridge_shipment(shipping_id)
    end
  end

  def api
    @api ||= ReplyAi::MeliApi.for(@account)
  end

  def bridge_order
    return if @sale.ml_order_id.blank? || @account.meli_credentials.where(bridge_enabled: true).none?

    @bridge_order ||= ReplyAi::BridgeApi.new(@account).order(@sale.ml_order_id)
  rescue StandardError => e
    Rails.logger.warn("[post_sale_simulation] bridge order unavailable (#{@sale.id}): #{e.class}: #{e.message}")
    nil
  end

  def bridge_shipment(shipping_id)
    return if shipping_id.blank? || @account.meli_credentials.where(bridge_enabled: true).none?

    @bridge_shipment ||= ReplyAi::BridgeApi.new(@account).shipment(shipping_id)
  rescue StandardError => e
    Rails.logger.warn("[post_sale_simulation] bridge shipment unavailable (#{@sale.id}): #{e.class}: #{e.message}")
    nil
  end

  def normalize_order(remote)
    {
      'id' => remote['id'] || @sale.ml_order_id,
      'status' => remote['status'] || @sale.order_status,
      'currency_id' => remote['currency_id'] || @sale.currency_id,
      'total_amount' => remote['total_amount'] || @sale.total_amount&.to_f || 0,
      'order_items' => remote['order_items'].presence || local_order_items,
      'shipping' => remote['shipping'].presence || local_order_shipping
    }
  end

  def normalize_shipment(remote)
    remote.to_h.slice(*SHIPMENT_FIELDS).merge('shipping_option' => remote['shipping_option'].presence || {})
  end

  def local_order_payload
    {
      'id' => @sale.ml_order_id,
      'status' => @sale.order_status || 'paid',
      'currency_id' => @sale.currency_id || 'ARS',
      'total_amount' => @sale.total_amount&.to_f || 0,
      'order_items' => local_order_items,
      'shipping' => local_order_shipping
    }
  end

  def local_order_items
    return [] if @sale.item_id.blank?

    [
      {
        'item' => {
          'id' => @sale.item_id,
          'title' => @sale.item_title.presence || 'Producto de prueba',
          'condition' => 'new'
        },
        'quantity' => @sale.quantity || 1
      }
    ]
  end

  def local_order_shipping
    {
      'logistic_type' => @sale.shipping_mode.presence,
      'status' => nil,
      'tracking_number' => nil
    }
  end
end
