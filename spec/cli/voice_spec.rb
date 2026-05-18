require "rails_helper"
require Rails.root.join("lib/cli/voice")

RSpec.describe Cli::Voice do
  describe ".available_recorder" do
    it "elige el primer recorder presente en PATH" do
      allow(described_class).to receive(:which?).and_return(false)
      allow(described_class).to receive(:which?).with("arecord").and_return(true)
      name, _builder = described_class.available_recorder
      expect(name).to eq("arecord")
    end

    it "devuelve nil si ningún recorder está instalado" do
      allow(described_class).to receive(:which?).and_return(false)
      expect(described_class.available_recorder).to be_nil
      expect(described_class).not_to be_available
    end
  end

  describe ".install_hint" do
    it "menciona brew en macOS y apt en Linux" do
      hint = described_class.install_hint
      expect(hint).to match(/brew|apt|sox|ffmpeg/)
    end
  end

  describe ".record" do
    it "lanza Unavailable si ningún recorder está instalado" do
      allow(described_class).to receive(:available_recorder).and_return(nil)
      expect { described_class.record(max_seconds: 1) }.to raise_error(described_class::Unavailable)
    end
  end
end
