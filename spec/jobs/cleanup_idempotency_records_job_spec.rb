require "rails_helper"

RSpec.describe CleanupIdempotencyRecordsJob do
  it "borra registros más viejos que el TTL y deja los recientes" do
    stale  = create(:idempotency_record, created_at: 25.hours.ago)
    fresh  = create(:idempotency_record, created_at: 1.hour.ago)

    described_class.new.perform

    expect(IdempotencyRecord.exists?(stale.id)).to be(false)
    expect(IdempotencyRecord.exists?(fresh.id)).to be(true)
  end

  it "no falla cuando no hay registros para borrar" do
    expect { described_class.new.perform }.not_to raise_error
  end
end
