# Mikhael — Personal AI Assistant
# Copyright (C) 2026 Nicolás S. Navarro
# Licensed under AGPL-3.0 — https://www.gnu.org/licenses/agpl-3.0.html
module Tools
  # Detección temprana ANTES de llamar al AI. Si el mensaje del usuario es
  # claramente un pedido de recordatorio, lo creamos directo sin gastar tokens
  # del modelo. Evita el double-output en CLI ("¡Claro!... ↪ ⏰ Recordatorio")
  # y la latencia del LLM en intents triviales.
  #
  # Es la migración limpia del antiguo ToolCallExecutor#preempt_from_intent.
  # Mismo regex, misma lógica de extracción, pero ahora vive en su propio
  # módulo así ProcessUserMessage no necesita conocer ToolCallExecutor.
  #
  # Si en el futuro hay más "intents triviales" (ej. detectar "qué hora es"
  # vía regex y short-circuit'ear), suma métodos acá. Hoy MessageIntentRouter
  # ya cubre time/devices — Preempt solo cubre el caso "reminder".
  class Preempt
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

    # Result tiene la misma forma que la del antiguo ToolCallExecutor::Result
    # para que ProcessUserMessage#reply_with_text no necesite cambiar.
    Result = Data.define(:reply, :assistant_persist)

    class << self
      # Devuelve Result si matchea y se pudo crear el reminder; nil en otro caso
      # (en ese caso el caller sigue con el flujo normal: AI con tools).
      def from_intent(content, user:, surface: :web)
        return nil unless reminder_intent?(content)
        Rails.logger.info("Tools::Preempt: reminder intent detectado ANTES del AI — short-circuit.")
        create_from_user_message(content, user)
      end

      def reminder_intent?(text)
        REMINDER_INTENT_RE.match?(text.to_s)
      end

      private

      def create_from_user_message(content, user)
        scheduled_for = parse_relative(content)
        return Result.new(
          reply:             "❌ Entendí que querés un recordatorio pero no pude entender cuándo. Probá con \"en X minutos/horas\" o \"mañana a las 8\".",
          assistant_persist: "❌ Entendí que querés un recordatorio pero no pude entender cuándo. Probá con \"en X minutos/horas\" o \"mañana a las 8\"."
        ) if scheduled_for.nil?

        message = extract_reminder_text(content)
        persist_reminder(user: user, scheduled_for: scheduled_for, message: message)
      end

      def persist_reminder(user:, scheduled_for:, message:)
        if (existing = recent_duplicate(user, message, scheduled_for))
          formatted = existing.scheduled_for.in_time_zone(UserTimezone.current).strftime("%d/%m a las %H:%M")
          text = "⏰ Ya tenés ese recordatorio programado para el *#{formatted}* (##{existing.id}). Si querés uno extra, dejá pasar unos segundos y pedímelo de nuevo."
          return Result.new(reply: text, assistant_persist: text)
        end

        reminder = user.reminders.new(scheduled_for: scheduled_for, message: message, kind: "notify")

        if reminder.save
          ExecuteReminderJob.set(wait_until: reminder.scheduled_for).perform_later(reminder.id)
          formatted = reminder.scheduled_for.in_time_zone(UserTimezone.current).strftime("%d/%m a las %H:%M")
          reply   = "⏰ Recordatorio ##{reminder.id} programado para el *#{formatted}*:\n_#{reminder.message}_"
          persist = "Recordatorio ##{reminder.id} programado para el #{formatted}: #{reminder.message}"
          Result.new(reply: reply, assistant_persist: persist)
        else
          text = "❌ No pude programar el recordatorio: #{reminder.errors.full_messages.join(', ')}"
          Result.new(reply: text, assistant_persist: text)
        end
      end

      RECENT_DUPLICATE_TIME_WINDOW    = 10.seconds.freeze
      RECENT_DUPLICATE_CREATED_WINDOW = 3.seconds.freeze

      def recent_duplicate(user, message, scheduled_for)
        user.reminders.where(message: message, executed_at: nil)
                      .where("scheduled_for BETWEEN ? AND ?",
                             scheduled_for - RECENT_DUPLICATE_TIME_WINDOW,
                             scheduled_for + RECENT_DUPLICATE_TIME_WINDOW)
                      .where("created_at > ?", RECENT_DUPLICATE_CREATED_WINDOW.ago)
                      .first
      end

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
        when "semana", "semanas", "week", "weeks"                             then 604_800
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
  end
end
