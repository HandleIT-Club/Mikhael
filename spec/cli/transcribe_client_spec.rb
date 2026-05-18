require "rails_helper"
require "webmock/rspec"
require "tempfile"
require Rails.root.join("lib/cli/transcribe_client")

RSpec.describe Cli::TranscribeClient do
  let(:url)        { "http://example.test" }
  let(:endpoint)   { "#{url}/api/v1/transcription" }
  let(:token)      { "tok-abc" }
  let(:audio_path) { Tempfile.new([ "voice", ".wav" ]).tap { |t| t.write("fake-audio"); t.close }.path }

  subject(:client) { described_class.new(url: url, api_token: token) }

  describe "#transcribe" do
    it "manda multipart al endpoint API con Bearer y devuelve el texto" do
      stub_request(:post, endpoint)
        .to_return(status: 200, body: { text: "hola Mikhael" }.to_json, headers: { "Content-Type" => "application/json" })

      result = client.transcribe(audio_path)
      expect(result).to eq("hola Mikhael")
      expect(WebMock).to have_requested(:post, endpoint)
        .with(headers: { "Authorization" => "Bearer #{token}" })
    end

    it "lanza TranscribeError si el archivo no existe" do
      expect { client.transcribe("/no/existe.wav") }.to raise_error(described_class::TranscribeError, /no encuentro/)
    end

    it "lanza TranscribeError con razón cuando el server devuelve 422 con JSON" do
      stub_request(:post, endpoint)
        .to_return(status: 422, body: { error: "too_large" }.to_json)
      expect { client.transcribe(audio_path) }.to raise_error(described_class::TranscribeError, /too_large/)
    end

    it "incluye el body parcial cuando 422 devuelve HTML en vez de JSON (debug page)" do
      stub_request(:post, endpoint)
        .to_return(status: 422, body: "<html>InvalidAuthenticityToken</html>")
      expect { client.transcribe(audio_path) }
        .to raise_error(described_class::TranscribeError, /InvalidAuthenticityToken/)
    end

    it "lanza 401 explícito si el Bearer es inválido" do
      stub_request(:post, endpoint).to_return(status: 401, body: "")
      expect { client.transcribe(audio_path) }.to raise_error(described_class::TranscribeError, /401/)
    end

    it "lanza TranscribeError cuando Whisper alcanza el límite diario (429)" do
      stub_request(:post, endpoint).to_return(status: 429, body: "")
      expect { client.transcribe(audio_path) }.to raise_error(described_class::TranscribeError, /límite/i)
    end

    it "lanza TranscribeError si la transcripción vino vacía" do
      stub_request(:post, endpoint).to_return(status: 200, body: { text: "" }.to_json)
      expect { client.transcribe(audio_path) }.to raise_error(described_class::TranscribeError, /vacía/)
    end
  end
end
