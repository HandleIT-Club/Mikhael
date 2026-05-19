# Mikhael — Personal AI Assistant
# Copyright (C) 2026 Nicolás S. Navarro
# Licensed under AGPL-3.0 — https://www.gnu.org/licenses/agpl-3.0.html
module Tools
  module Handlers
    # Handler para la tool list_devices. Devuelve la lista de devices del
    # sistema con metadata útil para que el LLM decida si llamar call_device
    # o pedir más info al user.
    #
    # `call(args)` recibe el hash de argumentos parseado (vacío en este caso —
    # list_devices no tiene parámetros) y devuelve un hash serializable que
    # se va a meter como observation en la conversación.
    class ListDevicesHandler
      def initialize(user:, surface:, conversation:)
        @user         = user
        @surface      = surface
        @conversation = conversation
      end

      def call(_args)
        devices = Device.order(:name).map do |d|
          {
            device_id:    d.device_id,
            name:         d.name,
            online:       d.online?,
            last_seen_at: d.last_seen_at&.iso8601,
            actions:      d.actions_list,
            security:     d.security_level
          }
        end

        { devices: devices, count: devices.length }
      end
    end
  end
end
