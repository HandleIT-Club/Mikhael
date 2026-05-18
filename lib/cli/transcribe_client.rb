# Mikhael — Personal AI Assistant
# Copyright (C) 2026 Nicolás S. Navarro
# Licensed under AGPL-3.0 — https://www.gnu.org/licenses/agpl-3.0.html

# Cliente HTTP minimalista para mandar el audio grabado al endpoint web
# /conversations/:id/messages/transcribe (que llama a Groq Whisper).
#
# Se usa multipart/form-data manual para no depender de gemas extra (el CLI
# corre fuera del bundler de Rails y queremos mantenerlo liviano).

require "net/http"
require "json"
require "securerandom"

module Cli
  class TranscribeClient
    TranscribeError = Class.new(StandardError)

    def initialize(url:, conversation_id:, api_token:)
      @url             = url
      @conversation_id = conversation_id
      @token           = api_token
    end

    # path: archivo .wav/.ogg/.mp3 local con el audio.
    # Devuelve el texto transcripto. Lanza TranscribeError si algo falla.
    def transcribe(path)
      raise TranscribeError, "no encuentro el archivo de audio (#{path})" unless File.exist?(path)

      boundary = "----MikhaelCLI#{SecureRandom.hex(8)}"
      body     = build_multipart(path, boundary)

      uri = URI("#{@url}/conversations/#{@conversation_id}/messages/transcribe")
      req = Net::HTTP::Post.new(uri)
      req["Authorization"] = "Bearer #{@token}"
      req["Content-Type"]  = "multipart/form-data; boundary=#{boundary}"
      req.body             = body

      res = Net::HTTP.start(uri.host, uri.port, open_timeout: 5, read_timeout: 60) { |http| http.request(req) }

      case res.code.to_i
      when 200
        text = (JSON.parse(res.body)["text"] rescue nil).to_s.strip
        raise TranscribeError, "transcripción vacía" if text.empty?
        text
      when 422
        reason = JSON.parse(res.body)["error"] rescue "rechazado"
        raise TranscribeError, "audio rechazado: #{reason}"
      when 429
        raise TranscribeError, "Whisper alcanzó el límite diario. Probá más tarde."
      when 503
        raise TranscribeError, "Whisper no está configurado en el server."
      else
        raise TranscribeError, "server respondió #{res.code}"
      end
    end

    private

    def build_multipart(path, boundary)
      crlf = "\r\n"
      body = +"--#{boundary}#{crlf}"
      body << %(Content-Disposition: form-data; name="audio"; filename="#{File.basename(path)}"#{crlf})
      body << %(Content-Type: #{mime_for(path)}#{crlf}#{crlf})
      body << File.binread(path)
      body << "#{crlf}--#{boundary}--#{crlf}"
      body.force_encoding("BINARY")
    end

    def mime_for(path)
      case File.extname(path).downcase
      when ".wav"  then "audio/wav"
      when ".ogg"  then "audio/ogg"
      when ".mp3"  then "audio/mpeg"
      when ".m4a"  then "audio/m4a"
      when ".flac" then "audio/flac"
      else "application/octet-stream"
      end
    end
  end
end
