# Mikhael — Personal AI Assistant
# Copyright (C) 2026 Nicolás S. Navarro
# Licensed under AGPL-3.0 — https://www.gnu.org/licenses/agpl-3.0.html

# Manda un mensaje a Telegram en background. Extraído del ExecuteReminderJob
# para que la entrega sea async: si Telegram está caído o lento, el reminder
# no bloquea su propio job. Si falla, retry exponencial.
class TelegramNotifierJob < ApplicationJob
  queue_as :default

  retry_on Net::OpenTimeout, wait: :polynomially_longer, attempts: 5
  retry_on Net::ReadTimeout, wait: :polynomially_longer, attempts: 5
  retry_on Errno::ECONNREFUSED, wait: :polynomially_longer, attempts: 5
  retry_on SocketError, wait: :polynomially_longer, attempts: 5

  def perform(chat_id:, text:)
    return if chat_id.blank? || text.blank?
    TelegramClient.send_message(text, chat_id: chat_id)
  end
end
