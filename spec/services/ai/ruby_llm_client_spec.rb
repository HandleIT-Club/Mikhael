require "rails_helper"

RSpec.describe Ai::RubyLlmClient do
  subject(:client) { described_class.new(llm_provider: :ollama, our_provider: "ollama", unavailable_failure: :ollama_unavailable) }

  let(:messages) { [ { role: "user", content: "hola" } ] }
  let(:model)    { "llama-3.3-70b" }
  let(:chat)     { instance_double(RubyLLM::Chat) }
  let(:log)      { StringIO.new }

  before do
    # Sustituimos Rails.logger por uno propio SOLO durante este spec.
    # Si lo asignáramos con `Rails.logger = ...` persistiría entre tests y
    # rompería system specs posteriores que dependen de TaggedLogging.
    fake_logger = ActiveSupport::TaggedLogging.new(Logger.new(log))
    allow(Rails).to receive(:logger).and_return(fake_logger)
    allow(RubyLLM).to receive(:chat).and_return(chat)
    allow(chat).to receive(:with_instructions)
    allow(chat).to receive(:add_message)
  end

  describe "#chat — logging en cada rescue" do
    it "loggea cuando Ollama está caído (ECONNREFUSED) — antes era silencioso" do
      allow(chat).to receive(:complete).and_raise(Errno::ECONNREFUSED)

      result = client.chat(messages: messages, model: model)

      expect(result.failure?).to be(true)
      expect(result.failure).to eq(:ollama_unavailable)
      expect(log.string).to include("Ai::RubyLlmClient(ollama)#chat")
      expect(log.string).to include("reason=unreachable")
      expect(log.string).to include("Errno::ECONNREFUSED")
    end

    it "loggea cuando la API key es inválida" do
      allow(chat).to receive(:complete).and_raise(RubyLLM::UnauthorizedError.new("bad key"))

      result = client.chat(messages: messages, model: model)

      expect(result.failure).to eq(:invalid_api_key)
      expect(log.string).to include("reason=invalid_api_key")
    end

    it "loggea cuando hay rate limit" do
      allow(chat).to receive(:complete).and_raise(RubyLLM::RateLimitError.new("429"))

      result = client.chat(messages: messages, model: model)

      expect(result.failure).to eq(:rate_limited)
      expect(log.string).to include("reason=rate_limited")
    end

    it "loggea errores inesperados con reason=ai_error" do
      allow(chat).to receive(:complete).and_raise(StandardError, "boom")

      result = client.chat(messages: messages, model: model)

      expect(result.failure).to eq(:ai_error)
      expect(log.string).to include("reason=ai_error")
      expect(log.string).to include("boom")
    end
  end

  describe "#stream — logging en cada rescue" do
    it "loggea ECONNREFUSED durante streaming" do
      allow(chat).to receive(:complete).and_raise(Errno::ECONNREFUSED)

      result = client.stream(messages: messages, model: model) { |_| }

      expect(result.failure).to eq(:ollama_unavailable)
      expect(log.string).to include("Ai::RubyLlmClient(ollama)#stream")
      expect(log.string).to include("reason=unreachable")
    end
  end
end
