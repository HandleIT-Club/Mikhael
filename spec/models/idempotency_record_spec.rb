require "rails_helper"

RSpec.describe IdempotencyRecord do
  describe "validaciones" do
    it "exige key y request_hash" do
      record = described_class.new
      expect(record).not_to be_valid
      expect(record.errors[:key]).to be_present
      expect(record.errors[:request_hash]).to be_present
    end

    it "permite owner polymorphic (User o Device)" do
      user_rec   = build(:idempotency_record, owner: build(:user))
      device_rec = build(:idempotency_record, owner: build(:device))
      expect(user_rec).to be_valid
      expect(device_rec).to be_valid
    end
  end

  describe "índice único (owner, key)" do
    it "no permite duplicar el mismo key para el mismo owner" do
      user = create(:user)
      create(:idempotency_record, owner: user, key: "abc")
      duplicate = build(:idempotency_record, owner: user, key: "abc")
      expect { duplicate.save!(validate: false) }.to raise_error(ActiveRecord::RecordNotUnique)
    end

    it "permite el mismo key para owners distintos" do
      create(:idempotency_record, owner: create(:user), key: "abc")
      expect { create(:idempotency_record, owner: create(:user), key: "abc") }.not_to raise_error
    end
  end

  describe "#state y #completed?" do
    it "in_progress cuando completed_at es nil" do
      record = build(:idempotency_record, completed_at: nil)
      expect(record.state).to eq(:in_progress)
      expect(record.completed?).to be(false)
    end

    it "completed cuando completed_at está seteado" do
      record = build(:idempotency_record, completed_at: Time.current)
      expect(record.state).to eq(:completed)
      expect(record.completed?).to be(true)
    end
  end

  describe ".stale (TTL)" do
    it "incluye records más viejos que TTL" do
      old = create(:idempotency_record, created_at: 25.hours.ago)
      new = create(:idempotency_record, created_at: 1.hour.ago)
      expect(described_class.stale).to include(old)
      expect(described_class.stale).not_to include(new)
    end
  end
end
