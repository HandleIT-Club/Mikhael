require "rails_helper"

RSpec.describe Tools::Preempt do
  let(:user) { create(:user) }

  before do
    allow(ExecuteReminderJob).to receive(:set).and_return(ExecuteReminderJob)
    allow(ExecuteReminderJob).to receive(:perform_later)
  end

  describe ".reminder_intent?" do
    it "matchea distintas formas de pedido de recordatorio" do
      expect(described_class.reminder_intent?("recordame en 5 minutos comer")).to be true
      expect(described_class.reminder_intent?("Recuérdame mañana")).to be true
      expect(described_class.reminder_intent?("podrías recordarme en 1 hora")).to be true
      expect(described_class.reminder_intent?("avisame en 10 min")).to be true
    end

    it "NO matchea texto sin intento de reminder" do
      expect(described_class.reminder_intent?("hola, cómo estás")).to be false
      expect(described_class.reminder_intent?("contame un chiste")).to be false
      expect(described_class.reminder_intent?("qué hora es")).to be false
    end
  end

  describe ".from_intent" do
    it "devuelve nil si el contenido no matchea (caller sigue con AI)" do
      expect(described_class.from_intent("hola Mikhael", user: user)).to be_nil
    end

    it "crea el Reminder y devuelve Result con reply formateado cuando matchea" do
      expect {
        result = described_class.from_intent("recordame en 5 minutos comer", user: user)
        expect(result).to be_a(Tools::Preempt::Result)
        expect(result.reply).to match(/Recordatorio #\d+ programado/)
        expect(result.assistant_persist).to be_a(String)
      }.to change(Reminder, :count).by(1)
    end

    it "devuelve mensaje de error si no puede entender el tiempo" do
      result = described_class.from_intent("recordame eso", user: user)
      expect(result.reply).to match(/no pude entender cuándo/i)
      expect(Reminder.count).to eq(0)
    end

    it "dedup: dos pedidos idénticos consecutivos NO crean dos Reminders" do
      first  = described_class.from_intent("recordame en 5 minutos regar", user: user)
      second = described_class.from_intent("recordame en 5 minutos regar", user: user)

      expect(Reminder.count).to eq(1)
      expect(second.reply).to match(/ya tenés ese recordatorio/i)
    end
  end
end
