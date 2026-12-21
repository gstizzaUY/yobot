# Protección del registro público (/signup) contra bots:
# - campo trampa (`website`, oculto para personas);
# - token firmado con la hora en que se abrió el formulario (mínimo de segundos y vencimiento);
# - límite de intentos por IP;
# - nombres sin enlaces ni textos demasiado largos.
class ReplyAi::SignupGuard
  HONEYPOT_FIELD = :website
  TOKEN_FIELD = :form_token
  MIN_SECONDS = 3
  MAX_FORM_AGE = 2.hours
  IP_LIMIT = 5
  IP_WINDOW = 1.hour
  NAME_MAX_LENGTH = 80
  LINK_PATTERN = %r{https?://|www\.|\b[a-z0-9-]+\.(com|net|org|cc|ru|xyz|top|cn|tk|io|link|click|me)\b|[<>]}i

  def self.form_token(now = Time.current)
    verifier.generate(now.to_f, purpose: :reply_ai_signup)
  end

  def self.verifier
    Rails.application.message_verifier(:reply_ai_signup)
  end

  def initialize(params:, ip:)
    @params = params
    @ip = ip.to_s
  end

  # Motivo por el que se rechaza como bot, o nil si pasa.
  def bot_reason
    return 'honeypot' if @params[HONEYPOT_FIELD].present?

    started_at = self.class.verifier.verified(@params[TOKEN_FIELD].to_s, purpose: :reply_ai_signup)
    return 'token' unless started_at

    elapsed = Time.current.to_f - started_at.to_f
    return 'too_fast' if elapsed < MIN_SECONDS
    return 'expired' if elapsed > MAX_FORM_AGE

    'rate_limit' if rate_limited?
  end

  # Mensaje de validación para nombres con enlaces o demasiado largos, o nil si están bien.
  def name_error
    names = [@params[:user_name], @params[:account_name]].map(&:to_s)
    return 'El nombre y la empresa no pueden incluir enlaces ni direcciones web.' if names.any? { |name| name.match?(LINK_PATTERN) }

    "El nombre y la empresa pueden tener hasta #{NAME_MAX_LENGTH} caracteres." if names.any? { |name| name.strip.length > NAME_MAX_LENGTH }
  end

  private

  def rate_limited?
    key = "reply_ai:signup:ip:#{@ip}"
    count = Redis::Alfred.incr(key)
    Redis::Alfred.expire(key, IP_WINDOW.to_i) if count == 1
    count > IP_LIMIT
  end
end
