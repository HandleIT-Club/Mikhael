require "rails_helper"

RSpec.describe "Api::V1::Transcription", type: :request do
  let(:user)         { create(:user) }
  let(:headers)      { { "Authorization" => "Bearer #{user.api_token}", "Accept" => "application/json" } }
  let(:audio_file)   { Rack::Test::UploadedFile.new(StringIO.new("fake-audio"), "audio/webm", true, original_filename: "voice.webm") }
  let(:whisper)      { instance_double(Ai::WhisperClient) }

  before do
    allow(Ai::WhisperClient).to receive(:new).and_return(whisper)
  end

  describe "POST /api/v1/transcription" do
    it "responde 200 con el texto cuando Whisper transcribe OK (Bearer auth, sin CSRF)" do
      allow(whisper).to receive(:transcribe).and_return(Dry::Monads::Success("apagá la luz"))
      post "/api/v1/transcription", params: { audio: audio_file }, headers: headers

      expect(response).to have_http_status(:ok)
      expect(JSON.parse(response.body)["text"]).to eq("apagá la luz")
    end

    it "rechaza 401 sin Bearer token" do
      post "/api/v1/transcription", params: { audio: audio_file }
      expect(response).to have_http_status(:unauthorized)
    end

    it "rechaza 400 si no se envía audio" do
      post "/api/v1/transcription", headers: headers
      expect(response).to have_http_status(:bad_request)
      expect(JSON.parse(response.body)["error"]).to eq("no_audio")
    end

    it "rechaza 422 con razón JSON cuando el validator rechaza el upload" do
      allow(Ai::WhisperUploadValidator).to receive(:validate_uploaded_file)
        .and_return(Ai::WhisperUploadValidator::Result.new(ok: false, reason: :too_large))
      post "/api/v1/transcription", params: { audio: audio_file }, headers: headers
      expect(response).to have_http_status(:unprocessable_content)
      expect(JSON.parse(response.body)["error"]).to eq("too_large")
    end

    it "devuelve 429 cuando Whisper alcanza el límite diario" do
      allow(whisper).to receive(:transcribe).and_return(Dry::Monads::Failure(:rate_limited))
      post "/api/v1/transcription", params: { audio: audio_file }, headers: headers
      expect(response).to have_http_status(:too_many_requests)
    end

    it "devuelve 503 cuando Whisper no está configurado" do
      allow(whisper).to receive(:transcribe).and_return(Dry::Monads::Failure(:whisper_unavailable))
      post "/api/v1/transcription", params: { audio: audio_file }, headers: headers
      expect(response).to have_http_status(:service_unavailable)
    end
  end
end
