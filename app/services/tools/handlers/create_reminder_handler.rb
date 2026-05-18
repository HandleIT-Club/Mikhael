# Mikhael — Personal AI Assistant
# Copyright (C) 2026 Nicolás S. Navarro
# Licensed under AGPL-3.0 — https://www.gnu.org/licenses/agpl-3.0.html
module Tools
  module Handlers
    # Handler para la tool create_reminder. Wrappea la lógica que vive en
    # ToolCallExecutor#execute_create_reminder + #persist_reminder, pero
    # devuelve hashes serializables en vez de Result tuples (la conversión a
    # "texto que el user va a leer" la hace el LLM en el siguiente turno).
    #
    # Mientras ToolCallExecutor existe en paralelo (path legacy para Ollama),
    # delegamos en él para no duplicar el parsing de scheduled_for + dedup.
    # Phase 5 va a hacer la migración inversa: ToolCallExecutor termina
    # llamando a este handler.
    class CreateReminderHandler
      include Dry::Monads[:result]

      def initialize(user:, surface:, conversation:)
        @user         = user
        @surface      = surface
        @conversation = conversation
      end

      def call(args)
        scheduled_for = parse_scheduled_for(args)
        return { error: "time_unreadable", raw: args["scheduled_for"] } if scheduled_for.nil?
        return { error: "time_in_past", scheduled_for: scheduled_for.iso8601 } if scheduled_for <= Time.current

        message   = args["message"].to_s.presence || "recordatorio"
        kind      = args["kind"].to_s.presence || "notify"
        device_fk = resolve_device_fk(args, kind)
        return { error: "device_not_found", device_id: args["device_id"] } if device_fk == :missing

        # Dedup contra reintentos del modelo dentro del mismo turno.
        if (existing = recent_duplicate(message, scheduled_for))
          return { dedup: true, reminder_id: existing.id, scheduled_for: existing.scheduled_for.iso8601, message: existing.message }
        end

        reminder = @user.reminders.new(scheduled_for: scheduled_for, message: message, kind: kind, device_id: device_fk)

        if reminder.save
          ExecuteReminderJob.set(wait_until: reminder.scheduled_for).perform_later(reminder.id)
          {
            reminder_id:   reminder.id,
            scheduled_for: reminder.scheduled_for.iso8601,
            message:       reminder.message,
            kind:          reminder.kind
          }
        else
          { error: "validation_failed", details: reminder.errors.full_messages }
        end
      end

      private

      # Mismas reglas que ToolCallExecutor: ISO8601 estricto primero, fallback
      # a parsing relativo del texto si el AI mandó algo raro.
      def parse_scheduled_for(args)
        raw  = args["scheduled_for"].to_s
        iso  = parse_iso8601(raw)
        return iso if iso && iso > Time.current

        # AI alucinó la fecha o quedó en el pasado → buscar "en N minutos" en el message.
        parse_relative(raw, args["message"].to_s)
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

      def resolve_device_fk(args, kind)
        return nil unless kind == "query_device"
        raw = args["device_id"].to_s
        return :missing if raw.blank?

        device = Device.find_by(device_id: raw) || Device.find_by(id: raw.to_i)
        device ? device.id : :missing
      end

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
    end
  end
end
