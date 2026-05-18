require "rails_helper"
require "webmock/rspec"
require "tempfile"
require Rails.root.join("lib/cli/transcribe_client")

RSpec.describe Cli::TranscribeClient do
  let(:url)             { "http://example.test" }
  let(:conversation_id) { 7 }
  let(:token)           { "tok-abc" }
  let(:audio_path)      { Tempfile.new([ "voice", ".wav" ]).tap { |t| t.write("fake-audio"); t.close }.path }

  subject(:client) { described_class.new(url: url, conversation_id: conversation_id, api_token: token) }

  describe "#transcribe" do
    it "manda multipart con Bearer token y devuelve el texto" do
      stub_request(:post, "#{url}/conversations/#{conversation_id}/messages/transcribe")
        .to_return(status: 200, body: { text: "hola Mikhael" }.to_json, headers: { "Content-Type" => "application/json" })

      result = client.transcribe(audio_path)
      expect(result).to eq("hola Mikhael")
      expect(WebMock).to have_requested(:post, "#{url}/conversations/#{conversation_id}/messages/transcribe")
        .with(headers: { "Authorization" => "Bearer #{token}" })
    end

    it "lanza TranscribeError si el archivo no existe" do
      expect { client.transcribe("/no/existe.wav") }.to raise_error(described_class::TranscribeError, /no encuentro/)
    end

    it "lanza TranscribeError con razón cuando el server devuelve 422 (audio rechazado)" do
      stub_request(:post, %r{transcribe})
        .to_return(status: 422, body: { error: "too_large" }.to_json)
      expect { client.transcribe(audio_path) }.to raise_error(described_class::TranscribeError, /too_large/)
    end

    it "lanza TranscribeError cuando Whisper alcanza el límite diario (429)" do
      stub_request(:post, %r{transcribe})
        .to_return(status: 429, body: "")
      expect { client.transcribe(audio_path) }.to raise_error(described_class::TranscribeError, /límite/i)
    end

    it "lanza TranscribeError si la transcripción vino vacía" do
      stub_request(:post, %r{transcribe})
        .to_return(status: 200, body: { text: "" }.to_json)
      expect { client.transcribe(audio_path) }.to raise_error(described_class::TranscribeError, /vacía/)
    end
  end
end
