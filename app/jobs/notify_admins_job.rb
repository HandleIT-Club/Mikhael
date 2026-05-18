# Mikhael — Personal AI Assistant
# Copyright (C) 2026 Nicolás S. Navarro
# Licensed under AGPL-3.0 — https://www.gnu.org/licenses/agpl-3.0.html

# Agrupa notificaciones pendientes (PendingAdminNotification.undelivered) y
# manda UN mensaje por admin con todas las acciones de la ventana.
#
# Encolado con `set(wait: 30.seconds)` desde ActionsController: si llegan 50
# acciones de devices en esa ventana, todas se persisten en la tabla y un
# solo job consume todas. Los jobs duplicados (uno por cada action) llegan
# después y encuentran 0 undelivered → no-op.
#
# Concurrencia: lock advisory via Rails.cache (SolidCache). Si dos jobs
# entran a la vez, solo uno procesa; el otro encuentra el lock y se va.
class NotifyAdminsJob < ApplicationJob
  queue_as :default

  LOCK_KEY = "notify_admins_lock".freeze
  LOCK_TTL = 1.minute

  def perform
    acquired = Rails.cache.write(LOCK_KEY, Process.pid.to_s, expires_in: LOCK_TTL, unless_exist: true)
    return unless acquired

    pendings = PendingAdminNotification.undelivered.to_a
    return if pendings.empty?

    admins = User.where(admin: true).where.not(telegram_chat_id: nil).to_a
    if admins.empty?
      Rails.logger.info("NotifyAdminsJob: #{pendings.size} pending pero no hay admins con telegram_chat_id; marco delivered.")
      mark_delivered(pendings)
      return
    end

    text = format_batch_message(pendings)
    admins.each do |admin|
      TelegramClient.send_message(text, chat_id: admin.telegram_chat_id)
    end
    mark_delivered(pendings)
    Rails.logger.info("NotifyAdminsJob: entregadas #{pendings.size} notificaciones a #{admins.size} admin(s).")
  ensure
    Rails.cache.delete(LOCK_KEY) if acquired
  end

  private

  def mark_delivered(pendings)
    PendingAdminNotification
      .where(id: pendings.map(&:id))
      .update_all(delivered_at: Time.current, updated_at: Time.current)
  end

  def format_batch_message(pendings)
    if pendings.size == 1
      line(pendings.first)
    else
      header = "📡 *#{pendings.size} acciones de devices* en los últimos 30s:"
      body   = pendings.map { |p| "  • #{line(p)}" }.join("\n")
      "#{header}\n#{body}"
    end
  end

  def line(pending)
    p           = pending.payload
    device_name = pending.device&.name || p["device_name"] || "device"
    action      = p["action"]
    parts       = [ "*#{device_name}* → `#{action}`" ]
    parts << "(#{p['value']})" if p["value"].present?
    parts << "_#{p['reason']}_" if p["reason"].present?
    parts << "⚠️" if p["requires_confirmation"]
    parts.join(" ")
  end
end
