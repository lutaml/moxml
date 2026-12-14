# frozen_string_literal: true

# Processing model §Tree (document children): a node detached from the
# tree has no parent; a PI or comment attached at the document level is
# a child of the document — listed by children, parented to it, and
# serialized — exactly like a parse-time prolog/epilog node. Engines
# without the comment face name it (loud degradation), never drop it.
require "spec_helper"

RSpec.describe "Document-level attach and detach" do
  Moxml::Adapter::AVAILABLE_ADAPTERS.each do |adapter_name|
    next if adapter_name == :headed_ox # same engine as :ox

    context "with #{adapter_name}" do
      let(:ctx) { Moxml.new(adapter_name) }

      it "answers nil for a removed node's parent" do
        root = ctx.parse("<r><a/><b/></r>").root
        a = root.children.find { |n| n.is_a?(Moxml::Element) && n.name == "a" }
        b = root.children.find { |n| n.is_a?(Moxml::Element) && n.name == "b" }
        expect(a.parent&.name).to eq("r")

        a.remove
        expect(a.parent).to be_nil
        expect(b.parent&.name).to eq("r")
        expect(root.to_xml).not_to include("<a")
      end

      it "answers nil for a replaced node's parent" do
        root = ctx.parse("<r><a/><b/></r>").root
        a = root.children.find { |n| n.is_a?(Moxml::Element) && n.name == "a" }

        a.replace(root.document.create_element("x"))
        expect(a.parent).to be_nil
        expect(root.to_xml).to include("<x")
        expect(root.to_xml).not_to include("<a")
      end

      it "answers nil for children= removed nodes' parents" do
        root = ctx.parse("<r><a/><b/></r>").root
        a = root.children.find { |n| n.is_a?(Moxml::Element) && n.name == "a" }

        root.children = "<x/>"
        expect(a.parent).to be_nil
        expect(root.to_xml).to include("<x")
      end

      it "attaches a PI at the document level as a listed, parented, serialized child" do
        doc = ctx.parse("<r/>")
        pi = doc.create_processing_instruction("x-thing", "a=1")
        doc.add_child(pi)

        expect(pi.parent).to be_a(Moxml::Document)
        expect(doc.children.map(&:name)).to include("x-thing")
        expect(doc.to_xml).to include("<?x-thing a=1?>")
      end

      it "attaches a comment at the document level, or names the missing face" do
        doc = ctx.parse("<r/>")
        comment = doc.create_comment("note")
        begin
          doc.add_child(comment)
        rescue Moxml::NotImplementedError
          # leptris: document-level comments await the engine face
          # (leptris#1032) — loud degradation, never a silent drop.
          next
        end

        expect(comment.parent).to be_a(Moxml::Document)
        expect(doc.to_xml).to include("<!--note-->")
        comment_types = doc.children.grep(Moxml::Comment)
        expect(comment_types.map(&:name)).to include("comment")
      end
    end
  end
end
