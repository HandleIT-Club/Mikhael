class CreatePendingAdminNotifications < ActiveRecord::Migration[8.1]
  def change
    create_table :pending_admin_notifications do |t|
      t.references :device, null: true, foreign_key: { on_delete: :nullify }
      t.text :payload, null: false
      t.datetime :delivered_at
      t.timestamps
    end

    add_index :pending_admin_notifications, :delivered_at
    add_index :pending_admin_notifications, :created_at
  end
end
