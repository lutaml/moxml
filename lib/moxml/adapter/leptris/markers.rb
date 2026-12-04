# frozen_string_literal: true

module Moxml
  module Adapter
    class Leptris
      module Markers
        # Marker presence is a document-level fact: parse records it,
        # the ER builder path flips it, and the split/restore scans
        # consult it. Customized natives only exist as split products
        # of marker-bearing text, so they always report true.
        # doc is the binding document when the wrapper could resolve
        # it through its parent chain; the C climb is the fallback.
        def entity_bearing?(native, doc = nil)
          if NATIVE_READ_LAYER && native.is_a?(::Leptris::XML::NativeNode)
            return document_entity_bearing?(doc || doc_for(native))
          end

          case native
          when CustomizedLeptris::Declaration, CustomizedLeptris::Doctype,
             CustomizedLeptris::EntityReference, CustomizedLeptris::TextSegment
            true
          else
            # Parentless elements come only from Iterparse —
            # engine parsed, outside the marker pipeline: never
            # bearing.
            document_entity_bearing?(native.document)
          end
        end

        # The document-level verdict. A marker record decides (parse
        # writes it, the ER paths flip it); with no record, a built
        # document (create_document stamps :built) is entity-free until
        # an ER path records markers, while a document of unknown
        # provenance (XSLT output, a caller-wrapped native) stays
        # conservative. Built documents carry no marker record on
        # purpose: the document serializer's fast lane is gated on the
        # record's absence.
        def document_entity_bearing?(doc)
          return false if doc.nil?

          if attachments.key?(doc, :entity_markers)
            attachments.get(doc, :entity_markers) != false
          else
            !attachments.get(doc, :built)
          end
        end

        # Expand marker-bearing text nodes into the child sequence the
        # moxml contract exposes: text, EntityReference, text, ...
        def split_entity_markers(natives, parent)
          result = []
          natives.each do |child|
            # FFI Text#content returns a fresh unfrozen BINARY string:
            # retag in place (dup would be a throwaway allocation), but
            # before include? — BINARY.include? with the UTF-8 marker raises
            if child.is_a?(::Leptris::XML::Text)
              content = child.content
              content.force_encoding("UTF-8")
            end
            if content&.include?(Entity::MARKER)
              content.scan(/([^#{Entity::MARKER}]*)(?:#{Entity::MARKER}([\w.:-]+);)?/o) do
                text_part = Regexp.last_match(1)
                name = Regexp.last_match(2)
                result << CustomizedLeptris::TextSegment.new(text_part, parent) unless text_part.empty?
                result << CustomizedLeptris::EntityReference.new(name) if name
              end
            else
              result << child
            end
          end
          result
        end
      end
    end
  end
end
