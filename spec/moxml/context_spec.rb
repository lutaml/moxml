# frozen_string_literal: true

require "spec_helper"

RSpec.describe Moxml::Context do
  let(:context) { described_class.new }

  describe "#parse" do
    it "parses XML string" do
      doc = context.parse("<root><child/></root>")
      expect(doc).to be_a(Moxml::Document)
      expect(doc.root.name).to eq("root")
    end
  end

  describe "#parse_html" do
    it "delegates to the adapter's HTML mode" do
      ctx = Moxml.new(:nokogiri)
      doc = ctx.parse_html(%(<p>x</p>))
      expect(doc.root.name).to eq("html")
    end

    it "raises Moxml::AdapterError on adapters without an HTML mode" do
      ctx = Moxml.new(:ox)
      expect { ctx.parse_html(%(<p>x</p>)) }.to raise_error(Moxml::AdapterError, /not supported/)
    end
  end

  describe "#config" do
    it "has a configuration" do
      expect(context.config).to be_a(Moxml::Config)
    end
  end

  describe "adapter access" do
    it "provides adapter through config" do
      expect(context.config.adapter).to be_a(Class)
      expect(context.config.adapter.ancestors).to include(Moxml::Adapter::Base)
    end
  end

  describe "#build" do
    it "creates a document via builder DSL" do
      doc = context.build do
        element("root") do
          element("child") do
            text("hello")
          end
        end
      end
      expect(doc).to be_a(Moxml::Document)
      expect(doc.root.name).to eq("root")
    end
  end

  describe "wrapper identity map" do
    it "hands back the same wrapper for the same native" do
      doc = context.parse("<root><item id='1'/></root>")
      first = doc.xpath("//item").first
      second = doc.xpath("//item").first
      expect(first).to equal(second)

      again = doc.root.children.last
      expect(again).to equal(first)
    end

    it "re-keys when refresh_native! swaps the native" do
      doc = context.create_document
      element = doc.create_element("x")
      doc.add_child(element)

      refreshed = doc.root
      expect(refreshed.name).to eq("x")

      # Exercise the swap explicitly: the map must answer the wrapper
      # under its CURRENT native after refresh_native!. (Probing the
      # pre-swap mint instead raced the wrap path — identity mints
      # register the map only when the canonical fast path was not
      # taken, which made the assertion order-sensitive.)
      replacement = doc.create_element("y")
      refreshed.refresh_native!(replacement.native)
      expect(context.wrapper_for(replacement.native)).to equal(refreshed)
    end
  end

  describe "#release" do
    it "forgets the registry's wrappers while they keep answering" do
      doc = context.parse("<root><a/></root>")
      node = doc.xpath("//a").first
      native = Object.new
      token = Object.new
      context.register_wrapper(native, token)
      expect(context.wrapper_for(native)).to equal(token)

      expect(context.release).to equal(context)

      expect(context.wrapper_for(native)).to be_nil
      expect(node.name).to eq("a")
      expect(node.xpath("..").first.name).to eq("root")
      expect(node.document.to_xml).to include("<a>")
    end
  end

  describe "#for_document" do
    it "shares the configuration and the entity registry under a registry of its own" do
      scoped = context.for_document

      expect(scoped).not_to equal(context)
      expect(scoped.config).to equal(context.config)
      expect(scoped.entity_registry).to equal(context.entity_registry)

      doc = scoped.parse("<root><a/></root>")
      expect(doc.context).to equal(scoped)
      expect(doc.xpath("//a").first.context).to equal(scoped)

      native = Object.new
      scoped.register_wrapper(native, native)
      expect(scoped.wrapper_for(native)).to equal(native)
      expect(context.wrapper_for(native)).to be_nil
    end
  end

  # #648: on the strong-registry engines (CRuby < 3.4 and >= 4.0) a
  # registered wrapper pins its native, and the native its whole
  # document, for the context's lifetime until the context releases.
  # A scope that dies with its document lets go on either lane.
  describe "registry retention" do
    let(:payload_class) { Class.new { attr_accessor :native } }

    def live_payloads
      ObjectSpace.each_object(payload_class).count
    end

    def collect
      # Frames of our own over the dead ones that carried the pair: a
      # conservative stack scan must not resurrect them.
      scrub_stack
      GC.start(full_mark: true, immediate_sweep: true)
    end

    def collect_until_gone
      50.times do
        return if live_payloads.zero?

        collect
      end
    end

    def scrub_stack(depth = 256)
      return if depth.zero?

      scrub_stack(depth - 1)
    end

    before do
      skip "ObjectSpace not available on this engine" unless defined?(ObjectSpace.each_object)
    end

    it "lets a registered native go once the context releases it" do
      skip "requires a strong-registry engine" if Moxml::Context::WEAK_WRAPPERS

      register_pair(context)
      collect
      expect(live_payloads).to eq(2)

      context.release
      collect_until_gone
      expect(live_payloads).to eq(0)
    end

    it "collects a document-scoped context's wrappers with the context" do
      register_pair(context.for_document)
      collect_until_gone

      expect(live_payloads).to eq(0)
    end

    private

    # Built in its own frame so no stale stack slot keeps the pair
    # alive past the return.
    def register_pair(target)
      native = payload_class.new
      wrapper = payload_class.new
      wrapper.native = native
      target.register_wrapper(native, wrapper)
      nil
    end
  end
end
