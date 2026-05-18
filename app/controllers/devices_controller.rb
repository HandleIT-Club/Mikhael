# Mikhael — Personal AI Assistant
# Copyright (C) 2026 Nicolás S. Navarro
# Licensed under AGPL-3.0 — https://www.gnu.org/licenses/agpl-3.0.html
class DevicesController < ApplicationController
  include AdminAuthorization

  before_action :require_admin!
  before_action :set_device, only: %i[update destroy regenerate_token command]

  def index
    @devices = Device.order(:name)
    @new_device = Device.new
    @reveal_token = flash[:reveal_token]
    @reveal_device_id = flash[:reveal_device_id]
    @reveal_mqtt_password = flash[:reveal_mqtt_password]
    @reveal_mqtt_username = flash[:reveal_mqtt_username]
  end

  def create
    @device = Device.new(device_params)
    if @device.save
      # Sincroniza el broker AHORA con la credencial plain en memoria.
      # `perform_now` evita que el plain quede persistido en Solid Queue.
      mqtt_plain = @device.mqtt_password_plain
      sync_mosquitto_for_creation(@device, mqtt_plain)

      redirect_to devices_path,
                  notice: "Dispositivo creado. Guardá el token y la credencial MQTT — solo se muestran una vez.",
                  flash: {
                    reveal_token:         @device.token,
                    reveal_device_id:     @device.id,
                    reveal_mqtt_username: @device.mqtt_username,
                    reveal_mqtt_password: mqtt_plain
                  }
    else
      @devices = Device.order(:name)
      @new_device = @device
      render :index, status: :unprocessable_entity
    end
  end

  def update
    if @device.update(device_params)
      redirect_to devices_path, notice: "#{@device.name} actualizado."
    else
      redirect_to devices_path, alert: @device.errors.full_messages.to_sentence
    end
  end

  def destroy
    username = @device.mqtt_username
    @device.destroy
    MosquittoReloadJob.perform_later(action: :remove, username: username) if username.present?
    redirect_to devices_path, status: :see_other
  end

  def command
    message = params[:message].to_s.strip
    @last_message = message

    if message.blank?
      @command_error = "El mensaje no puede estar vacío."
    else
      result = DispatchAction.new.call(device: @device, context: message, trusted: true)
      result.either(
        ->(response) { @command_result = response; MqttPublishJob.perform_later(@device.id, response) },
        ->(_error)   { @command_error  = "No se pudo obtener una respuesta. Intentá de nuevo." }
      )
    end

    render turbo_stream: turbo_stream.replace(
      "device-cmd-#{@device.id}",
      partial: "devices/command_frame",
      locals:  { device: @device, result: @command_result, error: @command_error, last_message: @last_message }
    )
  end

  def regenerate_token
    @device.regenerate_token!
    redirect_to devices_path,
                notice: "Token regenerado. Guardalo — solo se muestra una vez.",
                flash: { reveal_token: @device.token, reveal_device_id: @device.id }
  end

  private

  def set_device
    @device = Device.find(params[:id])
  end

  def device_params
    params.expect(device: %i[device_id name system_prompt security_level actions])
  end

  # Encolamos sincrónicamente (`perform_now`) porque el plain password vive
  # solo en memoria del request — pasarlo via Solid Queue lo persistiría en
  # `solid_queue_jobs.arguments`, exactamente lo que queremos evitar.
  # Si Mosquitto está caído, el operador rebuildea con `bin/rails mqtt:resync`
  # (cuando la mqtt:rebuild_credentials task exista — TODO v3).
  def sync_mosquitto_for_creation(device, plain)
    MosquittoReloadJob.perform_now(
      action:         :add,
      device_id:      device.id,
      plain_password: plain
    )
  rescue => e
    Rails.logger.error("DevicesController#create: Mosquitto sync falló: #{e.class} #{e.message}")
    # No interrumpimos el flujo del usuario — el device se creó, la credencial
    # MQTT está en DB y la pantalla siguiente muestra el snippet. El admin
    # puede correr `bin/rails mqtt:resync` o regenerar la credencial.
  end
end
