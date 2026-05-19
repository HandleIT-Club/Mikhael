# Mikhael — Personal AI Assistant
# Copyright (C) 2026 Nicolás S. Navarro
# Licensed under AGPL-3.0 — https://www.gnu.org/licenses/agpl-3.0.html
require_relative "definitions/list_devices"
require_relative "definitions/call_device"
require_relative "definitions/create_reminder"

module Tools
  # Registro central de las tools que Mikhael expone al LLM. Cada definition
  # tiene su schema OpenAI + el handler que la ejecuta. El registry produce
  # el array de schemas que va al campo `tools:` del request, y resuelve
  # `tool_name → handler class` cuando llega un tool_call.
  #
  # Hoy es estático (3 tools hardcoded). v3.2 podría hacerlo dinámico per-user
  # (ej. cargar tools de plugins) — pero esa flexibilidad NO se justifica aún.
  class Registry
    ALL_DEFINITIONS = [
      Definitions::ListDevices,
      Definitions::CallDevice,
      Definitions::CreateReminder
    ].freeze

    class << self
      # Array de schemas en formato OpenAI tools — directo para el request body.
      # `user:` y `surface:` se aceptan para que en v3.3 podamos filtrar por
      # permissions (ej. ocultar call_device a viewers). Hoy se ignoran.
      def openai_schema_for(user:, surface:)
        ALL_DEFINITIONS.map(&:openai_schema)
      end

      def handler_for(tool_name)
        definition = ALL_DEFINITIONS.find { |d| d.name == tool_name.to_s }
        raise ArgumentError, "Tool desconocida: #{tool_name}" unless definition
        definition.handler
      end

      def names
        ALL_DEFINITIONS.map(&:name)
      end
    end
  end
end
