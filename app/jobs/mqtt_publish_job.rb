# Mikhael — Personal AI Assistant
# Copyright (C) 2026 Nicolás S. Navarro
# Licensed under AGPL-3.0 — https://www.gnu.org/licenses/agpl-3.0.html

# Publica al broker MQTT desde un job en lugar de inline en el request.
#
# Antes: ActionsController llamaba a MqttPublisher.publish sync — si Mosquitto
# tardaba o estaba caído, el request entero bloqueaba. Y si fallaba la conexión,
# el mensaje se perdía sin reintentos.
#
# Ahora: cada caller encola este job. Si Mosquitto está caído (ECONNREFUSED,
# SocketError) o devuelve error, ActiveJob reintenta con backoff exponencial.
# Cuando Mosquitto vuelve, Solid Queue redispara los jobs pendientes y el
# comando llega — entrega garantizada sin perder mensajes.
class MqttPublishJob < ApplicationJob
  queue_as :default

  # Reintentos exponenciales para errores transitorios. Después de 5 intentos
  # (~30s acumulados con polynomially_longer) damos por perdido y logueamos.
  retry_on Errno::ECONNREFUSED, wait: :polynomially_longer, attempts: 5
  retry_on SocketError,         wait: :polynomially_longer, attempts: 5
  retry_on MQTT::Exception,     wait: :polynomially_longer, attempts: 5

  def perform(device_id, payload)
    device = Device.find_by(id: device_id)
    unless device
      Rails.logger.warn("MqttPublishJob: device ##{device_id} no encontrado — abortando publish.")
      return
    end

    # Active Job serializa hashes con string keys; los callers de MqttPublisher
    # esperan symbol keys (response[:action], etc.). Re-simbolizamos para
    # mantener el contrato.
    normalized = payload.respond_to?(:symbolize_keys) ? payload.symbolize_keys : payload
    MqttPublisher.publish(device, normalized)
  end
end
