# frozen_string_literal: true

require "spec_helper"

RSpec.describe Moxml::NodeSet do
  let(:context) { Moxml.new }
  let(:doc) { context.parse("<root><child/><child/><child/></root>") }

  describe "#length" do
    it "returns number of nodes" do
      nodes = doc.root.children
      expect(nodes.length).to eq(3)
    end
  end

  describe "#[]" do
    it "accesses nodes by index" do
      nodes = doc.root.children
      expect(nodes[0]).to be_a(Moxml::Element)
      expect(nodes[0].name).to eq("child")
    end
  end

  describe "#each" do
    it "iterates over nodes" do
      nodes = doc.root.children
      count = 0
      nodes.each { |_node| count += 1 }
      expect(count).to eq(3)
    end
  end

  describe "#empty?" do
    it "returns true when empty" do
      nodes = doc.create_element("empty").children
      expect(nodes).to be_empty
    end
  end

  describe "public surface (issue #26)" do
    it "exposes raw natives only through native_nodes" do
      children = doc.root.children
      expect(children.native_nodes).not_to include(a_kind_of(Moxml::Node))
      expect(children).not_to respond_to(:nodes)
    end

    it "wraps through the Enumerable surface" do
      expect(doc.root.children.map { |c| c.is_a?(Moxml::Element) }.uniq).to eq([true])
    end
  end

  describe "prewrapped adoption fast path (leptris)" do
    let(:leptris_ctx) { Moxml.new(:leptris) }

    it "handles repeated each, early break, indexed reads, to_a isolation, and push" do
      doc = leptris_ctx.parse("<r><a/><b/><c/></r>")
      set = doc.root.elements

      # Early break must not mark unvisited rows adopted
      seen = []
      set.each do |node|
        seen << node.name
        break if node.name == "a"
      end
      expect(seen).to eq(["a"])
      expect(set[2].name).to eq("c")
      expect(set[-1].name).to eq("c")

      # Full pass activates the adoption fast path; repeated passes match
      expect(set.map(&:name)).to eq(%w[a b c])
      expect(set.map(&:name)).to eq(%w[a b c])
      expect(set.first.name).to eq("a")
      expect(set.last.name).to eq("c")

      # to_a returns an isolated copy (caller mutation must not corrupt the set)
      arr = set.to_a
      arr.clear
      expect(set.to_a.map(&:name)).to eq(%w[a b c])

      # Push retires the prewrapped fast path cleanly
      extra = doc.create_element("d")
      set << extra
      expect(set.map(&:name)).to eq(%w[a b c d])
    end
  end
end
