# Mikhael — Personal AI Assistant
# Copyright (C) 2026 Nicolás S. Navarro
# Licensed under AGPL-3.0 — https://www.gnu.org/licenses/agpl-3.0.html

# Registro persistente de eventos que el sistema le tiene que avisar al usuario.
# Hoy lo genera principalmente ExecuteReminderJob.
#
# Telegram: si el user tiene telegram_chat_id, el job manda mensaje directo
# por TelegramClient — esa entrega no se refleja acá.
# CLI: el cliente bin/mikhael hace polling a GET /api/v1/notifications?since=
# y marca cli_delivered_at al consumir. Si el user solo usa CLI (sin
# telegram_chat_id), esta tabla es la única forma de entregarle el aviso.
class Notification < ApplicationRecord
  belongs_to :user

  serialize :payload, coder: JSON

  validates :kind, presence: true
  validates :payload, presence: true

  scope :for_cli_pending, -> { where(cli_delivered_at: nil).order(:id) }

  def mark_cli_delivered!
    update!(cli_delivered_at: Time.current)
  end
end
