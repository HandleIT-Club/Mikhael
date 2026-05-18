# Mikhael — Personal AI Assistant
# Copyright (C) 2026 Nicolás S. Navarro
# Licensed under AGPL-3.0 — https://www.gnu.org/licenses/agpl-3.0.html
#
# En producción, MQTT_URL es OBLIGATORIA. Mikhael sin Mosquitto no puede
# entregar comandos a los ESP32 — preferimos fallar al boot a descubrirlo
# en producción cuando el primer device intenta recibir un comando.
#
# En development/test no abortamos: corre `bin/setup` para configurarlo.
# En tests, MqttPublisher es siempre mockeado, así que no necesita conexión real.

Rails.application.config.after_initialize do
  next unless Rails.env.production?

  url = ENV["MQTT_URL"].to_s.strip
  if url.blank?
    abort "FATAL: MQTT_URL no configurada. Mikhael necesita Mosquitto para entregar comandos a los devices. Configurá MQTT_URL en .env (mqtt://user:pass@host:1883)."
  end

  begin
    parsed = URI.parse(url)
    raise URI::InvalidURIError, "esquema debe ser mqtt o mqtts" unless %w[mqtt mqtts].include?(parsed.scheme)
    raise URI::InvalidURIError, "host requerido" if parsed.host.blank?
  rescue URI::InvalidURIError => e
    abort "FATAL: MQTT_URL inválida (#{e.message}). Formato esperado: mqtt://user:pass@host:1883"
  end
end
