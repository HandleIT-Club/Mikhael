require "rails_helper"

# Spec de paridad: el flow (CommandRouter → MessageIntentRouter → AI →
# ToolCallExecutor → memory → title) tiene que comportarse igual desde
# los 3 surfaces (web, telegram, CLI). Si alguno se desvía, este spec lo
# atrapa.
#
# Cada surface aporta solo su Broadcaster — el grueso del trabajo vive
# en ProcessUserMessage. Esto es el core de la abstracción.

RSpec.describe "Paridad de comportamiento entre surfaces" do
  let(:user) { create(:user, :with_telegram) }
  let(:mock_client) { instance_double(Ai::RubyLlmClient) }
  let(:ai_content)  { "respuesta del AI" }
  let(:ai_response) { AiResponse.new(content: ai_content, model: "llama-3.3-70b-versatile", provider: "groq") }

  before do
    allow(TelegramClient).to receive(:send_message)
    allow(MqttPublisher).to receive(:publish)
    allow(OllamaModels).to receive(:installed).and_return([])
    stub_ai_provider!
    allow(Ai::Dispatcher).to receive(:for).and_return(mock_client)
    allow(mock_client).to receive(:chat).and_return(Dry::Monads::Success(ai_response))
    allow(mock_client).to receive(:stream).and_return(Dry::Monads::Success(ai_response))
  end

  # Helper: instancia ProcessUserMessage con cada surface + un broadcaster
  # capturable, devuelve los eventos emitidos para inspección.
  def run_for(surface, content, user_ref = user)
    captured = []
    broadcaster = Class.new do
      define_method(:initialize) { captured = [] }
      attr_reader :_captured

      %i[append_message show_streaming_placeholder stream_chunk replace_streaming_placeholder
         remove_streaming_placeholder update_title update_model_selector].each do |sig|
        define_method(sig) { |*args| captured << [ sig, *args ] }
      end
    end.new

    conv = user_ref.conversations.create!(
      title:    surface == :telegram ? "Telegram" : "test",
      model_id: "llama-3.3-70b-versatile",
      provider: "groq",
      hidden:   (surface == :telegram)
    )

    result = ProcessUserMessage.new(
      conversation: conv,
      user:         user_ref,
      broadcaster:  broadcaster,
      surface:      surface
    ).call(content)

    [ result, captured, conv ]
  end

  describe "'qué hora es' (intent router determinístico)" do
    %i[web telegram cli].each do |surface|
      it "en #{surface}: NO toca al AI y persiste un assistant message con la hora" do
        _result, events, conv = run_for(surface, "qué hora es")

        expect(mock_client).not_to have_received(:chat)
        expect(mock_client).not_to have_received(:stream)

        # ProcessUserMessage hace append_message(user) + append_message(assistant)
        appended = events.select { |sig, _| sig == :append_message }.map { |_, msg| msg }
        assistant = appended.find { |m| m.role == "assistant" }
        expect(assistant).to be_present
        expect(assistant.content).to match(/Son las/)

        # Persistido en la conv
        expect(conv.reload.messages.where(role: "assistant").last.content).to match(/Son las/)
      end
    end
  end

  describe "'/dispositivos' (slash command)" do
    before { create(:device, name: "Riego", device_id: "esp32_riego") }

    %i[web telegram cli].each do |surface|
      it "en #{surface}: NO toca al AI y devuelve la lista REAL desde DB" do
        _result, events, _conv = run_for(surface, "/dispositivos")

        expect(mock_client).not_to have_received(:chat)
        expect(mock_client).not_to have_received(:stream)

        assistant_msg = events.select { |sig, _| sig == :append_message }
                              .map { |_, m| m }
                              .find { |m| m.role == "assistant" }
        expect(assistant_msg.content).to include("Riego").or include("esp32_riego")
      end
    end
  end

  describe "mensaje libre (delega al AI)" do
    %i[web telegram cli].each do |surface|
      it "en #{surface}: pasa por el AI y persiste user + assistant" do
        result, _events, conv = run_for(surface, "contame un chiste")

        expect(result).to be_success
        # ProcessUserMessage usa stream con on_chunk en los 3 surfaces.
        expect(mock_client).to have_received(:stream).at_least(:once)

        # Persistidos correctamente
        expect(conv.reload.messages.where(role: "user").count).to eq(1)
        expect(conv.messages.where(role: "assistant").count).to eq(1)
      end
    end
  end

  describe "ToolCallExecutor (create_reminder)" do
    let(:future_iso) { 5.minutes.from_now.utc.iso8601 }
    let(:tool_json)  { %({"tool":"create_reminder","scheduled_for":"#{future_iso}","message":"sacar basura","kind":"notify","device_id":null}) }
    let(:ai_response) { AiResponse.new(content: tool_json, model: "m", provider: "groq") }

    %i[web telegram cli].each do |surface|
      it "en #{surface}: el AI emite create_reminder y el Reminder se crea (no solo texto)" do
        expect {
          run_for(surface, "recordame en 5 min sacar la basura")
        }.to change(Reminder, :count).by(1)

        last = Reminder.last
        expect(last.message).to eq("sacar basura")
        expect(last.user_id).to eq(user.id)
      end
    end
  end

  describe "fallback reminder_intent: AI se rinde y responde texto, NO el tool" do
    # El AI a veces responde chat text en lugar del tool JSON ("¡Claro! Te
    # recordaré en 1 minuto..."). ToolCallExecutor tiene una red de
    # seguridad: si el user_message matchea REMINDER_INTENT_RE, creamos
    # el Reminder igual desde el texto del user.
    let(:ai_response) do
      AiResponse.new(
        content:  "¡Claro! Te recordaré en 1 minuto para testear Mikhael.",
        model:    "m",
        provider: "groq"
      )
    end

    %i[web telegram cli].each do |surface|
      it "en #{surface}: crea el Reminder desde el user_message (red de seguridad)" do
        expect {
          run_for(surface, "Recuerdame en 1 minuto testear mikhael")
        }.to change(Reminder, :count).by(1)

        last = Reminder.last
        expect(last.user_id).to eq(user.id)
        expect(last.scheduled_for).to be_within(5.seconds).of(1.minute.from_now)
      end
    end
  end
end
