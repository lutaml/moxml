# frozen_string_literal: true

# Processing model §Names and namespaces (normative): pinned here.
require "spec_helper"

# Namespace declarations are not attributes (#653). "xmlns" and
# "xmlns:*" name declarations on every adapter: a read answers nil and
# the attribute listings omit them; a write through the attribute face
# declares the prefix — a real declaration, never a look-alike
# attribute — under the one declaration rule: the URI already declared
# is a no-op, a different URI is a named error, never a duplicate
# attribute, an ignored write, or a silent replacement. Removal takes
# the declaration away where the engine has a removal face and is a
# named NotImplementedError where it has none — never a silent no-op.
# Engines whose native library exposes no declaration removal.
NO_REMOVAL_FACE = %i[nokogiri libxml].freeze

RSpec.describe "Namespace declarations across adapters" do
  Moxml::Adapter::AVAILABLE_ADAPTERS.each do |adapter_name|
    next if adapter_name == :headed_ox # same engine as :ox

    context "with #{adapter_name}" do
      let(:ctx) { Moxml.new(adapter_name) }

      def declarations(element)
        element.namespace_definitions.map { |ns| [ns.prefix, ns.uri] }
      end

      it "reads xmlns names as no attribute and omits them from the listings" do
        root = ctx.parse('<r xmlns="http://d.org/" xmlns:p="http://p.org/" a="1"/>').root
        expect(root["xmlns"]).to be_nil
        expect(root["xmlns:p"]).to be_nil
        expect(root.attribute_pairs.map(&:first)).to eq(["a"])
        expect(declarations(root)).to contain_exactly([nil, "http://d.org/"], ["p", "http://p.org/"])
      end

      it "declares a fresh prefix through the attribute face" do
        root = ctx.parse("<r><a/></r>").root
        root["xmlns"] = "http://d.org/"
        root["xmlns:p"] = "http://p.org/"

        expect(declarations(root)).to contain_exactly([nil, "http://d.org/"], ["p", "http://p.org/"])
        expect(root.to_xml).to include('xmlns="http://d.org/"', 'xmlns:p="http://p.org/"')
        expect(root["xmlns"]).to be_nil
      end

      it "treats a rewrite with the declared URI as a no-op" do
        root = ctx.parse('<r xmlns="http://d.org/" xmlns:p="http://p.org/"/>').root
        root["xmlns"] = "http://d.org/"
        root["xmlns:p"] = "http://p.org/"
        root.add_namespace(nil, "http://d.org/")
        root.add_namespace("p", "http://p.org/")

        expect(root.to_xml.scan("xmlns=").size).to eq(1)
        expect(root.to_xml.scan("xmlns:p=").size).to eq(1)
        expect(declarations(root)).to contain_exactly([nil, "http://d.org/"], ["p", "http://p.org/"])
      end

      it "names a different URI over a declared prefix instead of duplicating it" do
        root = ctx.parse('<r xmlns="http://d.org/" xmlns:p="http://p.org/"/>').root
        expect { root["xmlns"] = "http://other.org/" }
          .to raise_error(Moxml::NamespaceError) { |error| expect(error.uri).to eq("http://other.org/") }
        expect { root["xmlns:p"] = "http://other.org/" }
          .to raise_error(Moxml::NamespaceError) { |error| expect(error.prefix).to eq("p") }
        expect { root.add_namespace("p", "http://other.org/") }
          .to raise_error(Moxml::NamespaceError)

        expect(declarations(root)).to contain_exactly([nil, "http://d.org/"], ["p", "http://p.org/"])
      end

      it "removes a declared prefix, or names the missing face" do
        root = ctx.parse('<r xmlns="http://d.org/" xmlns:p="http://p.org/"/>').root
        if NO_REMOVAL_FACE.include?(adapter_name)
          expect { root.remove_attribute("xmlns") }
            .to raise_error(Moxml::NotImplementedError, /removing the declaration/)
        else
          expect(root.remove_attribute("xmlns:p")).to be_nil
          expect(root.remove_attribute("xmlns")).to be_nil
          expect(declarations(root)).to be_empty
          expect(root.to_xml.strip).to eq("<r></r>")
        end
        expect(root.remove_attribute("xmlns:zz")).to be_nil
      end
    end
  end
end
