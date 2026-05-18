require "rails_helper"
require "tmpdir"

RSpec.describe MosquittoReloadJob do
  let(:tmpdir) { Dir.mktmpdir("mikhael_mqtt_") }
  let(:passwd_path) { File.join(tmpdir, "passwd") }
  let(:acl_path)    { File.join(tmpdir, "acl") }

  around do |ex|
    old_passwd = ENV["MOSQUITTO_PASSWD_FILE"]
    old_acl    = ENV["MOSQUITTO_ACL_FILE"]
    ENV["MOSQUITTO_PASSWD_FILE"] = passwd_path
    ENV["MOSQUITTO_ACL_FILE"]    = acl_path
    ex.run
  ensure
    ENV["MOSQUITTO_PASSWD_FILE"] = old_passwd
    ENV["MOSQUITTO_ACL_FILE"]    = old_acl
    FileUtils.remove_entry(tmpdir) if Dir.exist?(tmpdir)
  end

  before do
    # No queremos un mosquitto_passwd real ni señales reales en los specs.
    allow(Open3).to receive(:capture2e).and_return([ "", instance_double(Process::Status, success?: true) ])
    allow(Process).to receive(:kill)
  end

  describe ":add" do
    it "ejecuta mosquitto_passwd con username + plain, sin pasar por shell" do
      device = create(:device, mqtt_username: "device_riego")
      described_class.new.perform(action: :add, device_id: device.id, plain_password: "secret-pw")

      expect(Open3).to have_received(:capture2e).with(
        "mosquitto_passwd", "-b", passwd_path, "device_riego", "secret-pw"
      )
    end

    it "exige plain_password" do
      device = create(:device, mqtt_username: "device_x")
      expect {
        described_class.new.perform(action: :add, device_id: device.id, plain_password: nil)
      }.to raise_error(ArgumentError, /plain_password requerido/)
    end

    it "regenera el archivo acl con read/write scopeado al device" do
      device = create(:device, mqtt_username: "device_alpha", device_id: "alpha")
      described_class.new.perform(action: :add, device_id: device.id, plain_password: "pw")

      acl = File.read(acl_path)
      expect(acl).to include("user mikhael", "topic readwrite #")
      expect(acl).to include("user device_alpha")
      expect(acl).to include("topic read  mikhael/devices/alpha/command")
      expect(acl).to include("topic write mikhael/devices/alpha/state")
    end
  end

  describe ":remove" do
    it "ejecuta mosquitto_passwd -D con el username y NO toca la DB" do
      File.write(passwd_path, "dummy")
      described_class.new.perform(action: :remove, username: "device_old")
      expect(Open3).to have_received(:capture2e).with(
        "mosquitto_passwd", "-D", passwd_path, "device_old"
      )
    end

    it "exige username (no device_id — el device puede haberse borrado ya)" do
      expect {
        described_class.new.perform(action: :remove, username: nil)
      }.to raise_error(ArgumentError, /username requerido/)
    end
  end

  describe "reload_broker (SIGHUP)" do
    it "envía SIGHUP a procesos mosquitto locales encontrados con pgrep" do
      allow(File).to receive(:write) # evita reescribir acl con el job
      allow_any_instance_of(described_class).to receive(:`).and_return("1234\n5678\n")
      device = create(:device, mqtt_username: "device_x")

      described_class.new.perform(action: :add, device_id: device.id, plain_password: "pw")

      expect(Process).to have_received(:kill).with("HUP", 1234)
      expect(Process).to have_received(:kill).with("HUP", 5678)
    end

    it "loggea silencioso si no hay mosquitto local (Docker, etc.)" do
      allow_any_instance_of(described_class).to receive(:`).and_return("")
      device = create(:device, mqtt_username: "device_x")
      expect {
        described_class.new.perform(action: :add, device_id: device.id, plain_password: "pw")
      }.not_to raise_error
      expect(Process).not_to have_received(:kill)
    end
  end
end
