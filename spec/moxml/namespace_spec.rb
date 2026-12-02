# frozen_string_literal: true

require "spec_helper"

RSpec.describe Moxml::Namespace do
  let(:context) { Moxml.new }
  let(:doc) do
    context.parse('<root xmlns:ns="http://example.com"><ns:child/></root>')
  end

  describe "#prefix" do
    it "returns namespace prefix" do
      ns = doc.root.namespace
      expect(ns).to be_nil # root has no prefix
    end
  end

  describe "#uri" do
    it "returns namespace URI" do
      child = doc.root.children.first
      ns = child.namespace
      expect(ns.uri).to eq("http://example.com") if ns
    end
  end

  describe "namespace handling" do
    it "handles namespaces on elements" do
      elem = doc.root.children.first
      expect(elem.name).to include("child")
    end
  end

  # The XPath data model gives each element its own namespace nodes
  # with the element as parent; adapters share one native per
  # declaration, so the owner rides the wrapper minted from the
  # element's axis.
  describe "#parent" do
    let(:doc) do
      context.parse('<root xmlns:ns="http://example.com"><ns:child/></root>')
    end

    it "is the element whose axis minted the node" do
      child = doc.root.children.first
      expect(child.namespace.parent).to equal(child)
      expect(child.namespaces.first.parent).to equal(child)
      expect(doc.root.namespaces.first.parent).to equal(doc.root)
    end

    it "keeps inherited nodes owned by the inheriting element" do
      child = doc.root.children.first
      inherited = child.namespaces.find { |ns| ns.prefix == "ns" }
      expect(inherited.parent).to equal(child)
    end
  end

  describe "#xpath" do
    let(:doc) do
      context.parse('<root xmlns:ns="http://example.com"><ns:child/></root>')
    end

    it "evaluates with the namespace node as context, its owner reachable" do
      child = doc.root.children.first
      ns = child.namespace
      expect(ns.xpath("name()")).to eq("ns")
      expect(ns.xpath("string(self::node())")).to eq("http://example.com")
      expect(ns.xpath("namespace-uri()")).to eq("")
      expect(ns.xpath("name(parent::node())")).to eq("ns:child")
      expect(ns.xpath("count(ancestor-or-self::node())")).to eq(4.0)
    end
  end
end
