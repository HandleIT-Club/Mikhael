# Mikhael — Personal AI Assistant
# Copyright (C) 2026 Nicolás S. Navarro
# Licensed under AGPL-3.0 — https://www.gnu.org/licenses/agpl-3.0.html
module Tools
  module Definitions
    # Tool definition para "call_device" — el LLM la invoca cuando el user
    # quiere comandar un dispositivo (abrir, cerrar, encender, etc).
    #
    # Hay dos modos de uso:
    #   1. action explícita: el LLM ya sabe qué action mandar (ej. "open_valve").
    #      Tools::Policy valida que esté en device.actions_list.
    #   2. action implícita (context): el LLM pasa un texto libre describiendo
    #      la intención y CallDeviceHandler delega en DispatchAction para resolver
    #      qué action emitir. Útil cuando el modelo no recordó la action exacta.
    module CallDevice
      def self.name        = "call_device"
      def self.handler     = Tools::Handlers::CallDeviceHandler
      def self.permissions = [ :user, :admin ]

      def self.openai_schema
        {
          type: "function",
          function: {
            name:        name,
            description: "Envía un comando a un dispositivo físico (ESP32). Usalo cuando el usuario " \
                         "quiera operarlo (abrir/cerrar válvula, encender luz, etc). Si conocés la " \
                         "action exacta (de list_devices), pasala. Si no, pasá `context` con la " \
                         "intención y el sistema la resuelve. Devuelve el comando emitido.",
            parameters: {
              type: "object",
              properties: {
                device_id: {
                  type: "string",
                  description: "El device_id (no el nombre humano). Obtenelo de list_devices si no lo sabés."
                },
                action: {
                  type: "string",
                  description: "Action exacta (ej. 'open_valve'). Debe estar en device.actions_list. Si no la sabés, omitila y pasá context."
                },
                value: {
                  description: "Parámetro de la action si aplica (ej. 30 para 'open_valve' con duración 30s). Puede ser número o string."
                },
                context: {
                  type: "string",
                  description: "Texto libre con la intención del usuario, para que DispatchAction resuelva la action si no la pasaste."
                }
              },
              required: [ "device_id" ]
            }
          }
        }
      end
    end
  end
end
