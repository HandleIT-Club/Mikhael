# Mikhael — Personal AI Assistant
# Copyright (C) 2026 Nicolás S. Navarro
# Licensed under AGPL-3.0 — https://www.gnu.org/licenses/agpl-3.0.html

# Borra registros de IdempotencyRecord más viejos que el TTL (24h).
# Programado por config/recurring.yml — runtime ínfimo, solo barre la tabla.
class CleanupIdempotencyRecordsJob < ApplicationJob
  queue_as :default

  def perform
    count = IdempotencyRecord.stale.delete_all
    Rails.logger.info("CleanupIdempotencyRecordsJob: borrados #{count} records (TTL #{IdempotencyRecord::TTL})") if count.positive?
  end
end
