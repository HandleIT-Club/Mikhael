require "rails_helper"

RSpec.describe NotifyAdminsJob do
  let(:device) { create(:device, name: "Riego") }

  before do
    allow(TelegramClient).to receive(:send_message)
  end

  describe "#perform" do
    let!(:admin1) { create(:user, :admin, :with_telegram) }
    let!(:admin2) { create(:user, :admin, :with_telegram) }

    it "agrupa varias pending notifications en un solo mensaje por admin" do
      3.times do |i|
        PendingAdminNotification.create!(device: device, payload: { "action" => "open_valve", "value" => i, "device_name" => device.name })
      end

      described_class.perform_now

      # 2 admins × 1 mensaje cada uno (batched) = 2 calls, NO 6
      expect(TelegramClient).to have_received(:send_message).twice
      expect(TelegramClient).to have_received(:send_message).with(/3 acciones de devices/, chat_id: admin1.telegram_chat_id)
    end

    it "manda mensaje único formato corto cuando hay solo 1 pending" do
      PendingAdminNotification.create!(device: device, payload: { "action" => "open_valve", "device_name" => "Riego" })
      described_class.perform_now
      expect(TelegramClient).to have_received(:send_message).with(/\*Riego\* → `open_valve`/, anything).twice # 2 admins
    end

    it "marca las pending como delivered_at tras enviar" do
      pending_notif = PendingAdminNotification.create!(device: device, payload: { "action" => "x", "device_name" => device.name })
      expect { described_class.perform_now }
        .to change { pending_notif.reload.delivered_at }.from(nil)
    end

    it "no procesa pendings ya delivered (idempotente)" do
      PendingAdminNotification.create!(device: device, payload: { "action" => "x" }, delivered_at: Time.current)
      described_class.perform_now
      expect(TelegramClient).not_to have_received(:send_message)
    end

    it "no manda nada si no hay pendings (no-op para jobs duplicados de la ventana)" do
      described_class.perform_now
      expect(TelegramClient).not_to have_received(:send_message)
    end

    it "marca delivered aunque no haya admins con telegram (evita re-procesar siempre)" do
      User.update_all(telegram_chat_id: nil)
      pending_notif = PendingAdminNotification.create!(device: device, payload: { "action" => "x" })
      described_class.perform_now
      expect(pending_notif.reload.delivered_at).to be_present
      expect(TelegramClient).not_to have_received(:send_message)
    end
  end

  describe "concurrencia (lock advisory)" do
    it "si el lock ya está tomado, el segundo job no procesa" do
      Rails.cache.write(NotifyAdminsJob::LOCK_KEY, "other-pid", expires_in: 60.seconds, unless_exist: true)

      PendingAdminNotification.create!(device: device, payload: { "action" => "x" })
      described_class.perform_now

      # El segundo job NO procesa porque el lock está tomado
      expect(TelegramClient).not_to have_received(:send_message)
      expect(PendingAdminNotification.first.delivered_at).to be_nil
    end
  end
end
