class AddCloseResponseCountToMeliOrders < ActiveRecord::Migration[7.2]
  def change
    add_column :meli_orders, :close_response_count, :integer, default: 0, null: false
  end
end
