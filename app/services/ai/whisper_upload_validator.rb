# Mikhael — Personal AI Assistant
# Copyright (C) 2026 Nicolás S. Navarro
# Licensed under AGPL-3.0 — https://www.gnu.org/licenses/agpl-3.0.html
module Ai
  # Valida que un upload destinado a Whisper es seguro de procesar.
  # Antes el endpoint `/transcribe` aceptaba cualquier cosa: un POST con
  # 5 GB de audio te volaba la memoria del proceso. Esto pone un techo
  # explícito antes de cargar el archivo en memoria o mandarlo a Groq.
  #
  # Groq Whisper acepta hasta 25 MB y audio de hasta varias horas, pero
  # para Mikhael (uso personal/equipo chico) limitamos a 5 minutos y 25 MB.
  class WhisperUploadValidator
    MAX_BYTES = 25 * 1024 * 1024  # 25 MB
    MAX_DURATION_SECONDS = 5 * 60 # 5 minutos

    # MIME types que Groq Whisper acepta. Allowlist explícita — si el
    # browser/Telegram manda algo raro, lo rechazamos.
    ALLOWED_MIME_TYPES = %w[
      audio/ogg
      audio/oga
      audio/opus
      audio/mpeg
      audio/mp3
      audio/wav
      audio/x-wav
      audio/webm
      audio/mp4
      audio/m4a
      audio/x-m4a
      audio/flac
    ].freeze

    Result = Data.define(:ok, :reason) do
      def ok? = ok
    end

    def self.ok(...)        = Result.new(ok: true, reason: nil)
    def self.fail(reason)   = Result.new(ok: false, reason: reason)

    # Upload HTTP (ActionDispatch::Http::UploadedFile).
    # No conocemos duración sin parsear header → solo size + MIME.
    def self.validate_uploaded_file(file)
      return self.fail(:empty) if file.nil? || (file.respond_to?(:size) && file.size.zero?)
      return self.fail(:too_large) if file.size > MAX_BYTES
      return self.fail(:bad_mime) unless mime_allowed?(file.content_type)
      ok
    end

    # Voice de Telegram (hash de la API).
    # Telegram ya nos da duration y file_size en la metadata — antes de
    # descargar el archivo podemos cortar.
    def self.validate_telegram_voice(voice)
      duration = voice["duration"].to_i
      return self.fail(:too_long) if duration > MAX_DURATION_SECONDS
      size = voice["file_size"].to_i
      return self.fail(:too_large) if size.positive? && size > MAX_BYTES
      mime = voice["mime_type"].to_s
      return self.fail(:bad_mime) if mime.present? && !mime_allowed?(mime)
      ok
    end

    # Browsers reportan mime con sufijos de codec ("audio/webm;codecs=opus" en
    # Chrome/Firefox, "audio/mp4;codecs=mp4a" en Safari). Stripeamos el `;...`
    # antes de comparar contra la allowlist, sino rechazamos audio válido.
    def self.mime_allowed?(content_type)
      return false if content_type.blank?
      base = content_type.to_s.downcase.split(";").first.strip
      ALLOWED_MIME_TYPES.include?(base)
    end
  end
end
