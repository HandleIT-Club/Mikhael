# Mikhael — Personal AI Assistant
# Copyright (C) 2026 Nicolás S. Navarro
# Licensed under AGPL-3.0 — https://www.gnu.org/licenses/agpl-3.0.html
class MqttPublisher
  TOPIC_PREFIX = "mikhael/devices".freeze

  # NO hay short-circuit `return unless url`. MQTT_URL es obligatoria a nivel
  # de boot (config/initializers/mqtt_check.rb valida en producción).
  #
  # No rescatamos excepciones acá: el caller (MqttPublishJob) decide qué hacer
  # con fallos transitorios (retry_on MQTT::Exception, ECONNREFUSED, SocketError).
  # Si la config falta o es inválida, la excepción burbujea y se ve en logs.
  def self.publish(device, payload)
    topic = "#{TOPIC_PREFIX}/#{device.device_id}/command"
    MQTT::Client.connect(ENV["MQTT_URL"].to_s) do |client|
      client.publish(topic, payload.to_json, retain: false, qos: 1)
    end
    Rails.logger.info("MQTT → #{topic}: #{payload.to_json}")
  end
end
