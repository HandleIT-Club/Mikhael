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
    #
    # Si el device está offline, NO publicamos al broker: Mosquitto sin
    # retained messages tira el publish (el device offline no está
    # suscrito), y reportar "queued: true" sería mentirle al user.
    # Devolvemos { online: false, queued: false } y el AI replica honesto.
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

        unless device.online?
          return offline_observation(device)
        end

        # Si el LLM dio action explícita, no necesitamos DispatchAction —
        # armamos el payload directo y publicamos. Caso fast-path.
        if args["action"].present?
          payload = {
            action:                args["action"],
            value:                 args["value"],
            reason:                "tool call_device explícita",
            requires_confirmation: device.high_security?
          }
          MqttPublishJob.perform_later(device.id, payload)
          return {
            queued:                true,
            online:                true,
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
              online:                true,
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

      private

      def offline_observation(device)
        last_seen = device.last_seen_at ? "última vez conectado #{ActionController::Base.helpers.time_ago_in_words(device.last_seen_at)} atrás" : "nunca se conectó"
        {
          queued:    false,
          online:    false,
          device:    device.name,
          device_id: device.device_id,
          error:     "device_offline",
          message:   "El dispositivo #{device.name} está offline (#{last_seen}). NO se envió el comando — no hay nada conectado para recibirlo. Avisale al usuario y sugerile chequear el firmware/conexión."
        }
      end
    end
  end
end
