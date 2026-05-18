# Mikhael — Personal AI Assistant
# Copyright (C) 2026 Nicolás S. Navarro
# Licensed under AGPL-3.0 — https://www.gnu.org/licenses/agpl-3.0.html
#
# Polling de updates del bot de Telegram.
#
# Scheduling: config/recurring.yml lo ejecuta cada N segundos en producción
# (no es self-enqueuing). Si el job crashea, recurring vuelve a dispararlo
# en el siguiente tick — no hay cadena que se rompa para siempre.
#
# Concurrencia: protegido por advisory lock vía Setting/DB. Si dos workers
# disparan el job al mismo tiempo (que recurring puede hacer durante un
# rolling deploy), solo uno entra al critical section. El otro hace early
# return sin tocar el offset, evitando que ambos procesen los mismos updates
# y dupliquen mensajes.
class TelegramPollJob < ApplicationJob
  include Dry::Monads[:result]

  queue_as :default

  OFFSET_KEY     = "telegram_poll_offset".freeze
  LOCK_KEY       = "telegram_poll_lock".freeze
  LOCK_TTL       = 30.seconds  # mata locks de jobs colgados (worker muerto)

  def perform
    unless TelegramClient.configured?
      Rails.logger.warn("TelegramPollJob: TELEGRAM_BOT_TOKEN ausente, skip.")
      return
    end

    with_lock do
      offset   = Setting.get(OFFSET_KEY)&.to_i
      response = TelegramClient.get_updates(offset: offset)

      unless response&.dig("ok")
        Rails.logger.warn("TelegramPollJob: getUpdates devolvió #{response.inspect.truncate(200)}")
        return
      end

      updates = response["result"] || []
      return if updates.empty? # silencio cuando no hay nada — no spam logs

      Rails.logger.info("TelegramPollJob: #{updates.size} update(s) recibido(s), offset=#{offset}")
      updates.each do |update|
        process(update)
        Setting.set(OFFSET_KEY, update["update_id"] + 1)
      end
    end
  end

  private

  # Advisory lock vía Rails.cache. Atómico (write con unless_exist). Si otro
  # worker ya tiene el lock, salimos silenciosamente — el próximo tick de
  # recurring lo intentará de nuevo.
  def with_lock
    acquired = Rails.cache.write(LOCK_KEY, Process.pid.to_s, expires_in: LOCK_TTL, unless_exist: true)
    return unless acquired

    yield
  ensure
    Rails.cache.delete(LOCK_KEY) if acquired
  end

  # Multi-user: resolvemos User por telegram_chat_id. Si el chat_id no está
  # linkeado a ningún user, ignoramos el mensaje (igual logueamos un warn
  # para que el admin sepa que llegó algo de fuera).
  def process(update)
    message = update["message"] || update["edited_message"]
    return unless message

    chat_id = message.dig("chat", "id").to_s
    text    = message["text"].to_s.strip

    if text.empty? && message["voice"]
      text = transcribe_voice(message["voice"], chat_id)
      return if text.nil?
    end

    return if text.empty?

    user = User.find_by(telegram_chat_id: chat_id)

    unless user
      Rails.logger.warn("TelegramPollJob: chat_id=#{chat_id} sin vincular. Ignorando: #{text.first(40).inspect}. " \
                       "Vinculalo desde /settings o vía bin/rails users:create con TELEGRAM_CHAT_ID=#{chat_id}.")
      return
    end

    Rails.logger.info("TelegramPollJob: procesando msg de user=#{user.id} chat=#{chat_id}: #{text.first(60).inspect}")
    TelegramMessageHandler.new(user: user, chat_id: chat_id).call(text)
  rescue => e
    Rails.logger.error("TelegramPollJob#process: #{e.class} — #{e.message}\n#{e.backtrace.first(5).join("\n")}")
  end

  # Descarga el audio de Telegram y lo transcribe con Groq Whisper.
  # Devuelve el texto transcripto, o nil si algo falló (el error ya fue
  # notificado al usuario con send_message).
  def transcribe_voice(voice, chat_id)
    unless ENV["GROQ_API_KEY"].present?
      TelegramClient.send_message("🎤 Entrada por voz deshabilitada (GROQ_API_KEY no configurada).", chat_id: chat_id)
      return nil
    end

    validation = Ai::WhisperUploadValidator.validate_telegram_voice(voice)
    unless validation.ok?
      Rails.logger.warn("TelegramPollJob#transcribe_voice: rechazado (#{validation.reason}) duration=#{voice["duration"]} size=#{voice["file_size"]} mime=#{voice["mime_type"]}")
      TelegramClient.send_message(reject_voice_message(validation.reason), chat_id: chat_id)
      return nil
    end

    file_path = TelegramClient.get_file(voice["file_id"])
    unless file_path
      TelegramClient.send_message("No pude acceder al audio. ¿Podés escribirlo?", chat_id: chat_id)
      return nil
    end

    audio_data = TelegramClient.download_file(file_path)
    unless audio_data
      TelegramClient.send_message("No pude descargar el audio. ¿Podés escribirlo?", chat_id: chat_id)
      return nil
    end

    case Ai::WhisperClient.new.transcribe(audio_data, language: AssistantContext.language)
    in Success(text)
      Rails.logger.info("TelegramPollJob: voz transcripta para chat=#{chat_id}: #{text.first(80).inspect}")
      text
    in Failure(:rate_limited)
      TelegramClient.send_message("Whisper alcanzó el límite diario. Intentá mañana o escribilo.", chat_id: chat_id)
      nil
    in Failure(:whisper_unavailable)
      TelegramClient.send_message("🎤 Entrada por voz deshabilitada (GROQ_API_KEY no configurada).", chat_id: chat_id)
      nil
    else
      TelegramClient.send_message("No pude entender el audio. ¿Podés escribirlo?", chat_id: chat_id)
      nil
    end
  end

  def reject_voice_message(reason)
    case reason
    when :too_long  then "🎤 El audio es muy largo (máximo 5 minutos). ¿Lo podés acortar o escribir?"
    when :too_large then "🎤 El audio pesa demasiado (máximo 25 MB). ¿Lo podés acortar o escribir?"
    when :bad_mime  then "🎤 Formato de audio no soportado. Mandá una nota de voz normal."
    else "🎤 No puedo procesar ese audio. ¿Lo podés escribir?"
    end
  end
end
