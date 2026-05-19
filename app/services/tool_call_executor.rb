# Mikhael — Personal AI Assistant
# Copyright (C) 2026 Nicolás S. Navarro
# Licensed under AGPL-3.0 — https://www.gnu.org/licenses/agpl-3.0.html

# DEPRECADO en v3.1 — reemplazado por Tools::Executor + Tools::Registry.
#
# Este service sigue vivo SOLO para modelos que no soportan function calling
# nativo (Ollama hoy). ProcessUserMessage#run_legacy_ai_turn lo invoca cuando
# Ai::ModelRegistry.supports_tools?(model) devuelve false. El path:
#
#   AI emite JSON crudo en content
#     → ToolCallParser balance-tracking extrae el primer objeto válido
#     → ToolCallExecutor enruta a execute_call_device / execute_create_reminder
#     → fallback regex REMINDER_INTENT_RE si el AI emitió texto en vez de JSON
#
# Para modelos con tool use nativo (Groq/Cerebras/SambaNova), todo este código
# está MUERTO. Se mantiene hasta que ruby_llm gem exponga `tools:` o migremos
# Ollama a OpenAiCompatibleClient — entonces podemos borrarlo.
#
# La lógica de preempt (#preempt_from_intent) ya se migró a Tools::Preempt
# y no se llama desde ProcessUserMessage. Queda acá solo por compat de specs
# que la usan directo.
class ToolCallExecutor
  include Dry::Monads[:result]

  Result = Data.define(:reply, :assistant_persist) do
    def self.message(text)
      new(reply: text, assistant_persist: text)
    end

    def self.dual(reply:, persist:)
      new(reply: reply, assistant_persist: persist)
    end

    # Sentinel para casos donde detectamos un tool pero NO queremos mostrar
    # nada al usuario (ej: Reminder duplicado — el primer turno ya respondió).
    # El caller distingue silenced? de nil (que significa "no era tool call").
    def self.silenced
      new(reply: nil, assistant_persist: nil)
    end

    def silenced?
      reply.nil? && assistant_persist.nil?
    end
  end

  # Coincide con "recordame X en N min", "podrías recordarme...", "que me
  # recuerdes...", etc. Cubre vos/tú/infinitivo/subjuntivo.
  REMINDER_INTENT_RE = /
    \b(
      record(a|á|ás|ar)me |
      recu[ée]rda?me |
      record(a|á|ás|ar)nos |
      que\s+me\s+(record(a|á|e|es|aras)|recuerd(a|e|es)) |
      av[ií]s(a|á|ame|arme|en) |
      avisame |
      pod(é|e)s\s+record(a|á|ar)me |
      podr[ií]as?\s+record(a|á|ar)me |
      necesito\s+que\s+me\s+(recuerd|record)
    )\b
  /xi.freeze

  # Recibe el user explícito porque este service corre tanto desde
  # MessagesController (con Current.user) como desde el TelegramPollJob (donde
  # Current.user no está seteado — lo resolvemos por chat_id en el handler).
  def initialize(user_message:, user:, surface: :web)
    @user_message = user_message.to_s
    @user         = user
    @surface      = surface
  end

  # Devuelve un Result o nil.
  # nil = "esta respuesta no es un tool call ni intent de recordatorio";
  # el caller muestra la respuesta original del AI.
  # v3.1: solo se llama desde el path legacy (Ollama). Loggeamos para tener
  # visibilidad de cuán usado está y poder borrarlo cuando sea seguro.
  def call(ai_response_content)
    Rails.logger.info("ToolCallExecutor legacy path en uso (modelo sin function calling nativo)")
    tool = ToolCallParser.parse(ai_response_content.to_s)

    if tool && tool["tool"] == "create_reminder"
      return execute_create_reminder(tool)
    end

    if tool && (tool["tool"] == "call_device" || tool["device_id"].present?)
      return execute_call_device(tool)
    end

    # Red de seguridad: el AI a veces se rinde del tool y responde chat text
    # inventado. Si el mensaje del usuario era claramente un recordatorio, lo
    # hacemos nosotros.
    if reminder_intent?(@user_message)
      Rails.logger.warn("ToolCallExecutor: AI omitió tool create_reminder pero el user pidió uno: #{@user_message.inspect}. Fallback manual.")
      return create_reminder_from_user_message
    end

    nil
  end

  # Detección temprana: si el mensaje del usuario es claramente un pedido de
  # recordatorio, lo ejecutamos ANTES de llamar al AI. Evita:
  #   - Latencia del AI streaming texto que será sobrescrito
  #   - Double-output en CLI ("¡Claro!... ↪ ⏰ Recordatorio #5")
  #   - Tokens gastados en una respuesta descartada
  # Mantenemos el fallback de #call por si el AI se llama igual desde otro
  # contexto y se rinde.
  def preempt_from_intent
    return nil unless reminder_intent?(@user_message)
    Rails.logger.info("ToolCallExecutor: reminder intent detectado ANTES del AI — short-circuit.")
    create_reminder_from_user_message
  end

  def reminder_intent?(text)
    REMINDER_INTENT_RE.match?(text.to_s)
  end

  private

  def execute_call_device(tool)
    device_id   = tool["device_id"]
    device      = Device.find_by(device_id: device_id)
    ai_context  = tool["context"] || tool["message"]

    return Result.message("❌ Dispositivo `#{device_id}` no encontrado.") unless device

    full_context = [
      %(Mensaje literal del usuario: "#{@user_message}"),
      ai_context.present? ? "Interpretación previa: #{ai_context}" : nil
    ].compact.join("\n")

    result = DispatchAction.new.call(device: device, context: full_context, trusted: true)
    result.either(
      ->(response) {
        MqttPublishJob.perform_later(device.id, response)
        Result.message(format_device_reply(device, response))
      },
      ->(_) { Result.message("❌ No se pudo comandar #{device.name}.") }
    )
  end

  def format_device_reply(device, response)
    msg  = "✅ *#{device.name}* → `#{response[:action]}`"
    msg += "\nValor: #{response[:value]}" if response[:value]
    msg += "\n_#{response[:reason]}_"
    msg += "\n⚠️ _Alta seguridad — requiere confirmación física._" if response[:requires_confirmation]
    msg
  end

  def execute_create_reminder(tool)
    Rails.logger.info("create_reminder tool call: #{tool.inspect}, user_msg=#{@user_message.inspect}")

    raw_time      = tool["scheduled_for"].to_s
    scheduled_for = parse_iso8601(raw_time)

    # Si el AI alucinó una fecha en el pasado o ilegible, la fuente de verdad
    # es el mensaje original del usuario.
    if scheduled_for.nil? || scheduled_for <= Time.current
      fallback = parse_relative(raw_time, tool["message"].to_s, @user_message)
      scheduled_for = fallback if fallback
    end

    return Result.message(time_unreadable_reply(raw_time)) if scheduled_for.nil?
    return Result.message("❌ La hora del recordatorio ya pasó. Probá con un momento futuro.") if scheduled_for <= Time.current

    fk_id = resolve_device_id(tool)
    if fk_id == :missing
      raw = tool["device_id"].to_s.presence || "<vacío>"
      return Result.message("❌ No encontré el dispositivo `#{raw}` para programar el recordatorio.")
    end

    persist_reminder(
      scheduled_for: scheduled_for,
      message:       tool["message"].to_s.presence || "recordatorio",
      kind:          tool["kind"].to_s.presence || "notify",
      device_id:     fk_id
    )
  end

  def create_reminder_from_user_message
    scheduled_for = parse_relative(@user_message)
    return Result.message("❌ Entendí que querés un recordatorio pero no pude entender cuándo. Probá con \"en X minutos/horas\" o \"mañana a las 8\".") if scheduled_for.nil?

    persist_reminder(
      scheduled_for: scheduled_for,
      message:       extract_reminder_text(@user_message),
      kind:          "notify",
      device_id:     nil
    )
  end

  # Devuelve :missing si kind=query_device pero el device_id es nulo/desconocido.
  # Devuelve nil para kind=notify (sin device).
  # Devuelve el FK integer si todo OK.
  def resolve_device_id(tool)
    return nil unless tool["kind"].to_s == "query_device"
    raw = tool["device_id"].to_s
    return :missing if raw.blank?

    device = Device.find_by(device_id: raw) || Device.find_by(id: raw.to_i)
    device ? device.id : :missing
  end

  def persist_reminder(scheduled_for:, message:, kind:, device_id:)
    if (existing = recent_duplicate(message, scheduled_for))
      Rails.logger.info("persist_reminder: dedup contra Reminder ##{existing.id} (mismo mensaje en ventana corta)")
      return Result.message(duplicate_reply(existing))
    end

    reminder = @user.reminders.new(scheduled_for: scheduled_for, message: message, kind: kind, device_id: device_id)

    if reminder.save
      ExecuteReminderJob.set(wait_until: reminder.scheduled_for).perform_later(reminder.id)
      Result.dual(reply: format_reminder_reply(reminder), persist: format_reminder_persist(reminder))
    else
      Rails.logger.error("persist_reminder: #{reminder.errors.full_messages.join(', ')}")
      Result.message("❌ No pude programar el recordatorio: #{reminder.errors.full_messages.join(', ')}")
    end
  end

  def format_reminder_reply(reminder)
    formatted = reminder.scheduled_for.in_time_zone(UserTimezone.current).strftime("%d/%m a las %H:%M")
    "⏰ Recordatorio ##{reminder.id} programado para el *#{formatted}*:\n_#{reminder.message}_"
  end

  def format_reminder_persist(reminder)
    formatted = reminder.scheduled_for.in_time_zone(UserTimezone.current).strftime("%d/%m a las %H:%M")
    "Recordatorio ##{reminder.id} programado para el #{formatted}: #{reminder.message}"
  end

  def duplicate_reply(existing)
    formatted = existing.scheduled_for.in_time_zone(UserTimezone.current).strftime("%d/%m a las %H:%M")
    "⏰ Ya tenés ese recordatorio programado para el *#{formatted}* (##{existing.id}). Si querés uno extra, dejá pasar unos segundos y pedímelo de nuevo."
  end

  # Dedup acotado: solo caza reintentos rapidísimos del LLM dentro del mismo
  # turno. Antes la ventana era 1 minuto / 30 segundos, lo que silenciaba
  # intentos legítimos del usuario (pedir dos recordatorios "en 20 minutos"
  # seguidos). Idempotency-Key a nivel HTTP cubre los reintentos automáticos;
  # esta heurística queda como safety-net para tool_calls duplicados dentro
  # de la misma respuesta del modelo.
  RECENT_DUPLICATE_TIME_WINDOW    = 10.seconds.freeze
  RECENT_DUPLICATE_CREATED_WINDOW = 3.seconds.freeze

  def recent_duplicate(message, scheduled_for)
    @user.reminders.where(message: message, executed_at: nil)
                   .where("scheduled_for BETWEEN ? AND ?",
                          scheduled_for - RECENT_DUPLICATE_TIME_WINDOW,
                          scheduled_for + RECENT_DUPLICATE_TIME_WINDOW)
                   .where("created_at > ?", RECENT_DUPLICATE_CREATED_WINDOW.ago)
                   .first
  end

  def time_unreadable_reply(raw)
    "❌ No pude programar el recordatorio: no entendí la hora «#{raw}». Probá con \"en 5 minutos\", \"mañana a las 8\", etc."
  end

  def parse_iso8601(str)
    return nil if str.blank?
    return nil if str.include?("<") || str.include?(">")
    return nil if str.match?(/\b(YYYY|MM|DD|HH|SS)\b/)
    return nil unless str.match?(/\A\d{4}-\d{2}-\d{2}/)
    Time.zone.parse(str)
  rescue ArgumentError, TypeError, Date::Error
    nil
  end

  # Captura "<número> <unidad>" en cualquier parte del string. Acepta español
  # e inglés. Recorre varios strings y devuelve el PRIMER match cuya unidad
  # sea válida — no el primer "N <palabra>" (que podía ser "120 cosas").
  def parse_relative(*strings)
    strings.each do |str|
      next if str.blank?

      str.scan(/(\d+)\s*([a-zA-Záéíóú]+)/).each do |num, word|
        multiplier = unit_to_seconds(word.downcase)
        return (num.to_i * multiplier).seconds.from_now if multiplier
      end
    end
    nil
  end

  def unit_to_seconds(unit)
    case unit
    when "minuto", "minutos", "min", "mins", "minute", "minutes"          then 60
    when "hora", "horas", "h", "hr", "hrs", "hs", "hour", "hours"         then 3600
    when "día", "días", "dia", "dias", "day", "days", "d"                 then 86_400
    end
  end

  def extract_reminder_text(message)
    text = message.to_s.dup
    text.sub!(REMINDER_INTENT_RE, "")
    text.sub!(/\A\s*(de|que|a)\s+/i, "")
    text.sub!(/\s*en\s+\d+\s*[a-zA-Záéíóú]+\s*/i, " ")
    text.strip.presence || "recordatorio"
  end
end
