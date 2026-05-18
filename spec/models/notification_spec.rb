require "rails_helper"

RSpec.describe Notification do
  describe "validaciones" do
    it "exige kind y payload" do
      record = described_class.new(user: create(:user))
      expect(record).not_to be_valid
      expect(record.errors[:kind]).to be_present
      expect(record.errors[:payload]).to be_present
    end
  end

  describe "scope .for_cli_pending" do
    it "incluye notifications sin cli_delivered_at" do
      undelivered = create(:notification, cli_delivered_at: nil)
      delivered   = create(:notification, cli_delivered_at: Time.current)
      expect(described_class.for_cli_pending).to include(undelivered)
      expect(described_class.for_cli_pending).not_to include(delivered)
    end

    it "ordena por id ASC (entrega cronológica)" do
      first  = create(:notification)
      second = create(:notification)
      expect(described_class.for_cli_pending.to_a).to eq([ first, second ])
    end
  end

  describe "#mark_cli_delivered!" do
    it "setea cli_delivered_at" do
      notif = create(:notification)
      expect { notif.mark_cli_delivered! }.to change { notif.cli_delivered_at }.from(nil)
    end
  end
end
