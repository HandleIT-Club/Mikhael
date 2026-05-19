# Mikhael — Personal AI Assistant
# Copyright (C) 2026 Nicolás S. Navarro
# Licensed under AGPL-3.0 — https://www.gnu.org/licenses/agpl-3.0.html
module Tools
  module Handlers
    # Handler para la tool call_device. Wrappea el path existente:
    # DispatchAction (resolver la action si solo viene context) → MqttPublishJob.
    #
    # Devuelve un hash serializable con el comando que se encoló — el LLM va
    # a usar este result para confirmar al user qué se ejecutó.
    class CallDeviceHandler
      def initialize(user:, surface:, conversation:)
        @user         = user
        @surface      = surface
        @conversation = conversation
      end

      def call(args)
        device_id = args["device_id"].to_s
        device    = Device.find_by(device_id: device_id)

        # Policy.authorize! ya valida que existe; chequear igual para defensa en profundidad.
        return { error: "device_not_found", device_id: device_id } unless device

        # Si el LLM dio action explícita, no necesitamos DispatchAction —
        # armamos el payload directo y publicamos. Caso fast-path.
        if args["action"].present?
          payload = {
            action:                 args["action"],
            value:                  args["value"],
            reason:                 "tool call_device explícita",
            requires_confirmation:  device.high_security?
          }
          MqttPublishJob.perform_later(device.id, payload)
          return {
            queued:                true,
            device:                device.name,
            device_id:             device.device_id,
            action:                payload[:action],
            value:                 payload[:value],
            requires_confirmation: payload[:requires_confirmation]
          }
        end

        # Sin action explícita: delegar en DispatchAction con el context del LLM.
        context = args["context"].to_s
        result  = DispatchAction.new.call(device: device, context: context, trusted: true)

        result.either(
          ->(response) {
            MqttPublishJob.perform_later(device.id, response)
            {
              queued:                true,
              device:                device.name,
              device_id:             device.device_id,
              action:                response[:action],
              value:                 response[:value],
              reason:                response[:reason],
              requires_confirmation: response[:requires_confirmation]
            }
          },
          ->(error) {
            { error: error.to_s, device_id: device.device_id }
          }
        )
      end
    end
  end
end
