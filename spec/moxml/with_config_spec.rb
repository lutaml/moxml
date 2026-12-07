# frozen_string_literal: true

require "spec_helper"

# Moxml.with_config is the config sandbox: nothing set inside the
# block outlives it. Config#default_adapter= stores the class-level
# default as a side effect, so the sandbox restores that too — a
# leaked engine choice re-selects the adapter for every later
# Moxml.new/parse in the process (the order-dependent reds in random
# local runs; CI's fixed order passes).
RSpec.describe "Moxml.with_config" do
  it "restores the class-level default adapter set inside the block" do
    stored_before = Moxml::Config.stored_default_adapter
    effective_before = Moxml::Config.default_adapter
    Moxml.with_config do
      Moxml.configure { |config| config.default_adapter = :oga }
      expect(Moxml::Config.default_adapter).to eq(:oga)
    end

    expect(Moxml::Config.default_adapter).to eq(effective_before)
    expect(Moxml::Config.stored_default_adapter).to eq(stored_before)
  end

  it "keeps an explicitly stored default past the block" do
    stored_before = Moxml::Config.stored_default_adapter
    Moxml::Config.default_adapter = :nokogiri
    Moxml.with_config do
      Moxml.configure { |config| config.default_adapter = :oga }
    end

    expect(Moxml::Config.default_adapter).to eq(:nokogiri)
    expect(Moxml::Config.stored_default_adapter).to eq(:nokogiri)
  ensure
    Moxml::Config.default_adapter = stored_before
  end
end
