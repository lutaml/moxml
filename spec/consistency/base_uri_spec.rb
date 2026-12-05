# frozen_string_literal: true

# Processing model §Parsing (normative): pinned here.
require "spec_helper"
require "tempfile"

DOC_URI = "https://example.org/dir/doc.xml"

# Document base URI (model §Parsing): parse(xml, base_uri: uri) records
# the URI the document was parsed with — a File input defaults to its
# path — and Document#base_uri (Nokogiri's #url) answers it on every
# adapter. Engines that carry the URI evaluate base-uri() (xml:base-aware)
# and document-uri() against it; every other lane raises the named
# unsupported-function error — never an empty answer.
RSpec.describe "Document base URI across adapters" do
  Moxml::Adapter::AVAILABLE_ADAPTERS.each do |adapter_name|
    next if adapter_name == :headed_ox # same engine as :ox

    context "with #{adapter_name}" do
      let(:ctx) { Moxml.new(adapter_name) }
      # Engines whose document carries the URI evaluate the URI
      # functions against it; every other lane names the function.
      let(:carries_uri) do
        adapter_name == :leptris &&
          Leptris::XML::FFI.respond_to?(:leptris_document_set_uri)
      end

      it "answers nil without a base URI and the given URI with one" do
        expect(ctx.parse("<r/>").base_uri).to be_nil
        expect(ctx.parse("<r/>").url).to be_nil

        doc = ctx.parse("<r/>", base_uri: DOC_URI)
        expect(doc.base_uri).to eq(DOC_URI)
        expect(doc.url).to eq(doc.base_uri)
      end

      it "defaults a File input's base URI to its path unless told otherwise" do
        Tempfile.create(["moxml-base-uri", ".xml"]) do |file|
          file.write("<r/>")
          file.close

          from_file = lambda do |options = {}|
            File.open(file.path, "rb") { |io| ctx.parse(io, options) }
          end
          expect(from_file.call.base_uri).to eq(file.path)
          expect(from_file.call(base_uri: nil).base_uri).to be_nil
          expect(from_file.call(base_uri: DOC_URI).base_uri).to eq(DOC_URI)
          if carries_uri
            expect(from_file.call.at_xpath("document-uri(/)").to_s).to eq(file.path)
          end
        end
      end

      it "evaluates base-uri() and document-uri() only where the engine carries the URI" do
        doc = ctx.parse('<r xml:base="sub/"><a/></r>', base_uri: DOC_URI)

        if carries_uri
          expect(doc.root.xpath("base-uri(.)").to_s).to eq("https://example.org/dir/sub/")
          expect(doc.at_xpath("base-uri(//a)").to_s).to eq("https://example.org/dir/sub/")
          expect(doc.at_xpath("document-uri(/)").to_s).to eq(DOC_URI)
        else
          expect { doc.root.xpath("base-uri(.)") }.to raise_error(Moxml::XPathError, /base-uri/)
          expect { doc.xpath("document-uri(/)") }.to raise_error(Moxml::XPathError, /document-uri/)
        end
      end
    end
  end
end
