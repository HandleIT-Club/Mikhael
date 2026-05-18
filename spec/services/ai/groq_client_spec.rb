require "rails_helper"

# GroqClient se introdujo en v3.1: antes Groq pasaba por RubyLlmClient
# (slot :openai del gem). Para soportar `tools:` y function calling nativo,
# se mueve a una subclass de OpenAiCompatibleClient con la API directa.
RSpec.describe Ai::GroqClient do
  it "es una subclass de OpenAiCompatibleClient (hereda chat/stream con tools)" do
    expect(described_class.ancestors).to include(Ai::OpenAiCompatibleClient)
  end

  it "apunta al endpoint oficial de Groq con la ruta /openai/v1" do
    expect(described_class.api_base).to eq("https://api.groq.com/openai/v1")
  end

  it "lee la API key de GROQ_API_KEY" do
    ENV["GROQ_API_KEY"] = "test_key"
    expect(described_class.new.api_key).to eq("test_key")
  ensure
    ENV.delete("GROQ_API_KEY")
  end

  it "reporta provider_name = 'groq' para que AiResponse cargue el provider correcto" do
    expect(described_class.new.provider_name).to eq("groq")
  end
end
