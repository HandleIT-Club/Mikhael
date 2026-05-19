require "rails_helper"

# v3.1: el cliente acumula tool_calls fragmentados via SSE y los expone en
# AiResponse#tool_calls. Estos specs cubren el parsing puro — el comportamiento
# end-to-end (function calling integrado con ProcessUserMessage) está cubierto
# por surface_parity_spec y process_user_message_spec.
#
# Usamos una subclass concreta para tener api_base/api_key disponibles.
RSpec.describe Ai::OpenAiCompatibleClient do
  # Subclass mínima para tests — no toca red real.
  let(:test_client_class) do
    Class.new(described_class) do
      def self.api_base    = "https://example.test/v1"
      def self.model_prefix = "test"
      def api_key      = "test_key"
      def provider_name = "test"
    end
  end

  let(:client) { test_client_class.new }

  describe "#accumulate_tool_call_deltas (privado, pero crítico para streaming)" do
    # Lo testeamos vía send porque es el core de la lógica de tool_calls vía SSE.
    # El provider OpenAI manda tool_calls FRAGMENTADOS: primer delta del index N
    # trae {id, type, function: {name}}, los siguientes traen pedazos del
    # function.arguments (string JSON parcial). El cliente los concatena por index.
    it "acumula deltas de un solo tool_call en orden" do
      acc = {}
      client.send(:accumulate_tool_call_deltas, [
        { "index" => 0, "id" => "call_abc", "type" => "function",
          "function" => { "name" => "list_devices", "arguments" => "" } }
      ], acc)
      client.send(:accumulate_tool_call_deltas, [
        { "index" => 0, "function" => { "arguments" => '{"a":' } }
      ], acc)
      client.send(:accumulate_tool_call_deltas, [
        { "index" => 0, "function" => { "arguments" => "1}" } }
      ], acc)

      expect(acc[0]["id"]).to eq("call_abc")
      expect(acc[0]["function"]["name"]).to eq("list_devices")
      expect(acc[0]["function"]["arguments"]).to eq('{"a":1}')
    end

    it "acumula múltiples tool_calls paralelos en diferentes indexes" do
      acc = {}
      # OpenAI puede emitir varios tools en una vuelta. Cada uno tiene su index.
      client.send(:accumulate_tool_call_deltas, [
        { "index" => 0, "id" => "call_1", "function" => { "name" => "a", "arguments" => "" } },
        { "index" => 1, "id" => "call_2", "function" => { "name" => "b", "arguments" => "" } }
      ], acc)
      client.send(:accumulate_tool_call_deltas, [
        { "index" => 0, "function" => { "arguments" => "{}" } },
        { "index" => 1, "function" => { "arguments" => "{}" } }
      ], acc)

      finalized = client.send(:finalize_tool_calls, acc)
      expect(finalized.length).to eq(2)
      expect(finalized[0]["id"]).to eq("call_1")
      expect(finalized[1]["id"]).to eq("call_2")
    end

    it "finalize_tool_calls devuelve array vacío si no hubo tool_calls" do
      expect(client.send(:finalize_tool_calls, {})).to eq([])
    end
  end

  describe "#format_messages (shape distinta para tool/assistant con tool_calls)" do
    it "role 'tool' se serializa con tool_call_id en vez de role/content plano" do
      msgs = client.send(:format_messages, [
        { role: "tool", tool_call_id: "call_abc", content: "result_json" }
      ])
      expect(msgs.first).to eq(role: "tool", tool_call_id: "call_abc", content: "result_json")
    end

    it "role 'assistant' con tool_calls los incluye en el body para el contexto" do
      tcs = [ { "id" => "call_1", "type" => "function", "function" => { "name" => "x", "arguments" => "{}" } } ]
      msgs = client.send(:format_messages, [
        { role: "assistant", content: "", tool_calls: tcs }
      ])
      expect(msgs.first[:tool_calls]).to eq(tcs)
    end

    it "role 'user' / 'system' se mantienen como antes (sin tool_call_id)" do
      msgs = client.send(:format_messages, [
        { role: "user", content: "hola" },
        { role: "system", content: "sé conciso" }
      ])
      expect(msgs[0]).to eq(role: "user", content: "hola")
      expect(msgs[1]).to eq(role: "system", content: "sé conciso")
    end
  end

  describe "#handle_response (non-stream)" do
    it "extrae tool_calls del shape OpenAI message.tool_calls" do
      body = {
        "choices" => [ {
          "message" => {
            "content" => "",
            "tool_calls" => [
              { "id" => "call_1", "type" => "function",
                "function" => { "name" => "list_devices", "arguments" => "{}" } }
            ]
          },
          "finish_reason" => "tool_calls"
        } ]
      }.to_json

      response = instance_double(Faraday::Response, status: 200, body: body)
      result = client.send(:handle_response, response, "test/model-x")
      expect(result).to be_success
      ai_response = result.value!
      expect(ai_response.has_tool_calls?).to be true
      expect(ai_response.tool_calls.first.dig("function", "name")).to eq("list_devices")
      expect(ai_response.finish_reason).to eq("tool_calls")
    end

    it "responde con content vacío + tool_calls=[] cuando AI responde texto puro" do
      body = {
        "choices" => [ { "message" => { "content" => "hola" }, "finish_reason" => "stop" } ]
      }.to_json
      response = instance_double(Faraday::Response, status: 200, body: body)
      ai_response = client.send(:handle_response, response, "test/model-x").value!
      expect(ai_response.content).to eq("hola")
      expect(ai_response.tool_calls).to eq([])
      expect(ai_response.has_tool_calls?).to be false
    end
  end
end
