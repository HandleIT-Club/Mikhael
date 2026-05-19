require "rails_helper"

# ToolCallLog es la fuente de verdad inmutable de qué tools ejecutó Mikhael.
# Estos specs son críticos: si la inmutabilidad se rompe, perdemos la
# garantía de auditoría.
RSpec.describe ToolCallLog do
  let(:user)         { create(:user) }
  let(:conversation) { user.conversations.create!(title: "t", model_id: "llama-3.3-70b-versatile", provider: "groq") }

  describe "creación normal" do
    it "persiste con args/result serializados como JSON" do
      log = described_class.create!(
        user:         user,
        conversation: conversation,
        tool_name:    "list_devices",
        args:         {},
        result:       { devices: [ { device_id: "x" } ], count: 1 },
        latency_ms:   42
      )

      reloaded = described_class.find(log.id)
      expect(reloaded.args).to eq({})
      expect(reloaded.result).to eq("devices" => [ { "device_id" => "x" } ], "count" => 1)
      expect(reloaded.latency_ms).to eq(42)
    end

    it "permite conversation nil (tool_call ejecutado fuera de conversación, ej. job)" do
      log = described_class.create!(
        user:       user,
        tool_name:  "create_reminder",
        args:       { message: "x" },
        latency_ms: 1
      )
      expect(log).to be_persisted
      expect(log.conversation).to be_nil
    end

    it "permite error nil cuando hubo éxito (default)" do
      log = described_class.create!(user: user, tool_name: "t", args: {}, latency_ms: 0)
      expect(log.error).to be_nil
    end
  end

  describe "validaciones" do
    it "exige tool_name" do
      log = described_class.new(user: user, args: {}, latency_ms: 0)
      expect(log).not_to be_valid
    end

    it "exige que args no sea nil (pero acepta {})" do
      with_nil = described_class.new(user: user, tool_name: "t", args: nil, latency_ms: 0)
      expect(with_nil).not_to be_valid

      with_empty = described_class.new(user: user, tool_name: "t", args: {}, latency_ms: 0)
      expect(with_empty).to be_valid
    end
  end

  describe "append-only enforcement" do
    let!(:log) {
      described_class.create!(user: user, tool_name: "x", args: { a: 1 }, latency_ms: 0)
    }

    it "destroy raisea ReadOnlyRecord (no se puede borrar evidencia)" do
      expect { log.destroy }.to raise_error(ActiveRecord::ReadOnlyRecord)
      expect(described_class.exists?(log.id)).to be true
    end

    it "update raisea ReadOnlyRecord (no se puede reescribir evidencia)" do
      expect { log.update!(error: "intento de tamper") }.to raise_error(ActiveRecord::ReadOnlyRecord)
      expect(log.reload.error).to be_nil
    end
  end

  describe ".recent" do
    it "ordena por created_at desc" do
      a = described_class.create!(user: user, tool_name: "a", args: {}, latency_ms: 0, created_at: 2.hours.ago)
      b = described_class.create!(user: user, tool_name: "b", args: {}, latency_ms: 0, created_at: 1.hour.ago)
      expect(described_class.recent.first).to eq(b)
      expect(described_class.recent.second).to eq(a)
    end
  end
end
