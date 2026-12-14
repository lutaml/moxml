# frozen_string_literal: true

require "spec_helper"

RSpec.describe Moxml::Adapter do
  describe "adapter loading" do
    it "provides Nokogiri adapter" do
      # Engine-adapter constants come into existence through the load
      # seam (Adapter.load requires the adapter file); the constant is
      # not defined until then, so the example must go through the
      # seam rather than reference it cold (order-dependent flake).
      expect(described_class.load(:nokogiri)).to be_a(Class)
      expect(described_class::Nokogiri.ancestors).to include(Moxml::Adapter::Base)
    end

    it "provides Base adapter class" do
      expect(described_class::Base).to be_a(Class)
    end
  end
end
