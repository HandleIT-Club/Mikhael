# Mikhael — Personal AI Assistant
# Copyright (C) 2026 Nicolás S. Navarro
# Licensed under AGPL-3.0 — https://www.gnu.org/licenses/agpl-3.0.html
module Tools
  module Definitions
    # Tool definition para "create_reminder" — el LLM la invoca cuando el user
    # pide ser recordado de algo en el futuro, o cuando quiere programar una
    # consulta a un device para un momento dado.
    module CreateReminder
      def self.name        = "create_reminder"
      def self.handler     = Tools::Handlers::CreateReminderHandler
      def self.permissions = [ :user, :admin ]

      def self.openai_schema
        {
          type: "function",
          function: {
            name:        name,
            description: "Programa un recordatorio o una consulta diferida a un dispositivo. " \
                         "Usalo cuando el usuario diga 'recordame...', 'avisame en X minutos...', " \
                         "'mañana a las 8...', etc. El sistema notifica al user vía sus surfaces " \
                         "(Telegram, web, CLI) cuando llegue el momento.",
            parameters: {
              type: "object",
              properties: {
                scheduled_for: {
                  type: "string",
                  description: "Timestamp ISO8601 UTC real, formato 'YYYY-MM-DDTHH:MM:SSZ'. " \
                               "Calculalo sumando minutos/horas a la fecha/hora actual del system prompt. " \
                               "NO uses placeholders como YYYY o HH."
                },
                message: {
                  type: "string",
                  description: "Texto del recordatorio (qué hay que recordar al user)."
                },
                kind: {
                  type: "string",
                  enum: [ "notify", "query_device" ],
                  description: "'notify' (default): solo avisa al user. 'query_device': consulta un device en ese momento y avisa al user con el resultado."
                },
                device_id: {
                  type: "string",
                  description: "Solo si kind='query_device': el device_id a consultar. Para 'notify' dejalo null."
                }
              },
              required: [ "scheduled_for", "message" ]
            }
          }
        }
      end
    end
  end
end
