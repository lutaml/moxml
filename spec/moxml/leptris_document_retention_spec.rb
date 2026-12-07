# frozen_string_literal: true

require "spec_helper"

# lutaml-model#1352: the leptris adapter recorded every parsed
# document's root native in a class-level registry, which on the strong
# engines (Ruby >= 4.0, Context::WEAK_WRAPPERS false) pinned the
# document, its tree and every wrapper minted over it for the process.
# The registry is the pre-1.9.163.5 document lookup; where the native
# layer exposes the owning document (NATIVE_MUTATIONS_COHERENT) nothing
# reads it. Specs assert the GC outcome, as the retention contract is
# exactly that outcome; a single document's worth of slack covers the
# allocator pools.
RSpec.describe "leptris parsed-document retention (#1352)" do
  def live_elements
    GC.start
    GC.start
    ObjectSpace.each_object(::Leptris::XML::Element).count
  end

  it "lets parsed trees go once their documents are dropped" do
    ctx = Moxml.new(:leptris)
    body = "<r>#{'<x><y>v</y></x>' * 120}</r>"

    ctx.parse(body)
    baseline = live_elements

    5.times { ctx.parse(body) }
    # One document's worth (360 elements) of slack for pooled natives;
    # before the fix, five documents' roots were held (1,800+).
    expect(live_elements - baseline).to be <= 400
  end

  it "still answers a native node's owning document" do
    ctx = Moxml.new(:leptris)
    doc = ctx.parse("<r><x>v</x></r>")
    x = doc.root.children.first

    expect(x.document.to_xml).to eq(doc.to_xml)
  end
end
