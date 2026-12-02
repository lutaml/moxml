# frozen_string_literal: true

require "spec_helper"
require "moxml/c14n"

SIG = "<Signature xmlns=\"http://www.w3.org/2000/09/xmldsig#\"><SignedInfo>" \
      "<m xmlns=\"urn:m\">x</m></SignedInfo><Object>o</Object></Signature>"
ENVELOPED_DOC = %(<env><payload id="p1">data &amp; more</payload>#{SIG}<tail/></env>).freeze
ENVELOPED_EXCLUDE = '//*[not(ancestor-or-self::*[local-name()="Signature"])]'
SIGNATURE_XPATH = '//*[local-name()="Signature"]'

C14N_SUBSET_CORPUS = [
  ["apex attraction + text",
   %(<a xml:lang="en"><b id="1"><c>t</c></b><d/></a>), "//b",
   %(<b id="1" xml:lang="en"></b>)],
  ["explicit descendant inclusion",
   %(<a xml:lang="en"><b id="1"><c>t</c></b><d/></a>), "//b | //c",
   %(<b id="1" xml:lang="en"><c>t</c></b>)],
  ["direct character data of a matched element",
   %(<a><b>t</b><d/></a>), "//b", "<b>t</b>"],
  ["unmatched child element excluded",
   %(<a><b><c>t</c></b></a>), "//b", "<b></b>"],
  ["excluded sibling subtree",
   %(<a><b><c/></b><d/></a>), "//*[not(self::d)]",
   %(<a><b><c></c></b></a>)],
  ["attribute-only selection renders nothing",
   %(<a><b id="1"/></a>), "//@id", ""],
  # C14N renders a text-only node-set without its omitted parents.
  ["text selection", %(<a><b>t1</b><b>t2</b></a>), "//b/text()", "t1t2"],
  ["empty result", %(<a><b/></a>), "//missing", ""],
].freeze

COMMENTS_CASE = [
  "with_comments renders explicitly selected comments only",
  %(<a><!-- keep --><b><!-- in --><c/></b></a>), "//b | //comment()",
  %(<!-- keep -->\n<b><!-- in --></b>)
].freeze

COMMENTS_EXCLUDED_CASE = [
  "unselected comments stay out",
  %(<a><!-- keep --><b><!-- in --><c/></b></a>), "//b",
  %(<b></b>)
].freeze

COMMENTS_PADDING_LOSS = %i[ox headed_ox].freeze

# The nodes: face is the literal XMLDsig node-set (per-node
# evaluation, XmlsigSubset): membership — namespace and attribute
# nodes included — comes from the list, never implied by an
# element's match. The exc-c14n §2.2 example pins both processors
# on the same node-set: elem2 enveloped two different ways. (The
# selection spells its name test prefix-free so every lane — native
# engines included — resolves it without bindings.)
ELEM2_SUBSET_XPATH = "ancestor-or-self::*[local-name()='elem2']"
ELEM2_ENVELOPE_ONE = '<n0:local xmlns:n0="foo:bar" xmlns:n3="ftp://example.org">' \
                     '<n1:elem2 xmlns:n1="http://example.net" xml:lang="en">' \
                     '<n3:stuff xmlns:n3="ftp://example.org"/></n1:elem2></n0:local>'
ELEM2_ENVELOPE_TWO = '<n2:pdu xmlns:n1="http://example.com" ' \
                     'xmlns:n2="http://foo.example" xml:lang="fr" xml:space="retain">' \
                     '<n1:elem2 xmlns:n1="http://example.net" xml:lang="en">' \
                     '<n3:stuff xmlns:n3="ftp://example.org"/></n1:elem2></n2:pdu>'
ELEM2_EXCLUSIVE = '<n1:elem2 xmlns:n1="http://example.net" xml:lang="en">' \
                  '<n3:stuff xmlns:n3="ftp://example.org"></n3:stuff></n1:elem2>'
# [envelope, inclusive REC form] pairs (the exc-c14n §2.2 outputs).
ELEM2_INCLUSIVE = [
  [ELEM2_ENVELOPE_ONE,
   '<n1:elem2 xmlns:n0="foo:bar" xmlns:n1="http://example.net" ' \
   'xmlns:n3="ftp://example.org" xml:lang="en">' \
   "<n3:stuff></n3:stuff></n1:elem2>"],
  [ELEM2_ENVELOPE_TWO,
   '<n1:elem2 xmlns:n1="http://example.net" ' \
   'xmlns:n2="http://foo.example" xml:lang="en" ' \
   'xml:space="retain">' \
   '<n3:stuff xmlns:n3="ftp://example.org"></n3:stuff></n1:elem2>'],
].freeze

RSpec.describe "Moxml::C14n subset canonicalization" do
  # Node-set semantics follow the enveloped-signature interop
  # (libxml2/xmlsec): a matched element renders with its namespaces,
  # attributes and non-element children; child ELEMENTS need their
  # own match, so an excluded subtree stays excluded under matched
  # ancestors. Inheritable xml:* attributes of omitted ancestors and
  # apex namespace attraction still render (spec §2.3/§2.4/§3).
  describe "byte-identical subset canonical form across adapters" do
    Moxml::Adapter::AVAILABLE_ADAPTERS.each do |adapter_name|
      context "with the #{adapter_name} adapter" do
        let(:ctx) { Moxml.new(adapter_name) }

        C14N_SUBSET_CORPUS.each do |label, xml, xpath, expected|
          it "canonicalizes #{label}" do
            doc = ctx.parse(xml)
            expect(Moxml::C14n.canonicalize_subset(doc, xpath)).to eq(expected)
          end
        end

        # ox/headed_ox strip comment content padding at the parse
        # layer (D-06, pre-existing, same family as their PI content
        # loss); only the rendered-comment case depends on it.
        unless COMMENTS_PADDING_LOSS.include?(adapter_name)
          it COMMENTS_CASE[0] do
            doc = ctx.parse(COMMENTS_CASE[1])
            expect(Moxml::C14n.canonicalize_subset(doc, COMMENTS_CASE[2],
                                                   with_comments: true))
              .to eq(COMMENTS_CASE[3])
          end
        end

        it COMMENTS_EXCLUDED_CASE[0] do
          doc = ctx.parse(COMMENTS_EXCLUDED_CASE[1])
          expect(Moxml::C14n.canonicalize_subset(doc, COMMENTS_EXCLUDED_CASE[2],
                                                 with_comments: true))
            .to eq(COMMENTS_EXCLUDED_CASE[3])
        end
      end
    end
  end

  describe "enveloped-signature oracle" do
    it "equals canonicalizing the DOM with the Signature removed" do
      Moxml::Adapter::AVAILABLE_ADAPTERS.each do |adapter_name|
        subset = Moxml::C14n.canonicalize_subset(
          Moxml.new(adapter_name).parse(ENVELOPED_DOC), ENVELOPED_EXCLUDE
        )

        doc = Moxml.new(adapter_name).parse(ENVELOPED_DOC)
        doc.root.xpath(SIGNATURE_XPATH).to_a[0].remove
        removed = Moxml::C14n.canonicalize(doc.root)

        expect(subset).to eq(removed)
      end
    end
  end

  describe "input forms" do
    let(:ctx) { Moxml.new(:leptris) }

    it "accepts an XML string" do
      expect(Moxml::C14n.canonicalize_subset(%(<a><b>t</b></a>), "//b"))
        .to eq("<b>t</b>")
    end

    it "accepts an element source, paths relative to it" do
      doc = ctx.parse(%(<a><b><c>t</c></b></a>))
      b = doc.root.xpath("//b").to_a[0]
      expect(Moxml::C14n.canonicalize_subset(b, ".//c")).to eq("<c>t</c>")
    end
  end

  describe "the explicit node-set (nodes:) face" do
    Moxml::Adapter::AVAILABLE_ADAPTERS.each do |adapter_name|
      context "with the #{adapter_name} adapter" do
        let(:ctx) { Moxml.new(adapter_name) }

        def subset(doc)
          Moxml::C14n.canonicalize_subset(
            doc, nil, nodes: XmlsigSubset.select(doc.root, ELEM2_SUBSET_XPATH)
          )
        end

        it "renders namespace nodes only when they are in the node-set" do
          doc = ctx.parse('<a xmlns="urn:a" xmlns:p="urn:p"><p:b/></a>')
          nodes = XmlsigSubset.select(doc.root, "self::*[local-name()='b']")
          expect(Moxml::C14n.canonicalize_subset(doc, nil, nodes: nodes))
            .to eq("<p:b></p:b>")
        end

        it "carries xml:* onto elements whose parent is omitted, from any ancestor" do
          doc = ctx.parse('<r xml:lang="en"><a><b xml:lang="fr"><c/></b><d/></a></r>')
          nodes = XmlsigSubset.select(doc.root, "ancestor-or-self::a and not(self::b)")
          expect(Moxml::C14n.canonicalize_subset(doc, nil, nodes: nodes))
            .to eq('<a xml:lang="en"><c xml:lang="fr"></c><d></d></a>')
        end

        it "renders namespace nodes of omitted owners standalone" do
          doc = ctx.parse('<r xmlns="urn:r"><a xmlns:p="urn:p"><p:b/></a></r>')
          nodes = XmlsigSubset.select(
            doc.root,
            "self::*[local-name()='b'] or (string(self::node()) = 'urn:p')",
          )
          expect(Moxml::C14n.canonicalize_subset(doc, nil, nodes: nodes))
            .to eq(' xmlns:p="urn:p"<p:b xmlns:p="urn:p"></p:b>')
        end

        ELEM2_INCLUSIVE.each do |envelope, expected|
          it "matches the inclusive REC form for elem2 in #{envelope[1, 8]}" do
            expect(subset(ctx.parse(envelope))).to eq(expected)
          end
        end

        [ELEM2_ENVELOPE_ONE, ELEM2_ENVELOPE_TWO].each do |envelope|
          it "yields one exclusive form regardless of enveloping (#{envelope[1, 8]})" do
            doc = ctx.parse(envelope)
            expect(Moxml::C14n.canonicalize_subset(
                     doc, nil, algorithm: :exclusive10,
                               nodes: XmlsigSubset.select(doc.root, ELEM2_SUBSET_XPATH)
                   )).to eq(ELEM2_EXCLUSIVE)
          end
        end

        it "treats #default in the PrefixList per the inclusive rules" do
          doc = ctx.parse('<n1:elem2 xmlns="urn:d" xmlns:n1="http://example.net"/>')
          expect(Moxml::C14n.canonicalize_subset(
                   doc, nil, algorithm: :exclusive10, inclusive_namespaces: ["#default"],
                             nodes: XmlsigSubset.select(doc.root, ELEM2_SUBSET_XPATH)
                 )).to eq('<n1:elem2 xmlns="urn:d" xmlns:n1="http://example.net"></n1:elem2>')
        end
      end
    end
  end
end
