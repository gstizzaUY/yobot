class MeliProduct < ApplicationRecord
  belongs_to :account

  def active?
    status == 'active'
  end

  def sku
    Array(attributes_data).find { |attribute| attribute['id'] == 'SELLER_SKU' }&.dig('value_name').presence
  end

  def brand
    attributes = Array(attributes_data) + Array(raw_data&.dig('attributes'))
    attributes.find { |attribute| %w[BRAND MANUFACTURER].include?(attribute['id'].to_s.upcase) }
              &.dig('value_name')
              .presence
  end

  def category_name
    MeliCategory.find_by(account_id: account_id, meli_category_id: category_id)&.name
  end
end
