# frozen_string_literal: true

require "spec_helper"

# lutaml-model#1352: the leptris adapter recorded every parsed
# document's root in a class-level registry and memoized every bridge
# in another, both strong on the engines where Context::WEAK_WRAPPERS is
# false (Ruby >= 4.0, moxml#303). A binding document recorded there
# pinned its native tree and its wrappers for the process: a consumer
# parsing one large document per example retained every document it
# parsed. The registry is the pre-1.9.163.5 document lookup, which
# doc_for never reads once the native layer exposes the owning document,
# and the memo is a fast path the binding's own wrap cache already
# serves. This spec pins the outcome: once the consumer drops its
# documents and releases the context, nothing of them stays.
RSpec.describe "leptris parsed-document retention (#1352)" do
  def live(klass)
    GC.start
    GC.start
    ObjectSpace.each_object(klass).count
  end

  let(:ctx) { Moxml.new(:leptris) }
  let(:body) { "<r>#{'<x><y>v</y></x>' * 120}</r>" }

  it "lets dropped documents go once the context is released" do
    ctx.parse(body)
    documents = Array.new(3) { ctx.parse(body) }
    # Bridged nodes, as a consumer's hydrator mints them.
    bridged = documents.flat_map { |doc| doc.root.children.map(&:native) }
      .map { |native| Moxml::Node.wrap(native, ctx) }
    expect(live(Leptris::XML::Document)).to be >= 3
    expect(live(Leptris::XML::Element)).to be >= 3

    bridged.clear
    documents.clear
    ctx.release

    expect(live(Leptris::XML::Document)).to eq(0)
    expect(live(Leptris::XML::Element)).to eq(0)
  end

  it "still answers a bridged node's owning document" do
    doc = ctx.parse("<r><x>v</x></r>")
    x = Moxml::Node.wrap(doc.root.children.first.native, ctx)

    expect(x.document.to_xml).to eq(doc.to_xml)
    expect(x.document).to equal(Moxml::Node.wrap(doc.root.children.first.native, ctx).document)
  end
end
