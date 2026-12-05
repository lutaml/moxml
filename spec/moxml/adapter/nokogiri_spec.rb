# frozen_string_literal: true

require "tempfile"

require "nokogiri"
require "moxml/adapter/nokogiri"

RSpec.describe Moxml::Adapter::Nokogiri do
  around do |example|
    Moxml.with_config(:nokogiri, true, "UTF-8") do
      example.run
    end
  end

  it_behaves_like "xml adapter"

  describe "HTML parsing" do
    let(:ctx) { Moxml.new(:nokogiri) }

    it "synthesizes the html/body structure with lowercased names" do
      doc = ctx.parse_html(%(<DIV CLASS="x">t</DIV>))
      expect(doc.root.name).to eq("html")
      body = doc.root.children.find(&:element?)
      expect(body.name).to eq("body")
      expect(body.at_xpath(".//div")["class"]).to eq("x")
    end

    it "implies end tags and decodes HTML entities" do
      doc = ctx.parse_html(%(<ul><li>caf&eacute;</ul>))
      expect(doc.xpath("//li").map(&:text)).to eq(["caf\u00e9"])
    end
  end

  describe "recover-mode error channel" do
    it "exposes recoverable syntax errors as parse_errors" do
      doc = Moxml.new(:nokogiri).parse("<root><unclosed>", strict: false)
      expect(doc.parse_errors).not_to be_empty
      expect(doc.parse_errors).to all(be_a(String))
    end
  end

  # libxml2 takes the document URL at parse only (no url= setter): an
  # explicit base_uri and a File input's path both ride the parse-time
  # URL, so the native document and Document#base_uri agree.
  describe "document URL at parse time" do
    let(:ctx) { Moxml.new(:nokogiri) }

    it "carries an explicit base URI on the native document" do
      doc = ctx.parse("<r/>", base_uri: "https://example.org/doc.xml")
      expect(doc.native.url).to eq("https://example.org/doc.xml")
    end

    it "carries a File input's path unless told otherwise" do
      Tempfile.create(["moxml-native-url", ".xml"]) do |file|
        file.write("<r/>")
        file.close

        doc = File.open(file.path, "rb") { |io| ctx.parse(io) }
        expect(doc.native.url).to eq(file.path)

        none = File.open(file.path, "rb") { |io| ctx.parse(io, base_uri: nil) }
        expect(none.native.url).to be_nil
      end
    end
  end

  # libxml2 truncates text nodes over XML_MAX_TEXT_LENGTH (10MB) —
  # silently in recover mode — unless XML_PARSE_HUGE is set. The
  # adapter always passes huge so large documents keep their data.
  describe "XML_PARSE_HUGE (large documents)" do
    let(:ctx) { Moxml.new(:nokogiri) }
    let(:huge_xml) { "<r>#{'x' * 10_000_001}</r>" }

    it "keeps text nodes over 10MB intact in recover mode" do
      doc = ctx.parse(huge_xml, strict: false)
      expect(doc.root.children.first.text.length).to eq(10_000_001)
    end

    it "keeps text nodes over 10MB intact in strict mode" do
      doc = ctx.parse(huge_xml)
      expect(doc.root.children.first.text.length).to eq(10_000_001)
    end
  end
end
