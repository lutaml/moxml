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

      # #655: libxml2 binds a node attached under a default declaration
      # but never revisited the nodes already there — the lanes read
      # the same subtree two ways.
      it "lets a default declaration reach the element's existing unprefixed descendants" do
        root = ctx.parse('<r><a><b/></a><i xmlns="http://other.org/"><c/></i><u xmlns=""><d/></u></r>').root
        root.add_namespace(nil, "http://ud.org/")
        local = ->(name) { "*[local-name()='#{name}']" }
        resolved = lambda do |path|
          element = root.at_xpath(path)
          [element.namespace&.uri, element.xpath("namespace-uri(.)").to_s]
        end

        expect(root.namespace&.uri).to eq("http://ud.org/")
        expect(resolved.call(local.call("a"))).to eq(["http://ud.org/", "http://ud.org/"])
        expect(resolved.call("#{local.call('a')}/#{local.call('b')}")).to eq(["http://ud.org/", "http://ud.org/"])
        # oga's runtime registration overrides the islands' own
        # declarations, the empty one included (D-26).
        unless adapter_name == :oga # D-26
          island = "#{local.call('i')}/#{local.call('c')}"
          expect(resolved.call(island)).to eq(["http://other.org/", "http://other.org/"])
          undeclared = "#{local.call('u')}/#{local.call('d')}"
          expect(resolved.call(undeclared)).to eq([nil, ""])
        end
        expect(root.to_xml[/^<r[^>]*>/]).to eq('<r xmlns="http://ud.org/">')
      end

      # The namespace memo is nil-inclusive (an element in no namespace
      # is the common case, and re-crossing into the adapter per read
      # was a hot-path cost) — so the pin reads BEFORE declaring: a
      # cached nil must not outlive the scope bump.
      it "does not let a read answered before the declaration pin no-namespace" do
        root = ctx.parse("<r><a/></r>").root
        child = root.at_xpath("*[local-name()='a']")
        expect(child.namespace).to be_nil

        root.add_namespace(nil, "http://ud.org/")

        expect(child.namespace&.uri).to eq("http://ud.org/")
        expect(child.namespace_prefix).to be_nil
        expect(child.namespace_uri).to eq("http://ud.org/")
      end

      # The attribute's namespace memo keys on its native as well as
      # the scope generation, and `namespace=` retires it: in-place
      # adapters rebind the SAME native without a generation bump.
      # The pin asserts the memo's one obligation — it never answers
      # differently from a fresh read of the native — on every lane,
      # whatever that lane's rebinding face itself answers (on oga the
      # row-direct faces diverge; D-27).
      it "never lets an attribute's memoized namespace diverge from its native" do
        root = ctx.parse('<r xmlns:p="http://p.org/" xmlns:q="http://q.org/"><a p:k="v"/></r>').root
        attribute = root.at_xpath("*[local-name()='a']/@*[local-name()='k']")
        fresh_read = lambda do
          native_ns = ctx.config.adapter.namespace(attribute.native)
          native_ns && Moxml::Wrappers::Namespace.new(native_ns, ctx).uri
        end

        expect(attribute.namespace&.uri).to eq(fresh_read.call)
        begin
          attribute.namespace = root.namespace_definitions.find { |ns| ns.prefix == "q" }
        rescue Moxml::NotImplementedError, NoMethodError
          # leptris bindings before 1.9.470.1: the row carries no owner
          # element, so the rebind answers the named
          # NotImplementedError (leptris-ruby#712) — converged by the
          # binding's ResultAttr owner face in 1.9.470.1; the memo
          # obligation below still holds on every version.
          nil
        end
        expect(attribute.namespace&.uri).to eq(fresh_read.call)
      end

      # The row-direct contract: the DETACHED XPath `@*` result row
      # itself resolves its prefix in scope, rebinds, and reflects the
      # rebind in the tree — no trip through the element's attribute
      # surface. Converged on nokogiri, rexml, ox, libxml, and leptris
      # (leptris bindings >= 1.9.470.1 wire the result-row owner face,
      # leptris-ruby#712). oga's rows carry no owner element — D-27.
      def row_direct_namespace_lane?(name)
        return false if name == :oga # D-27

        return Moxml::Adapter::Leptris::RESULT_ROW_OWNER_FACE if name == :leptris

        true
      end
      it "resolves and rebinds through the detached XPath row itself" do
        unless row_direct_namespace_lane?(adapter_name)
          skip adapter_name == :oga ? "oga rows carry no owner element (D-27)" : "requires the leptris result-row owner face (leptris >= 1.9.470.1)"
        end
        root = ctx.parse('<r xmlns:p="http://p.org/" xmlns:q="http://q.org/"><a p:k="v"/></r>').root
        element = root.at_xpath("*[local-name()='a']")
        row = element.at_xpath("@p:k")

        expect(row.namespace&.uri).to eq("http://p.org/")
        row.namespace = root.namespace_definitions.find { |ns| ns.prefix == "q" }
        expect(row.namespace&.uri).to eq("http://q.org/")
        expect(element.to_xml).to include("q:k")
      end

      # The full attribute-namespace contract, through the element's
      # attribute surface (the element-referenced wrapper carries the
      # owner on every adapter): the prefix resolves in scope, the
      # rebind reaches the tree.
      it "resolves an attribute's prefix and reflects a rebind in the tree" do
        root = ctx.parse('<r xmlns:p="http://p.org/" xmlns:q="http://q.org/"><a p:k="v"/></r>').root
        element = root.at_xpath("*[local-name()='a']")
        attribute = element.attributes.find { |a| a.name == "k" }

        expect(attribute.namespace&.uri).to eq("http://p.org/")
        attribute.namespace = root.namespace_definitions.find { |ns| ns.prefix == "q" }
        expect(attribute.namespace&.uri).to eq("http://q.org/")
        expect(element.to_xml).to include("q:k")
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

      # A declaration made at runtime goes as completely as one parsed
      # with the document — out of the listings AND out of the
      # serialized form.
      it "removes a declaration made at runtime as completely as a parsed one" do
        root = ctx.parse("<r/>").root
        root["xmlns"] = "http://d.org/"
        root["xmlns:p"] = "http://p.org/"
        expect(root.to_xml).to include('xmlns="http://d.org/"', 'xmlns:p="http://p.org/"')

        if NO_REMOVAL_FACE.include?(adapter_name)
          expect { root.remove_namespace("p") }
            .to raise_error(Moxml::NotImplementedError, /removing the declaration/)
          expect(declarations(root)).to contain_exactly([nil, "http://d.org/"], ["p", "http://p.org/"])
        else
          expect(root.remove_namespace("p")).to equal(root)
          expect(declarations(root)).to contain_exactly([nil, "http://d.org/"])
          expect(root.to_xml).to include('xmlns="http://d.org/"')
          expect(root.to_xml).not_to include("xmlns:p=")
          expect(root.remove_namespace(nil)).to equal(root)
          expect(declarations(root)).to be_empty
          expect(root.to_xml.strip).to eq("<r></r>")
        end
      end
    end
  end
end
