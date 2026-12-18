# Registra la Dashboard App "Eventos" (log de conversación) en todas las cuentas.
# Idempotente: crea la app si falta y actualiza la URL si cambió.
# Uso local:
#   docker compose exec rails bundle exec rails runner custom/register_conversation_log_app.rb
# Uso producción:
#   bundle exec rails runner custom/register_conversation_log_app.rb

base = ENV.fetch('FRONTEND_URL', 'https://w1206-app.site').to_s.sub(%r{/+\z}, '')

Account.order(:id).find_each do |account|
  owner = account.account_users.order(:id).map(&:user).compact.first
  unless owner
    puts "cuenta=#{account.id}: SKIP (sin usuarios)"
    next
  end

  url = "#{base}/dashboard/conversation-log-panel?account_id=#{account.id}&conversation_id={{conversation.id}}"
  content = [{ type: 'frame', url: url }]
  app = account.dashboard_apps.find_or_initialize_by(title: 'Eventos')

  if app.new_record?
    app.assign_attributes(content: content, user_id: owner.id)
    app.save!
    puts "cuenta=#{account.id}: Dashboard App 'Eventos' creada"
  elsif app.content != content
    app.update!(content: content)
    puts "cuenta=#{account.id}: URL de 'Eventos' actualizada"
  else
    puts "cuenta=#{account.id}: 'Eventos' ya está registrada"
  end
rescue StandardError => e
  puts "cuenta=#{account.id}: ERROR #{e.class}: #{e.message}"
end
