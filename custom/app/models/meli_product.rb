class MeliProduct < ApplicationRecord
  belongs_to :account

  def active?
    status == 'active'
  end

  def sku
    Array(attributes_data).find { |attribute| attribute['id'] == 'SELLER_SKU' }&.dig('value_name').presence
  end
end
