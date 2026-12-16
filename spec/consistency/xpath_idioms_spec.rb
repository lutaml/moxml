# frozen_string_literal: true

# Processing model §Names and namespaces (normative): pinned here.
# Processing model §Document order and traversal (normative): pinned here.
# Processing model §XPath evaluation (normative): pinned here.

require "spec_helper"

# Cross-adapter XPath idioms that nokogiri consumers rely on:
#
# - The literal xmlns: prefix resolves against the default namespace
#   (the libxml2 quirk that is nokogiri's documented way to match
#   default-namespaced elements; leptris carries it since engine
#   1.9.359 / leptris-ruby#469; moxml's own engine always has).
# - Attribute-terminal steps work in every path position
#   (leptris-ruby#458's table: //a/@id, //@id, r/a/@id,
#   //*[f()]/@id — fixed by the engine's VM path work).
CML_NS = "http://www.xml-cml.org/schema"
ACI_NS = "http://www.xml-cml.org/schema/asciichem"

RSpec.describe "XPath idioms across adapters" do
  let(:default_ns_xml) do
    '<svgmap xmlns="http://www.example.org/doc"><target href="a"/></svgmap>'
  end
  let(:plain_xml) { '<r><a id="x"><b/></a></r>' }
  let(:cml_xml) do
    <<~XML
      <molecule xmlns="#{CML_NS}" xmlns:aci="#{ACI_NS}" id="m1">
        <atomArray><atom id="a1"/></atomArray>
        <aci:group multiplicity="2" bracket="paren" atomRefs="a1"/>
      </molecule>
    XML
  end

  Moxml::Adapter::AVAILABLE_ADAPTERS.each do |adapter_name|
    next if adapter_name == :headed_ox # same engine as :ox

    context "with #{adapter_name}" do
      let(:ctx) { Moxml.new(adapter_name) }

      before do
        if adapter_name == :leptris &&
            Gem::Version.new(Leptris::VERSION) < Gem::Version.new("1.9.359.0")
          skip "binding #{Leptris::VERSION} predates the xmlns: fix (1.9.359)"
        end
      end

      it "matches default-namespaced elements via the xmlns: prefix" do
        doc = ctx.parse(default_ns_xml)
        targets = doc.root.xpath("./xmlns:target")
        expect(targets.length).to eq(1)
        expect(targets.first.name).to eq("target")
      end

      it "keeps explicit namespace bindings winning over the idiom" do
        doc = ctx.parse(default_ns_xml)
        targets = doc.root.xpath("./xmlns:target", "xmlns" => "urn:bogus")
        expect(targets).to be_empty
      end

      it "addresses the no-namespace default with an empty xmlns binding" do
        doc = ctx.parse(
          '<root xmlns="urn:a"><child xmlns="urn:b"><leaf xmlns=""/></child></root>',
        )
        leaf = doc.at_xpath("//xmlns:leaf", "xmlns" => "")
        expect(leaf&.name).to eq("leaf")
      end

      # The inverse of the idiom (model §Names and namespaces): a bare
      # name test never matches a default-namespaced element.
      it "matches unprefixed name tests against no-namespace elements only" do
        doc = ctx.parse('<doc><plain xmlns="urn:a"/><child/></doc>')
        expect(doc.xpath("//child").length).to eq(1)
        expect(doc.xpath("//plain")).to be_empty
        expect(doc.xpath("count(//plain)")).to eq(0.0)
      end

      # Model §Document order: a mixed node-set reads as the element,
      # then its namespace nodes, then its attributes, then its
      # children — the libxml2 node-set order every lane answers.
      it "orders mixed node-sets element, namespaces, attributes, children" do
        doc = ctx.parse('<r xmlns:p="urn:p"><a id="1" p:k="v"><c/></a><b/></r>')
        set = doc.root.xpath(".//* | .//@* | .//namespace::*")
        expect(set.map(&:node_type)).to eq(
          %i[namespace element namespace attribute attribute element namespace element namespace],
        )
      end

      # Each element owns its namespace nodes (XPath data model): one
      # shared declaration is four distinct nodes across four elements,
      # even where the adapter shares one native per declaration.
      it "counts one namespace node per element, not per declaration" do
        doc = ctx.parse('<r xmlns:p="urn:p"><a><c/></a><b/></r>')
        expect(doc.root.xpath("count(.//namespace::p)")).to eq(4.0)
        expect(doc.root.xpath(".//namespace::p").to_a.size).to eq(4)
      end

      it "resolves attribute-terminal steps in every path position" do
        doc = ctx.parse(plain_xml)
        expect(doc.xpath("//a/@id").first&.value).to eq("x")
        expect(doc.xpath("//@id").first&.value).to eq("x")
        expect(doc.xpath("r/a/@id").first&.value).to eq("x")
        expect(doc.xpath("//*[local-name()='a']/@id").first&.value).to eq("x")
      end

      # Issue #395: bindings hashes arrive in both key spellings
      # (symbols are the common Nokogiri idiom); the engines must
      # resolve both — a symbol-key miss falls through to
      # prefix-spelling matching and namespaced elements never match.
      # asciichem's CML group extraction rides exactly this shape.
      it "resolves symbol-keyed namespace bindings" do
        doc = ctx.parse(cml_xml)
        mols = doc.xpath("//cml:molecule", cml: CML_NS)
        expect(mols.to_a.size).to eq(1)

        groups = mols.first.xpath("./aci:group", aci: ACI_NS)
        expect(groups.to_a.size).to eq(1)
        expect(groups.first["multiplicity"]).to eq("2")
      end

      it "resolves string-keyed namespace bindings identically" do
        doc = ctx.parse(cml_xml)
        expect(doc.xpath("//cml:molecule", "cml" => CML_NS).to_a.size).to eq(1)
      end

      # moxml#393: a relative name-test path on the DOCUMENT resolves
      # laxly, descendant-anchored at the root — Nokogiri's own
      # Document#at/#search semantics, now pinned for every adapter.
      # Axes, node types and "." keep strict document context.
      it "resolves document-context relative name-test paths from the root" do
        doc = ctx.parse(plain_xml)
        expect(doc.at("a/b")&.name).to eq("b")
        expect(doc.at_xpath("a/b")&.name).to eq("b")
        expect(doc.xpath("a/b").map(&:name)).to eq(["b"])
        expect(doc.xpath("a | r").map(&:name).sort).to eq(%w(a r))
        expect(doc.xpath("missing").map(&:name)).to eq([])
        expect(doc.at_xpath("missing")).to be_nil
      end

      it "keeps non-name-test expressions in document context" do
        doc = ctx.parse(plain_xml)
        expect(doc.at_xpath(".")).to be_truthy
        expect(doc.at_xpath("/*")&.name).to eq("r")
        expect(doc.at_xpath("/r")&.name).to eq("r")
      end

      it "answers scalar XPath functions unwrapped and uniform" do
        doc = ctx.parse(plain_xml)
        expect(doc.xpath("count(//a)")).to eq(1.0)
        expect(doc.xpath("string(//a/@id)")).to eq("x")
        expect(doc.xpath("boolean(//b)")).to be(true)
        expect(doc.at_xpath("count(//a)")).to eq(1.0)
      end

      # XPath 1.0 §3.4 comparison semantics: node-set operands compare
      # existentially — true when SOME node in the set satisfies the
      # comparison — and an empty node-set satisfies nothing (so an
      # absent attribute answers false for `!=` as well as for `=`).
      # Pinned from issue #697: the Ruby engine collapsed the set to
      # its first node (nil when absent), turning `nil != ""` true.
      it "compares node-sets existentially (an absent attribute is never unequal)" do
        doc = ctx.parse(
          '<a xmlns="urn:x"><e id="noattr"/><e id="empty" language=""/>' \
          '<e id="en" language="en"/></a>',
        )
        ids = ->(q) { doc.xpath(q).map { |n| n["id"] } }

        expect(ids.call('//xmlns:e[@language != ""]')).to eq(["en"])
        expect(ids.call('//xmlns:e[@language = ""]')).to eq(["empty"])
        expect(ids.call('//xmlns:e[@language != "en"]')).to eq(["empty"])
        expect(ids.call('//xmlns:e[@language = "en"]')).to eq(["en"])

        expect(doc.xpath('//xmlns:e/@language != ""')).to be(true)
        expect(doc.xpath('//xmlns:e/@something != "x"')).to be(false)
        expect(doc.xpath('//xmlns:e/@something = "x"')).to be(false)
      end

      # The parent of an attribute node is its OWNER element
      # (XPath 1.0 section 2.2) — the load-bearing arm of standoc's
      # svg id disambiguation (#474).
      it "answers the parent-of-attribute step with the owner element" do
        doc = ctx.parse("<r><svg id='s'><use id='u'/></svg></r>")
        svg = doc.xpath("//*[local-name()='svg']").first
        expect(svg.xpath("./@id/..").map(&:name)).to eq(["svg"])
        expect(svg.xpath("./@id/parent::*").map(&:name)).to eq(["svg"])
        expect(
          svg.xpath(".//*[@id] | ./@id/..").map(&:name).sort,
        ).to eq(%w[svg use])
      end

      # The live-tree contract: a sibling inserted after an XPath
      # evaluation must be visible to at_xpath and xpath. leptris's
      # node-set lane caches a document index that sibling insertions
      # do not rebuild (engine bug, tracked upstream); the adapter
      # routes such documents to the reference engine until a child
      # insertion rebuilds the index.
      it "answers at_xpath and xpath from the live tree after a sibling insertion" do
        doc = ctx.parse("<r><a><b/></a></r>")
        doc.xpath("//a")
        doc.at("//a").next = "<c/>"
        expect(doc.at("//c")&.name).to eq("c")
        expect(doc.xpath("//c").map(&:name)).to eq(["c"])
        expect(doc.at_xpath("count(//c)")).to eq(1.0)
      end

      # Attribute wrappers participate in node equality and document
      # ordering: standoc's svg cleanup compares and sorts result
      # sets that carry parent-wired attributes. Equality across an
      # attribute and a node must answer (false), never raise, and
      # two wrappers over one attribute are the same node.
      it "compares attribute identity and orders attribute results" do
        doc = ctx.parse("<r><svg id='a'><p>x</p></svg><svg id='b'/></r>")

        attr_a = doc.xpath("//*[@id='a']").first.attributes.to_a.first
        attr_b = doc.xpath("//*[@id='b']").first.attributes.to_a.first
        expect(doc.root.children.to_a.first == attr_a).to be(false)
        expect(
          attr_a == doc.xpath("//*[@id='a']").first.attributes.to_a.first,
        ).to be(true)
        expect(attr_a == attr_b).to be(false)

        expect(doc.xpath("//@id").map(&:value)).to eq(%w[a b])

        # XPath document order: an attribute sorts after its owner
        # element and before the element's children.
        svg = doc.xpath("//*[@id='a']").first
        expect(
          svg.xpath("./@* | ./p").map do |node|
            node.is_a?(Moxml::Attribute) ? "@#{node.name}" : node.name
          end,
        ).to eq(%w[@id p])
      end
    end
  end
end
