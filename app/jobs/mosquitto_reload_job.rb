# Mikhael — Personal AI Assistant
# Copyright (C) 2026 Nicolás S. Navarro
# Licensed under AGPL-3.0 — https://www.gnu.org/licenses/agpl-3.0.html
require "open3"
require "fileutils"

# Sincroniza el archivo `passwd` de Mosquitto con los Devices vivos en la DB
# y reescribe el `acl` para que cada device user solo pueda hablar de su
# propio tópico. Después manda SIGHUP al broker para recargar la config.
#
# IMPORTANTE — argumentos:
# Para `:add`/`:rotate` el caller DEBE invocar `perform_now`, no `perform_later`.
# Solid Queue persiste los argumentos del job en la DB; un `plain_password`
# en `arguments` quedaría visible en la tabla. Con `perform_now` el plain
# queda solo en memoria del proceso.
# Para `:remove` no hace falta plain — `perform_later` es OK.
#
# Paths (ENV):
#   MOSQUITTO_PASSWD_FILE — default tmp/mosquitto/passwd
#   MOSQUITTO_ACL_FILE    — default tmp/mosquitto/acl
class MosquittoReloadJob < ApplicationJob
  queue_as :default

  DEFAULT_PASSWD_PATH = Rails.root.join("tmp/mosquitto/passwd").to_s
  DEFAULT_ACL_PATH    = Rails.root.join("tmp/mosquitto/acl").to_s

  def perform(action:, device_id: nil, username: nil, plain_password: nil)
    case action.to_sym
    when :add, :rotate
      device = Device.find(device_id)
      raise ArgumentError, "plain_password requerido para :#{action}" if plain_password.blank?
      raise ArgumentError, "device sin mqtt_username" if device.mqtt_username.blank?
      apply_passwd(device.mqtt_username, plain_password)
    when :remove
      # Para :remove el device puede haber sido borrado ya — recibimos el
      # username como argumento explícito.
      raise ArgumentError, "username requerido para :remove" if username.blank?
      remove_passwd(username)
    else
      raise ArgumentError, "action inválida: #{action.inspect}"
    end

    rebuild_acl
    reload_broker
  end

  private

  def passwd_path
    ENV["MOSQUITTO_PASSWD_FILE"].presence || DEFAULT_PASSWD_PATH
  end

  def acl_path
    ENV["MOSQUITTO_ACL_FILE"].presence || DEFAULT_ACL_PATH
  end

  def apply_passwd(username, plain)
    ensure_passwd_file!
    # `-b` = batch mode (toma password como argumento, no por stdin).
    # Agrega el user si no existe, o actualiza si existe.
    # Invocamos como array → NO pasa por shell, no hay riesgo de injection.
    output, status = Open3.capture2e("mosquitto_passwd", "-b", passwd_path, username, plain)
    unless status.success?
      raise "mosquitto_passwd failed: #{output.strip.truncate(200)}"
    end
    Rails.logger.info("MosquittoReloadJob: passwd upserted user=#{username}")
  end

  def remove_passwd(username)
    return unless File.exist?(passwd_path)
    output, status = Open3.capture2e("mosquitto_passwd", "-D", passwd_path, username)
    unless status.success?
      Rails.logger.warn("MosquittoReloadJob: mosquitto_passwd -D failed para #{username}: #{output.strip}")
    end
  end

  def ensure_passwd_file!
    FileUtils.mkdir_p(File.dirname(passwd_path))
    FileUtils.touch(passwd_path) unless File.exist?(passwd_path)
  end

  # ACL = admin readwrite # + cada device user limitado a sus dos tópicos.
  # Reescrito completo desde la DB cada vez — la tabla es chica.
  def rebuild_acl
    FileUtils.mkdir_p(File.dirname(acl_path))
    lines = [
      "# Mikhael — ACL generado por MosquittoReloadJob. NO editar a mano.",
      "user mikhael",
      "topic readwrite #",
      ""
    ]
    Device.where.not(mqtt_username: [ nil, "" ]).find_each do |d|
      lines << "user #{d.mqtt_username}"
      lines << "topic read  #{d.mqtt_command_topic}"
      lines << "topic write #{d.mqtt_state_topic}"
      lines << ""
    end
    File.write(acl_path, lines.join("\n"))
    Rails.logger.info("MosquittoReloadJob: ACL regenerado en #{acl_path}")
  end

  # SIGHUP al proceso de Mosquitto para recargar passwd + acl. Best-effort:
  # si Mosquitto corre en Docker (con compose), Process.kill HUP local NO va
  # a llegar al contenedor — el admin debe correr `docker compose kill -s
  # HUP mosquitto` o esperar al restart del próximo deploy.
  def reload_broker
    pids = `pgrep -x mosquitto 2>/dev/null`.split.map(&:to_i).reject(&:zero?)
    if pids.any?
      pids.each { |pid| Process.kill("HUP", pid) }
      Rails.logger.info("MosquittoReloadJob: SIGHUP enviado a PIDs #{pids.inspect}")
    else
      Rails.logger.info("MosquittoReloadJob: no encontré mosquitto local — si corre en Docker, `docker compose kill -s HUP mosquitto`")
    end
  rescue Errno::ESRCH, Errno::EPERM => e
    Rails.logger.warn("MosquittoReloadJob: no pude enviar SIGHUP: #{e.message}")
  end
end
