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

  it "does not retain documents across parse-and-drop cycles" do
    # The #1352 symptom is ACCUMULATION: a process parsing and dropping
    # documents retained one more set per parse, whatever else it held.
    # The assertion is therefore growth-bounded against a warm
    # baseline, not an absolute zero — other live documents in the
    # process (other examples') are not this example's business.
    ctx.parse(body)
    GC.start
    GC.start
    baseline_docs = live(Leptris::XML::Document)
    baseline_elements = live(Leptris::XML::Element)

    3.times do
      documents = Array.new(3) { ctx.parse(body) }
      # Bridged nodes, as a consumer's hydrator mints them; each one
      # answers its owning document (the memoized path).
      bridged = documents.flat_map { |doc| doc.root.children.map(&:native) }
        .map { |native| Moxml::Node.wrap(native, ctx) }
      bridged.each(&:document)
      expect(live(Leptris::XML::Document)).to be > baseline_docs

      bridged.clear
      documents.clear
      ctx.release
      GC.start
      GC.start

      expect(live(Leptris::XML::Document)).to be <= baseline_docs
      expect(live(Leptris::XML::Element)).to be <= baseline_elements
    end
  end

  it "still answers a bridged node's owning document" do
    doc = ctx.parse("<r><x>v</x></r>")
    x = Moxml::Node.wrap(doc.root.children.first.native, ctx)

    expect(x.document.to_xml).to eq(doc.to_xml)
    expect(x.document).to equal(Moxml::Node.wrap(doc.root.children.first.native, ctx).document)
  end
end
