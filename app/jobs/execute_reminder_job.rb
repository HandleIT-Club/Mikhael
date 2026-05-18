# Mikhael — Personal AI Assistant
# Copyright (C) 2026 Nicolás S. Navarro
# Licensed under AGPL-3.0 — https://www.gnu.org/licenses/agpl-3.0.html

# Ejecuta un Reminder en el momento programado.
#
# Multi-surface: persiste una Notification con el evento (registro autoritativo
# que el CLI lee via /api/v1/notifications?since=) y, si el user tiene
# telegram_chat_id, encola TelegramNotifierJob para mandarlo también por
# Telegram. Antes esto era sync-only por Telegram y el CLI nunca recibía
# nada — ahora cualquiera de las dos surfaces lo recibe (o ambas).
#
# Idempotente: si executed_at ya está seteado, no hace nada.
# Tolerante a errores: un device_id inválido o un fallo de AI loguea y marca
# el reminder como ejecutado (no se reintenta indefinidamente).
class ExecuteReminderJob < ApplicationJob
  queue_as :default

  def perform(reminder_id)
    reminder = Reminder.find_by(id: reminder_id)

    unless reminder
      Rails.logger.warn("ExecuteReminderJob: reminder ##{reminder_id} no encontrado — puede haber sido borrado.")
      return
    end

    Rails.logger.tagged("reminder=#{reminder.id}", "user=#{reminder.user_id}", "kind=#{reminder.kind}") do
      if reminder.executed_at.present?
        Rails.logger.info("ya ejecutado en #{reminder.executed_at}, saltando.")
        return
      end

      Rails.logger.info("ejecutando — scheduled_for=#{reminder.scheduled_for}")
      execute(reminder)
      reminder.update!(executed_at: Time.current)
    end
  rescue => e
    Rails.logger.error("ExecuteReminderJob#perform(#{reminder_id}): #{e.class} — #{e.message}")
    reminder&.update(executed_at: Time.current)
  end

  private

  def execute(reminder)
    case reminder.kind
    when "notify"
      notify(reminder, kind: "reminder_notify",
                       text: "⏰ *Recordatorio:* #{reminder.message}",
                       payload: { "message" => reminder.message })
    when "query_device"
      execute_device_query(reminder)
    end
  end

  def execute_device_query(reminder)
    device = Device.find_by(id: reminder.device_id)

    unless device
      Rails.logger.error("ExecuteReminderJob: device_id=#{reminder.device_id} no encontrado para reminder ##{reminder.id}")
      notify(reminder,
             kind: "reminder_error",
             text: "⏰ ❌ No se encontró el dispositivo para el recordatorio: _#{reminder.message}_",
             payload: { "error" => "device_not_found", "message" => reminder.message })
      return
    end

    result = DispatchAction.new.call(device: device, context: reminder.message, trusted: true)
    result.either(
      ->(response) {
        MqttPublishJob.perform_later(device.id, response)
        text  = "⏰ *#{device.name}* → `#{response[:action]}`"
        text += "\nValor: #{response[:value]}" if response[:value]
        text += "\n_#{response[:reason]}_"
        notify(reminder,
               kind: "reminder_device_response",
               text: text,
               payload: {
                 "device_id"   => device.device_id,
                 "device_name" => device.name,
                 "action"      => response[:action],
                 "value"       => response[:value],
                 "reason"      => response[:reason]
               })
      },
      ->(_) {
        notify(reminder,
               kind: "reminder_error",
               text: "⏰ ❌ No se pudo consultar *#{device.name}*: _#{reminder.message}_",
               payload: { "error" => "dispatch_failed", "device_name" => device.name, "message" => reminder.message })
      }
    )
  end

  # Persiste la Notification (siempre — registro auditable + canal CLI) y
  # encola Telegram solo si el user tiene chat_id linkeado.
  def notify(reminder, kind:, text:, payload:)
    payload_with_meta = payload.merge("reminder_id" => reminder.id, "text" => text)
    reminder.user.notifications.create!(kind: kind, payload: payload_with_meta)

    if reminder.user.telegram_chat_id.present?
      TelegramNotifierJob.perform_later(chat_id: reminder.user.telegram_chat_id, text: text)
    else
      Rails.logger.info("ExecuteReminderJob: user ##{reminder.user_id} sin telegram_chat_id — Notification persistida para CLI polling.")
    end
  end
end
