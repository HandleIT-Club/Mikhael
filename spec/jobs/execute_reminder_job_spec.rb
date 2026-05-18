require "rails_helper"

RSpec.describe ExecuteReminderJob do
  let(:user) { create(:user, :with_telegram) }

  before do
    allow(TelegramClient).to receive(:send_message)
    allow(MqttPublisher).to receive(:publish)
    allow(OllamaModels).to receive(:installed).and_return([])
    stub_ai_provider!
  end

  describe "#perform" do
    context "cuando el reminder no existe" do
      it "no lanza error" do
        expect { described_class.perform_now(999_999) }.not_to raise_error
      end

      it "no manda mensaje a Telegram" do
        described_class.perform_now(999_999)
        expect(TelegramClient).not_to have_received(:send_message)
      end
    end

    context "cuando el reminder ya fue ejecutado (idempotencia)" do
      let(:reminder) { create(:reminder, :executed, user: user) }

      it "no manda mensaje a Telegram" do
        described_class.perform_now(reminder.id)
        expect(TelegramClient).not_to have_received(:send_message)
      end

      it "no actualiza executed_at" do
        original = reminder.executed_at
        described_class.perform_now(reminder.id)
        expect(reminder.reload.executed_at).to be_within(1.second).of(original)
      end
    end

    context "cuando el user del reminder no tiene telegram_chat_id (solo CLI)" do
      let(:user_no_tg) { create(:user) } # sin :with_telegram
      let(:reminder)   { create(:reminder, :past, user: user_no_tg, message: "Cerrar la puerta") }

      it "marca executed_at" do
        described_class.perform_now(reminder.id)
        expect(reminder.reload.executed_at).to be_present
      end

      it "NO manda Telegram (bug viejo: silenciaba al user CLI)" do
        perform_enqueued_jobs { described_class.perform_now(reminder.id) }
        expect(TelegramClient).not_to have_received(:send_message)
      end

      it "persiste una Notification para que el CLI pueda recibirla via polling" do
        expect { described_class.perform_now(reminder.id) }
          .to change { user_no_tg.notifications.count }.by(1)
        notif = user_no_tg.notifications.last
        expect(notif.kind).to eq("reminder_notify")
        expect(notif.payload).to include("message" => "Cerrar la puerta")
      end
    end

    context "kind=notify (user con Telegram)" do
      let(:reminder) { create(:reminder, :past, user: user, message: "Revisar el riego") }

      it "encola TelegramNotifierJob con el mensaje" do
        expect { described_class.perform_now(reminder.id) }
          .to have_enqueued_job(TelegramNotifierJob)
                .with(chat_id: user.telegram_chat_id, text: /Revisar el riego/)
      end

      it "también persiste Notification (multi-surface)" do
        expect { described_class.perform_now(reminder.id) }
          .to change { user.notifications.count }.by(1)
      end

      it "marca executed_at" do
        described_class.perform_now(reminder.id)
        expect(reminder.reload.executed_at).to be_present
      end
    end

    context "kind=query_device con device válido" do
      let(:device)   { create(:device) }
      let(:reminder) { create(:reminder, :past, user: user, kind: "query_device", device_id: device.id, message: "humedad?") }
      let(:mock_client) { instance_double(Ai::RubyLlmClient) }
      let(:ai_response) do
        AiResponse.new(content: '{"action":"read","value":null,"reason":"45%"}', model: "m", provider: "groq")
      end

      before do
        allow(Ai::Dispatcher).to receive(:for).and_return(mock_client)
        allow(mock_client).to receive(:chat).and_return(Dry::Monads::Success(ai_response))
      end

      it "encola TelegramNotifierJob con el resultado" do
        expect { described_class.perform_now(reminder.id) }
          .to have_enqueued_job(TelegramNotifierJob)
                .with(chat_id: user.telegram_chat_id, text: /read/)
      end

      it "persiste Notification con payload device_response" do
        expect { described_class.perform_now(reminder.id) }
          .to change { user.notifications.count }.by(1)
        notif = user.notifications.last
        expect(notif.kind).to eq("reminder_device_response")
        expect(notif.payload).to include("action" => "read")
      end
    end

    context "kind=query_device cuando el device fue borrado después" do
      let(:device)   { create(:device) }
      let(:reminder) { create(:reminder, :past, user: user, kind: "query_device", device: device, message: "x") }

      before do
        reminder            # crea reminder con FK válida
        device.destroy      # on_delete: nullify → reminder.device_id pasa a NULL
        reminder.reload
      end

      it "device_id quedó NULL tras borrar el device (on_delete: nullify)" do
        expect(reminder.device_id).to be_nil
      end

      it "no lanza error y persiste Notification de error" do
        expect { described_class.perform_now(reminder.id) }.not_to raise_error
        notif = user.notifications.last
        expect(notif.kind).to eq("reminder_error")
        expect(notif.payload).to include("error" => "device_not_found")
      end
    end
  end
end
