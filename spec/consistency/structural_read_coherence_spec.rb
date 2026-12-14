# frozen_string_literal: true

# The structural reads (parent / next_sibling / previous_sibling) are
# memoized against the context's mutation clock, so the pin is their
# one obligation — a memoized read never answers differently from a
# fresh read of the tree, whatever mutations happened between reads.
# Pinned here, per adapter; every read answered before a mutation
# must retire with the clock.
require "spec_helper"

RSpec.describe "Structural read coherence across mutations" do
  Moxml::Adapter::AVAILABLE_ADAPTERS.each do |adapter_name|
    next if adapter_name == :headed_ox # same engine as :ox

    context "with #{adapter_name}" do
      let(:ctx) { Moxml.new(adapter_name) }
      let(:adapter) { ctx.config.adapter }

      def fresh_read(node, method_name)
        native = adapter.public_send(method_name, node.native)
        native && Moxml::Node.wrap(native, ctx)
      end

      def expect_coherent(node)
        expect(node.parent&.name).to eq(fresh_read(node, :parent)&.name)
        expect(node.next_sibling&.name).to eq(fresh_read(node, :next_sibling)&.name)
        expect(node.previous_sibling&.name).to eq(fresh_read(node, :previous_sibling)&.name)
      end

      it "tracks a re-parent through parent=" do
        root = ctx.parse("<r><a/><b/></r>").root
        a = root.at_xpath("*[local-name()='a']")
        b = root.at_xpath("*[local-name()='b']")

        expect(b.parent&.name).to eq("r")
        expect(a.next_sibling&.name).to eq("b")
        expect(b.previous_sibling&.name).to eq("a")

        b.parent = a
        expect(b.parent&.name).to eq("a")
        expect(a.next_sibling).to be_nil
        expect(b.previous_sibling).to be_nil
        expect_coherent(a)
        expect_coherent(b)
      end

      it "tracks a detach through remove" do
        root = ctx.parse("<r><a/><b/></r>").root
        a = root.at_xpath("*[local-name()='a']")
        b = root.at_xpath("*[local-name()='b']")

        expect(a.parent&.name).to eq("r")
        expect(a.next_sibling&.name).to eq("b")
        expect(b.previous_sibling&.name).to eq("a")

        a.remove
        expect(a.next_sibling).to be_nil
        expect(b.previous_sibling).to be_nil
        expect_coherent(a)
        expect_coherent(b)
      end

      it "tracks sibling insertions through next= / previous=" do
        root = ctx.parse("<r><a/></r>").root
        a = root.at_xpath("*[local-name()='a']")
        expect(a.next_sibling).to be_nil
        expect(a.previous_sibling).to be_nil

        a.next = "<b/>"
        expect(a.next_sibling&.name).to eq("b")
        expect(a.previous_sibling).to be_nil

        a.previous = "<c/>"
        expect(a.previous_sibling&.name).to eq("c")
        expect(a.next_sibling&.name).to eq("b")
        expect_coherent(a)
      end

      it "tracks a replacement through replace" do
        root = ctx.parse("<r><a/><b/></r>").root
        a = root.at_xpath("*[local-name()='a']")
        b = root.at_xpath("*[local-name()='b']")
        expect(b.previous_sibling&.name).to eq("a")

        a.replace(root.document.create_element("x"))
        expect(b.previous_sibling&.name).to eq("x")
        expect_coherent(a)
        expect_coherent(b)
      end

      it "tracks whole-list replacement through children= and inner_xml=" do
        root = ctx.parse("<r><a/><b/></r>").root
        a = root.at_xpath("*[local-name()='a']")
        b = root.at_xpath("*[local-name()='b']")
        expect(a.next_sibling&.name).to eq("b")

        root.children = "<x/><y/>"
        expect_coherent(a)
        expect_coherent(b)
        x = root.at_xpath("*[local-name()='x']")
        expect(x.next_sibling&.name).to eq("y")

        root.inner_xml = "<z/>"
        expect_coherent(x)
        expect(root.at_xpath("*[local-name()='z']").next_sibling).to be_nil
      end

      it "tracks a document-level attach on a root read while detached" do
        doc = ctx.create_document
        el = doc.create_element("r")
        expect(el.parent).to be_nil

        doc.add_child(el)
        expect(el.parent).to be_a(Moxml::Document)
        expect_coherent(el)
      end

      it "tracks a root install on elements read before and after" do
        doc = ctx.parse("<r/>")
        old_root = doc.root
        new_root = doc.create_element("new-root")
        expect(old_root.parent).to be_a(Moxml::Document)
        expect(new_root.parent).to be_nil

        doc.root = new_root
        expect(doc.root&.name).to eq("new-root")
        expect(new_root.parent).to be_a(Moxml::Document)
        expect_coherent(old_root)
        expect_coherent(new_root)
      end
    end
  end
end
