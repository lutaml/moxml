# frozen_string_literal: true

require "spec_helper"

RSpec.describe Moxml::Adapter do
  describe ".platform_adapters" do
    it "includes all known adapters under MRI" do
      expect(described_class.platform_adapters).to include(:nokogiri, :oga,
                                                           :rexml, :ox)
    end

    it "uses the AVAILABLE_ADAPTERS constant" do
      expect(described_class.platform_adapters).to eq(Moxml::Adapter::AVAILABLE_ADAPTERS)
    end
  end

  describe ".available?" do
    it "returns true for :oga" do
      expect(described_class.available?(:oga)).to be true
    end

    it "returns true for :nokogiri" do
      expect(described_class.available?(:nokogiri)).to be true
    end
  end

  describe "CONST_NAME_MAP" do
    it "maps :headed_ox to HeadedOx" do
      expect(Moxml::Adapter::CONST_NAME_MAP[:headed_ox]).to eq("HeadedOx")
    end

    it "falls back to capitalize for unmapped adapters" do
      expect(Moxml::Adapter::CONST_NAME_MAP[:nokogiri]).to be_nil
    end
  end

  describe "default adapter / available list invariants" do
    it "PREFERRED and FALLBACK adapters are members of AVAILABLE_ADAPTERS" do
      expect(Moxml::Adapter::AVAILABLE_ADAPTERS)
        .to include(Moxml::Config::PREFERRED_ADAPTER, Moxml::Config::FALLBACK_ADAPTER)
    end

    it "the resolved runtime default adapter is loadable" do
      expect(Moxml::Adapter::AVAILABLE_ADAPTERS)
        .to include(Moxml::Config.default_adapter)
    end

    it "prefers leptris only when the installed binding meets the floor" do
      # Resolve under cold selection: the degradation specs may have
      # left nokogiri pinned while the probe memo is warm-true (the
      # #523 ordering contract) — the invariant tests the RESOLVED
      # answer, not whichever ambient half-state a random order
      # happens to leave.
      ambient = Moxml::Config.default_adapter
      Moxml::Config.reset_adapter_selection!
      if Moxml::Config.leptris_preferred_available?
        expect(Moxml::Config.runtime_default_adapter).to eq(:leptris)
      else
        expect(Moxml::Config.runtime_default_adapter).not_to eq(:leptris)
      end
    ensure
      Moxml::Config.default_adapter = ambient
    end

    it "pins the leptris binding floor at 1.10.2.0 (raised 2026-09-20, 2026-10-30, 2026-11-10, 2026-11-15 twice, 2026-11-30, 2026-12-01, 2026-12-02, 2026-12-05, 2026-12-06, 2026-12-07, 2026-12-09, 2026-12-12, 2026-12-13, 2026-12-15, 2026-12-16 twice, 2026-12-16, and 2026-12-18; enforced at load)" do
      skip "leptris not installed" unless described_class.available?(:leptris)

      adapter = described_class.load(:leptris)
      expect(adapter::MINIMUM_BINDING_VERSION).to eq("1.10.2.0")
      expect(Gem::Version.new(Leptris::VERSION))
        .to be >= Gem::Version.new(adapter::MINIMUM_BINDING_VERSION)
    end
  end
end
