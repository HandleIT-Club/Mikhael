require "rails_helper"

RSpec.describe Ai::WhisperUploadValidator do
  describe ".validate_uploaded_file" do
    let(:valid_file) do
      instance_double(ActionDispatch::Http::UploadedFile,
                      size: 100_000,
                      content_type: "audio/ogg",
                      original_filename: "voice.ogg")
    end

    it "acepta un upload válido (size + MIME OK)" do
      expect(described_class.validate_uploaded_file(valid_file).ok?).to be(true)
    end

    it "rechaza si el archivo es nil" do
      result = described_class.validate_uploaded_file(nil)
      expect(result.ok?).to be(false)
      expect(result.reason).to eq(:empty)
    end

    it "rechaza si el archivo está vacío (size=0)" do
      empty = instance_double(ActionDispatch::Http::UploadedFile, size: 0, content_type: "audio/ogg")
      result = described_class.validate_uploaded_file(empty)
      expect(result.ok?).to be(false)
      expect(result.reason).to eq(:empty)
    end

    it "rechaza si supera 25 MB (defensa anti-OOM)" do
      huge = instance_double(ActionDispatch::Http::UploadedFile,
                             size: described_class::MAX_BYTES + 1,
                             content_type: "audio/ogg")
      result = described_class.validate_uploaded_file(huge)
      expect(result.ok?).to be(false)
      expect(result.reason).to eq(:too_large)
    end

    it "rechaza MIME types fuera del allowlist (un atacante mandando un PDF)" do
      bad = instance_double(ActionDispatch::Http::UploadedFile,
                            size: 1_000,
                            content_type: "application/pdf")
      result = described_class.validate_uploaded_file(bad)
      expect(result.ok?).to be(false)
      expect(result.reason).to eq(:bad_mime)
    end

    it "acepta los MIME comunes (ogg, mp3, wav, webm, mp4, flac)" do
      %w[audio/ogg audio/mpeg audio/wav audio/webm audio/mp4 audio/flac].each do |mime|
        file = instance_double(ActionDispatch::Http::UploadedFile, size: 1_000, content_type: mime)
        expect(described_class.validate_uploaded_file(file).ok?).to be(true), "esperaba aceptar #{mime}"
      end
    end

    # Browsers reportan MIME con sufijo de codec — antes los rechazábamos por
    # exact match contra la allowlist y el botón de voz no funcionaba.
    it "acepta MIME con sufijo de codec (Chrome/Firefox/Safari)" do
      mime_with_codec = [
        "audio/webm;codecs=opus",        # Chrome
        "audio/ogg;codecs=opus",         # Firefox
        "audio/mp4;codecs=mp4a.40.2",    # Safari
        "audio/webm; codecs=opus"        # con espacio
      ]
      mime_with_codec.each do |mime|
        file = instance_double(ActionDispatch::Http::UploadedFile, size: 1_000, content_type: mime)
        expect(described_class.validate_uploaded_file(file).ok?).to be(true), "esperaba aceptar #{mime}"
      end
    end

    it "es case-insensitive con el MIME (algunos browsers usan 'Audio/WEBM')" do
      file = instance_double(ActionDispatch::Http::UploadedFile, size: 1_000, content_type: "Audio/WEBM;Codecs=OPUS")
      expect(described_class.validate_uploaded_file(file).ok?).to be(true)
    end
  end

  describe ".validate_telegram_voice" do
    it "acepta un voice válido" do
      voice = { "duration" => 5, "file_size" => 10_000, "mime_type" => "audio/ogg" }
      expect(described_class.validate_telegram_voice(voice).ok?).to be(true)
    end

    it "rechaza si la duración supera 5 minutos" do
      voice = { "duration" => 301, "file_size" => 10_000, "mime_type" => "audio/ogg" }
      result = described_class.validate_telegram_voice(voice)
      expect(result.ok?).to be(false)
      expect(result.reason).to eq(:too_long)
    end

    it "rechaza si file_size supera 25 MB" do
      voice = { "duration" => 5, "file_size" => described_class::MAX_BYTES + 1, "mime_type" => "audio/ogg" }
      result = described_class.validate_telegram_voice(voice)
      expect(result.ok?).to be(false)
      expect(result.reason).to eq(:too_large)
    end

    it "rechaza MIME no soportado" do
      voice = { "duration" => 5, "file_size" => 10_000, "mime_type" => "video/mp4" }
      result = described_class.validate_telegram_voice(voice)
      expect(result.ok?).to be(false)
      expect(result.reason).to eq(:bad_mime)
    end

    it "permite voice sin mime_type explícito (Telegram a veces lo omite)" do
      voice = { "duration" => 5, "file_size" => 10_000 }
      expect(described_class.validate_telegram_voice(voice).ok?).to be(true)
    end

    it "permite file_size=0 (Telegram a veces no lo manda)" do
      voice = { "duration" => 5, "mime_type" => "audio/ogg" }
      expect(described_class.validate_telegram_voice(voice).ok?).to be(true)
    end
  end
end
