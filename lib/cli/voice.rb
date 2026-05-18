# Mikhael — Personal AI Assistant
# Copyright (C) 2026 Nicolás S. Navarro
# Licensed under AGPL-3.0 — https://www.gnu.org/licenses/agpl-3.0.html

# Captura de audio desde la terminal y envío al endpoint /transcribe.
# El CLI invoca esto cuando el usuario tipea `/voz` o `voz` durante el chat:
# graba hasta que apriete Enter, lo manda a Whisper vía la API, y devuelve
# el texto transcripto para insertarlo como mensaje en la conversación.
#
# Comandos soportados (detecta el primero disponible):
#   - sox/rec  (macOS via `brew install sox`, Linux via package "sox")
#   - arecord  (Linux, alsa-utils)
#   - ffmpeg   (cross-platform, fallback)
#
# Si ninguno está instalado, lanza Cli::Voice::Unavailable con sugerencia
# de instalación.

require "open3"
require "tempfile"

module Cli
  module Voice
    Unavailable = Class.new(StandardError)
    RecordingError = Class.new(StandardError)

    # Probe en orden de preferencia. `[cmd, build_args(path)]` donde build_args
    # devuelve un array de args para Process.spawn que graba a `path` hasta
    # que se manda SIGTERM (o termina por timeout).
    RECORDERS = [
      [ "sox",     ->(path) { [ "sox", "-d", "-r", "16000", "-c", "1", path ] } ],
      [ "rec",     ->(path) { [ "rec", "-r", "16000", "-c", "1", path ] } ],
      [ "arecord", ->(path) { [ "arecord", "-q", "-r", "16000", "-c", "1", "-f", "S16_LE", path ] } ],
      [ "ffmpeg",  ->(path) { [ "ffmpeg", "-loglevel", "quiet", "-f", "avfoundation", "-i", ":0", "-ar", "16000", "-ac", "1", "-y", path ] } ]
    ].freeze

    # Detecta el primer recorder disponible. Devuelve [name, args_builder] o nil.
    def self.available_recorder
      RECORDERS.find { |name, _| which?(name) }
    end

    def self.available?
      !available_recorder.nil?
    end

    def self.install_hint
      case RUBY_PLATFORM
      when /darwin/ then "Instalá sox: `brew install sox`"
      when /linux/  then "Instalá sox o arecord: `sudo apt install sox` o `sudo apt install alsa-utils`"
      else "Instalá sox o ffmpeg para grabar audio desde la terminal."
      end
    end

    # Graba a un archivo temporal. El bloque opcional recibe el PID del
    # proceso de grabación — el caller puede señalizar para detener (ej.
    # cuando el usuario aprieta Enter).
    #
    # Si no se pasa bloque, graba por `max_seconds` y devuelve el path.
    def self.record(max_seconds: 60)
      recorder = available_recorder
      raise Unavailable, install_hint unless recorder

      _name, builder = recorder
      tmp = Tempfile.new([ "mikhael_voice", ".wav" ])
      tmp.close
      path = tmp.path
      # IMPORTANTE: `in: File::NULL` desconecta el stdin del recorder. Sin
      # esto sox/rec hereda el TTY del CLI y "se traga" el Enter que el
      # usuario aprieta para detener la grabación — el caller hace $stdin.gets
      # y nunca recibe nada porque el char fue al recorder. Con stdin nulo,
      # sox graba del default audio device (mic) y el TTY queda libre.
      pid = Process.spawn(*builder.call(path), in: File::NULL, out: File::NULL, err: File::NULL)

      if block_given?
        yield pid
      else
        sleep max_seconds
      end

      stop_recorder(pid)
      raise RecordingError, "el archivo grabado está vacío" if !File.exist?(path) || File.size(path).zero?
      path
    rescue Errno::ESRCH, Errno::ECHILD
      # Proceso ya terminó — OK.
      path
    end

    def self.stop_recorder(pid)
      Process.kill("TERM", pid)
      Process.wait(pid)
    rescue Errno::ESRCH, Errno::ECHILD
      # Ya terminó.
    end

    def self.which?(cmd)
      ENV["PATH"].to_s.split(File::PATH_SEPARATOR).any? do |dir|
        File.executable?(File.join(dir, cmd))
      end
    end
  end
end
