# Mikhael — Personal AI Assistant
# Copyright (C) 2026 Nicolás S. Navarro
# Licensed under AGPL-3.0 — https://www.gnu.org/licenses/agpl-3.0.html

# Buffer de notificaciones a admins que aún no fueron entregadas.
# El patrón antes era: por cada device action, mandar mensaje sync a cada
# admin con telegram_chat_id. 100 devices × 10 admins = 1000 mensajes/min.
# Ahora: cada action inserta una row acá y encola NotifyAdminsJob con
# wait: 30.seconds. El job toma todas las pending de la ventana y manda UN
# único mensaje agrupado por admin. 1000 actions → ~3 mensajes por admin.
class PendingAdminNotification < ApplicationRecord
  belongs_to :device, optional: true

  serialize :payload, coder: JSON

  scope :undelivered, -> { where(delivered_at: nil).order(:created_at) }
end
