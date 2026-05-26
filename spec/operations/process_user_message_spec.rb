require "rails_helper"

RSpec.describe ProcessUserMessage do
  let(:user)         { create(:user) }
  let(:conversation) { create(:conversation, user: user) }
  let(:broadcaster)  { instance_spy(NullChatBroadcaster) }
  let(:mock_client)  { instance_double(Ai::RubyLlmClient) }
  let(:ai_response)  { AiResponse.new(content: "¡Hola!", model: "m", provider: "p") }

  subject(:operation) do
    described_class.new(conversation: conversation, user: user, broadcaster: broadcaster)
  end

  before do
    allow(OllamaModels).to receive(:installed).and_return([])
    stub_ai_provider!
    allow(Ai::Dispatcher).to receive(:for).and_return(mock_client)
    allow(mock_client).to receive(:chat).and_return(Dry::Monads::Success(ai_response))
    allow(mock_client).to receive(:stream).and_return(Dry::Monads::Success(ai_response))
  end

  describe "input vacío" do
    it "retorna Failure(:invalid_input)" do
      expect(operation.call("   ")).to be_failure
      expect(operation.call("   ").failure).to eq(:invalid_input)
    end

    it "no persiste ningún mensaje" do
      expect { operation.call("") }.not_to change(conversation.messages, :count)
    end
  end

  describe "slash command" do
    it "responde con el reply del CommandRouter y no llama al AI" do
      create(:device, device_id: "esp32_riego", name: "Riego")
      operation.call("/dispositivos")
      expect(mock_client).not_to have_received(:stream)
      expect(broadcaster).to have_received(:append_message).at_least(:twice) # user + assistant
    end

    it "retorna Outcome con kind=:deterministic" do
      result = operation.call("/start")
      expect(result).to be_success
      expect(result.value!.kind).to eq(:deterministic)
    end
  end

  describe "intent router" do
    it "'qué hora es' responde sin tocar al AI" do
      operation.call("qué hora es")
      expect(mock_client).not_to have_received(:stream)
    end

    # Regresión: antes el message persistido contenía el `assistant_persist`
    # (summary interno tipo "El usuario consultó por sus dispositivos. Hay 1:
    # X") en vez del `reply` formateado con emojis y markdown. El user veía
    # esa versión interna en lugar del bloque bonito.
    it "persiste el reply formateado (con emojis), no el summary interno" do
      create(:device, device_id: "esp32_riego", name: "Riego")
      operation.call("cómo están los dispositivos")

      last = conversation.messages.where(role: "assistant").last
      expect(last.content).to include("📡")
      expect(last.content).to include("Riego")
      expect(last.content).not_to match(/El usuario consultó por/i)
    end
  end

  describe "chat normal con AI" do
    let(:ai_response) { AiResponse.new(content: "Respuesta", model: "m", provider: "p") }

    it "muestra placeholder, streamea chunks y reemplaza al final" do
      operation.call("hola")
      expect(broadcaster).to have_received(:show_streaming_placeholder)
      expect(broadcaster).to have_received(:replace_streaming_placeholder)
    end

    it "retorna Outcome con kind=:ai" do
      result = operation.call("hola")
      expect(result.value!.kind).to eq(:ai)
    end
  end

  describe "AI falla" do
    before do
      allow(mock_client).to receive(:stream).and_return(Dry::Monads::Failure(:ai_error))
    end

    it "remueve el placeholder y retorna Failure(:ai_error)" do
      result = operation.call("hola")
      expect(result).to be_failure
      expect(broadcaster).to have_received(:remove_streaming_placeholder)
    end
  end

  describe "inyección de memorias" do
    context "primer mensaje de la conversación" do
      it "busca memorias relevantes e inyecta las que matchean" do
        memory = create(:memory, user: user, keywords: "rails, rutas, api")
        context_spy = instance_spy(AssistantContext)
        allow(AssistantContext).to receive(:for).and_return(context_spy)
        allow(context_spy).to receive(:build).and_return("prompt")
        allow(context_spy).to receive(:primer).and_return([])

        operation.call("cuéntame sobre rails y rutas")

        expect(context_spy).to have_received(:build).with(memories: [ memory ])
      end

      it "no inyecta memories si no hay matches" do
        create(:memory, user: user, keywords: "python, django, flask")
        context_spy = instance_spy(AssistantContext)
        allow(AssistantContext).to receive(:for).and_return(context_spy)
        allow(context_spy).to receive(:build).and_return("prompt")
        allow(context_spy).to receive(:primer).and_return([])

        operation.call("hello world")

        expect(context_spy).to have_received(:build).with(memories: [])
      end
    end

    context "conversación con mensajes previos" do
      before { create(:message, conversation: conversation, role: "user", content: "mensaje previo") }

      it "no busca memorias (no es el primer mensaje)" do
        allow(Memory).to receive(:relevant_for).and_call_original
        operation.call("segundo mensaje")
        expect(Memory).not_to have_received(:relevant_for)
      end
    end
  end

  describe "generación de memoria automática" do
    before { allow(GenerateMemoryJob).to receive(:perform_later) }

    context "cuando la conversación alcanza TRIGGER_COUNT mensajes" do
      before do
        # Creamos TRIGGER_COUNT - 2 mensajes para que el turno actual (user + assistant) llegue exactamente a TRIGGER_COUNT
        (Memory::TRIGGER_COUNT - 2).times do |i|
          create(:message, conversation: conversation, role: i.even? ? "user" : "assistant", content: "msg#{i}")
        end
      end

      it "encola GenerateMemoryJob" do
        operation.call("mensaje que llega al límite")
        expect(GenerateMemoryJob).to have_received(:perform_later).with(conversation.id)
      end
    end

    context "cuando la conversación tiene menos de TRIGGER_COUNT mensajes" do
      it "no encola GenerateMemoryJob" do
        operation.call("mensaje normal")
        expect(GenerateMemoryJob).not_to have_received(:perform_later)
      end
    end
  end

  describe "tool call con dedup de Reminder duplicado" do
    let(:future_iso) { 5.minutes.from_now.utc.iso8601 }
    let(:tool_json)  { %({"tool":"create_reminder","scheduled_for":"#{future_iso}","message":"dormir","kind":"notify","device_id":null}) }
    let(:ai_response) { AiResponse.new(content: tool_json, model: "m", provider: "p") }

    it "el segundo idéntico al instante devuelve mensaje informativo (no silenciado) y NO crea otro Reminder" do
      operation.call("recordame en 5 min dormir")
      expect(Reminder.count).to eq(1)

      second = operation.call("recordame en 5 min dormir")
      outcome = second.value!

      # Antes este test esperaba kind=:ai porque la dedup corría DESPUÉS de
      # llamar al AI. Ahora `preempt_from_intent` short-circuit'ea reminders
      # antes del AI, así que el kind es :preempt y el AI nunca se invoca.
      expect(outcome.kind).to eq(:preempt)
      expect(outcome.assistant_message.content).to match(/Ya tenés ese recordatorio/i)
      expect(Reminder.count).to eq(1)
    end
  end

  describe "v3.1: multi-turn loop con function calling nativo" do
    # last_seen_at reciente para que CallDeviceHandler no corte por offline.
    let!(:device) { create(:device, device_id: "esp32_riego", name: "Riego", actions: %w[open_valve query_state], last_seen_at: 30.seconds.ago) }

    let(:list_devices_tool_call) {
      AiResponse.new(
        content:    "",
        model:      "llama-3.3-70b-versatile",
        provider:   "groq",
        tool_calls: [ { "id" => "c1", "type" => "function",
                        "function" => { "name" => "list_devices", "arguments" => "{}" } } ],
        finish_reason: "tool_calls"
      )
    }

    let(:call_device_tool_call) {
      AiResponse.new(
        content:    "",
        model:      "llama-3.3-70b-versatile",
        provider:   "groq",
        tool_calls: [ { "id" => "c2", "type" => "function",
                        "function" => { "name" => "call_device",
                                        "arguments" => { device_id: "esp32_riego", action: "open_valve", value: 60 }.to_json } } ],
        finish_reason: "tool_calls"
      )
    }

    let(:text_reply) {
      AiResponse.new(content: "Listo, abrí el riego.", model: "llama-3.3-70b-versatile", provider: "groq")
    }

    before { allow(MqttPublisher).to receive(:publish) }

    it "1 turno con tool_call: AI emite tool → ejecutamos → AI responde texto" do
      responses = [ Dry::Monads::Success(call_device_tool_call), Dry::Monads::Success(text_reply) ]
      allow(mock_client).to receive(:stream) { responses.shift }

      outcome = operation.call("abrí el riego un minuto").value!

      expect(outcome.kind).to eq(:ai)
      expect(outcome.assistant_message.content).to eq("Listo, abrí el riego.")
      # 4 messages: user + assistant(con tool_calls) + tool result + assistant final
      expect(conversation.messages.count).to eq(4)
      expect(conversation.messages.where(role: "tool").count).to eq(1)
      expect(ToolCallLog.where(tool_name: "call_device").count).to eq(1)
    end

    it "encadena 2 turnos: list_devices → call_device → reply" do
      responses = [
        Dry::Monads::Success(list_devices_tool_call),
        Dry::Monads::Success(call_device_tool_call),
        Dry::Monads::Success(text_reply)
      ]
      allow(mock_client).to receive(:stream) { responses.shift }

      outcome = operation.call("revisá los devices y abrí el riego si está offline").value!

      expect(outcome.kind).to eq(:ai)
      expect(outcome.assistant_message.content).to eq("Listo, abrí el riego.")
      # 2 tool_calls registrados, en orden
      logs = ToolCallLog.order(:created_at).pluck(:tool_name)
      expect(logs).to eq(%w[list_devices call_device])
    end

    it "MAX_TOOL_TURNS: si el AI nunca responde texto, paramos con warning" do
      # Siempre devuelve tool_calls. Cuando lleguemos a 3, debe parar.
      allow(mock_client).to receive(:stream).and_return(Dry::Monads::Success(list_devices_tool_call))

      outcome = operation.call("loop infinito por favor").value!

      expect(outcome.kind).to eq(:max_turns)
      expect(outcome.assistant_message.content).to match(/3 vueltas/i)
      expect(ToolCallLog.count).to eq(3)  # 3 ejecuciones antes de parar
    end

    it "Tools::Executor crea ToolCallLog con args + result correctos" do
      responses = [ Dry::Monads::Success(call_device_tool_call), Dry::Monads::Success(text_reply) ]
      allow(mock_client).to receive(:stream) { responses.shift }

      operation.call("abrí el riego")

      log = ToolCallLog.last
      expect(log.user).to eq(user)
      expect(log.conversation).to eq(conversation)
      expect(log.args).to include("device_id" => "esp32_riego", "action" => "open_valve", "value" => 60)
      expect(log.result).to include("queued" => true)
      expect(log.latency_ms).to be >= 0
    end
  end
end
