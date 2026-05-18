class CreateIdempotencyRecords < ActiveRecord::Migration[8.1]
  def change
    create_table :idempotency_records do |t|
      # Polymorphic: el "dueño" del key puede ser un User (API humana) o un
      # Device (acciones desde un ESP32). Sin polymorphic tendríamos que tener
      # dos tablas o nullable FKs cruzados.
      t.references :owner, polymorphic: true, null: false
      t.string :key,          null: false
      t.string :request_hash, null: false
      t.integer :response_status
      t.text :response_body
      t.datetime :completed_at
      t.timestamps
    end

    add_index :idempotency_records,
              [ :owner_type, :owner_id, :key ],
              unique: true,
              name: "index_idempotency_records_on_owner_and_key"
    add_index :idempotency_records, :completed_at
  end
end
