# Mikhael — Personal AI Assistant
# Copyright (C) 2026 Nicolás S. Navarro
# Licensed under AGPL-3.0 — https://www.gnu.org/licenses/agpl-3.0.html
class Device < ApplicationRecord
  SECURITY_LEVELS = %w[normal high].freeze
  ONLINE_THRESHOLD = 2.minutes

  # Actions persistidas como JSON array (antes era CSV — frágil para nombres
  # con comas y serialización inconsistente). Default a [] para que sea
  # siempre un Array y nunca nil.
  serialize :actions, coder: JSON, type: Array

  # Credenciales MQTT per-device. Plain password se genera UNA VEZ al crear y
  # se muestra en la vista. Guardamos sólo el digest (bcrypt). El plain también
  # se inscribe en el archivo passwd de Mosquitto vía MosquittoReloadJob.
  attr_accessor :mqtt_password_plain
  has_secure_password :mqtt_password, validations: false

  validates :device_id,      presence: true, uniqueness: true
  validates :name,           presence: true
  validates :system_prompt,  presence: true
  validates :security_level, inclusion: { in: SECURITY_LEVELS }
  validates :token,          presence: true, uniqueness: true

  before_validation :generate_token, on: :create
  before_validation :generate_mqtt_credentials, on: :create
  before_validation :normalize_actions

  # Compat: el caller (forms, AssistantContext, etc.) sigue llamando
  # actions_list y esperando un Array. Ahora actions ya ES un Array, así que
  # solo limpiamos defensivamente.
  def actions_list
    Array(actions).map(&:to_s).map(&:strip).reject(&:empty?)
  end

  def high_security?
    security_level == "high"
  end

  def online?
    last_seen_at.present? && last_seen_at >= ONLINE_THRESHOLD.ago
  end

  def touch_last_seen!
    update_column(:last_seen_at, Time.current)
  end

  def regenerate_token!
    update!(token: SecureRandom.hex(32))
  end

  # Regenera la credencial MQTT del device. El plain queda en memoria
  # (mqtt_password_plain) para que el caller la muestre UNA VEZ al usuario.
  # El digest se persiste; el caller debe encolar MosquittoReloadJob para
  # actualizar el archivo passwd del broker.
  def regenerate_mqtt_password!
    self.mqtt_password_plain = SecureRandom.urlsafe_base64(24)
    self.mqtt_password       = mqtt_password_plain
    save!
    mqtt_password_plain
  end

  # Tópico MQTT donde Mikhael publica comandos para este device.
  def mqtt_command_topic
    "mikhael/devices/#{device_id}/command"
  end

  # Tópico MQTT donde el device publica su estado/respuestas.
  def mqtt_state_topic
    "mikhael/devices/#{device_id}/state"
  end

  def actions=(value)
    super(value.is_a?(Array) ? value : value.to_s.split(",").map(&:strip).reject(&:empty?))
  end

  private

  def generate_token
    self.token ||= SecureRandom.hex(32)
  end

  # Username slug-friendly único basado en device_id. Se setea solo en create
  # y queda fijo después. Si choca con otro device, se sufija con un nonce
  # corto (extremadamente improbable pero defensivo).
  def generate_mqtt_credentials
    return if mqtt_username.present?
    base = device_id.to_s.parameterize.presence || "device"
    candidate = "device_#{base}"
    candidate = "#{candidate}_#{SecureRandom.hex(3)}" if self.class.exists?(mqtt_username: candidate)
    self.mqtt_username = candidate

    self.mqtt_password_plain = SecureRandom.urlsafe_base64(24)
    self.mqtt_password = mqtt_password_plain
  end

  def normalize_actions
    self.actions = Array(actions).map(&:to_s).map(&:strip).reject(&:empty?)
  end
end
