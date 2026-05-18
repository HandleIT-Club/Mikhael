# Mikhael — Personal AI Assistant
# Copyright (C) 2026 Nicolás S. Navarro
# Licensed under AGPL-3.0 — https://www.gnu.org/licenses/agpl-3.0.html
module Tools
  module Definitions
    # Tool definition para "list_devices" — el LLM la invoca cuando el user
    # pregunta qué devices hay disponibles o cuál es su estado.
    # No tiene parámetros: devuelve todos los devices del sistema.
    module ListDevices
      def self.name        = "list_devices"
      def self.handler     = Tools::Handlers::ListDevicesHandler
      def self.permissions = [ :user, :admin ]

      def self.openai_schema
        {
          type: "function",
          function: {
            name:        name,
            description: "Lista todos los dispositivos del sistema (ESP32, etc), con su estado online/offline, " \
                         "última conexión y acciones disponibles. Usalo cuando el usuario pregunte qué dispositivos " \
                         "tiene, cómo están, o necesite saber qué puede hacer con cada uno.",
            parameters: {
              type: "object",
              properties: {},
              required: []
            }
          }
        }
      end
    end
  end
end
