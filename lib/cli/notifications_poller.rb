# Mikhael — Personal AI Assistant
# Copyright (C) 2026 Nicolás S. Navarro
# Licensed under AGPL-3.0 — https://www.gnu.org/licenses/agpl-3.0.html

# Polling de /api/v1/notifications desde el CLI. Corre en un thread aparte
# durante el chat_loop: cada N segundos pide al server las notifs pendientes
# del current_user y las imprime en stderr (para no interferir con el prompt
# de readline en stdout).
#
# Antes los recordatorios del CLI no llegaban — ExecuteReminderJob solo iba
# a Telegram. Ahora persiste Notifications en DB y este poller las consume.
#
# Uso típico desde bin/mikhael:
#
#   poller = Cli::NotificationsPoller.new(
#     url:       MIKHAEL_URL,
#     api_token: RailsClient.api_token,
#     interval:  5,
#     on_notification: ->(notif) { puts "🔔 #{notif['payload']['text']}" }
#   )
#   poller.start  # spawnea thread
#   ...
#   poller.stop

require "net/http"
require "json"
require "uri"

module Cli
  class NotificationsPoller
    DEFAULT_INTERVAL = 5

    def initialize(url:, api_token:, interval: DEFAULT_INTERVAL, on_notification: nil, logger: nil)
      @url      = url
      @token    = api_token
      @interval = interval
      @callback = on_notification
      @logger   = logger
      @running  = false
      @thread   = nil
      @since_id = 0
    end

    def start
      return if @running || @token.to_s.strip.empty?
      @running = true
      @thread = Thread.new { loop_poll }
      self
    end

    def stop
      @running = false
      @thread&.join(@interval + 1)
      nil
    end

    def running?
      @running && @thread&.alive?
    end

    # Hace UN poll y devuelve el array de notifications recibidas.
    # Expuesto público para tests y para "refresh manual" desde el CLI.
    def poll_once
      uri = URI("#{@url}/api/v1/notifications")
      uri.query = URI.encode_www_form(since: @since_id) if @since_id.positive?

      req = Net::HTTP::Get.new(uri)
      req["Authorization"] = "Bearer #{@token}"
      req["Accept"]        = "application/json"

      res = Net::HTTP.start(uri.host, uri.port, open_timeout: 3, read_timeout: 10) { |http| http.request(req) }
      return [] unless res.is_a?(Net::HTTPSuccess)

      data = JSON.parse(res.body) rescue { "notifications" => [] }
      notifications = Array(data["notifications"])
      notifications.each do |n|
        @since_id = n["id"] if n["id"].to_i > @since_id
        @callback&.call(n)
      end
      notifications
    rescue StandardError => e
      @logger&.call("[poller] #{e.class}: #{e.message}")
      []
    end

    private

    def loop_poll
      while @running
        poll_once
        sleep @interval
      end
    end
  end
end
