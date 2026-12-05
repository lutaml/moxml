# frozen_string_literal: true

module Moxml
  module Adapter
    class Leptris
      # Wire-format knowledge: the C serializer entry, the
      # canonicalization pass (apostrophes stay literal, optional
      # empty-element expansion), and the literal-region scanner that
      # keeps both from touching CDATA/comment/PI content.
      module Serialize
        # moxml canonical serialization: apostrophes stay literal
        # (only & < > " are escaped) and empty elements expand when the
        # caller asked for it — matching the other adapters' contract.
        # Runs segment-aware: CDATA content is literal and must not be
        # touched.
        # Regions whose content is literal and must never be rewritten.
        # Scanned positionally (String#index), not with a regex: the
        # scan is linear in the input length, so pathological document
        # content cannot blow up the serializer.
        LITERAL_REGIONS = {
          "<!--" => "-->",
          "<![CDATA[" => "]]>",
          "<?" => "?>",
        }.freeze

        # All quantifiers are possessive and the bare-part class
        # excludes "/" and ">": the possessive groups can never consume
        # the closing delimiter, so no backtracking is possible and the
        # match is linear even on malformed tags.
        EMPTY_ELEMENT_RE = %r{<([A-Za-z_][\w.:-]*+)((?:"[^"]*+"|'[^']*+'|[^<>"'/]++)*+)/>}

        def serialize(node, options = {})
          node = to_binding(node) if NATIVE_READ_LAYER
          # Entity restoration belongs to the wrapper layer
          # (Node#to_xml runs adapter.restore_entities for every
          # adapter); doing it here scanned the output a second time.
          xml = if native_expand?(node, options)
                  opts = options.dup
                  opts[:__expand_handled_natively] = true
                  normalize_serialization(raw_serialize(node, opts), opts)
                else
                  normalize_serialization(raw_serialize(node, options), options)
                end
          # The binding's FFI strings come back binary-tagged; the
          # engine encoded the bytes per this option, so tag them.
          xml.force_encoding(options[:encoding]) if options[:encoding]
          xml
        end

        # The binding's element face with all-default options — the
        # frozen splat keeps the hot argless path allocation-free.
        # Native expand-empty (engine #882, libleptris 1.9.95,
        # bindings 1.9.144): empty elements emit <a></a> through a
        # C-side ext entry — the Ruby full-output regex rewrite and
        # its "/>" probe scan drop out of the element path. The
        # document face does not expose the option yet; documents
        # keep the Ruby pass.
        ELEMENT_DEFAULT_KWARGS = { indent: 0, no_decl: true, encoding: nil }.freeze
        ELEMENT_EXPAND_KWARGS =
          { indent: 0, no_decl: true, encoding: nil, expand_empty: true }.freeze

        # Elements (not documents) with expand_empty and NO
        # indent-unit string: the C ext entry handles expansion. The
        # element unit serializer does not take the flag — those keep
        # the Ruby pass.
        def native_expand?(node, options)
          options[:expand_empty] &&
            !node.is_a?(::Leptris::XML::Document) &&
            !options[:indent_text].is_a?(String)
        end

        def raw_serialize(node, options)
          # CDATA must precede Text in this chain: CDATA < Text in the
          # binding, so a Text branch first would swallow CDATA nodes.
          case node
          when CustomizedLeptris::Declaration, CustomizedLeptris::Doctype,
               CustomizedLeptris::EntityReference
            return node.to_xml
          when ::Leptris::XML::CDATA
            return XmlEmitter.cdata(node.content)
          when ::Leptris::XML::Comment
            return "<!--#{node.content}-->"
          when ::Leptris::XML::ProcessingInstruction
            content = node.content.to_s
            return content.empty? ? "<?#{node.target}?>" : "<?#{node.target} #{content}?>"
          when ::Leptris::XML::Text, CustomizedLeptris::TextSegment
            return XmlEmitter.escape_text(node.content.to_s)
          when ::Leptris::XML::Document
            return serialize_document(node, options)
          end

          # Element serialization never emits a declaration — the C
          # element serializer ignores the flag (verified
          # byte-identical); skipping the declaration fetch avoids a
          # document attachment walk per element serialize. Likewise
          # an unset encoding serializes UTF-8 — byte-identical to an
          # explicit "UTF-8" — and the binding then reuses its shared
          # DEFAULT_OPTIONS instead of rebuilding an options struct
          # per call; the wrapper force-tags the string either way.
          indent = options.fetch(:indent, 0)
          encoding = options[:encoding] == "UTF-8" ? nil : options[:encoding]
          native_expand = native_expand?(node, options)
          # Element output always ends with the close tag (the stray
          # trailing newline on a non-ASCII last text child was fixed
          # engine side in 1.9.42).
          if indent.zero? && encoding.nil?
            node.to_xml(**(native_expand ? ELEMENT_EXPAND_KWARGS : ELEMENT_DEFAULT_KWARGS))
          else
            kwargs = { indent: indent, no_decl: true, encoding: encoding }
            kwargs[:expand_empty] = true if native_expand
            if INDENT_UNIT_SUPPORTED && options[:indent_text].is_a?(String)
              kwargs[:indent_text] = options[:indent_text]
            end
            node.to_xml(**kwargs)
          end
        end

        # Expand-empty for the shapes the engine does not handle
        # natively (documents; elements serialized with an indent-unit
        # string). The libxml2-layout serializer keeps attribute
        # apostrophes literal, and the bare-& / raw-< emission bugs are
        # fixed below the binding floor (1.9.60, 1.9.80) — the
        # consistency round-trips and the parse-under-pressure spec
        # fail loudly on any regression.
        def normalize_serialization(xml, options)
          needs_expand = options[:expand_empty] &&
            !options[:__expand_handled_natively] &&
            xml.include?("/>")
          return xml unless needs_expand

          out = +""
          pos = 0
          while pos < xml.length
            opener_at, terminator = next_literal_region(xml, pos)
            if opener_at.nil?
              out << normalize_markup(xml[pos..])
              break
            end

            out << normalize_markup(xml[pos...opener_at])
            search_from = opener_at + opener_at_offset(terminator)
            close = xml.index(terminator, search_from)
            close_end = close.nil? ? xml.length : close + terminator.length
            out << xml[opener_at...close_end]
            pos = close_end
          end
          out
        end

        # Nearest literal region at/after from: [position, terminator].
        def next_literal_region(xml, from)
          best = nil
          best_terminator = nil
          LITERAL_REGIONS.each do |opener, terminator|
            idx = xml.index(opener, from)
            next if idx.nil?

            if best.nil? || idx < best
              best = idx
              best_terminator = terminator
            end
          end
          best.nil? ? nil : [best, best_terminator]
        end

        # Search for a terminator past its opener's overlap-safe offset
        # ("-->" cannot start inside "<!--").
        def opener_at_offset(terminator)
          terminator == "-->" ? 4 : 0
        end

        # Expand empty elements outside literal regions: this never sees
        # CDATA/comment/PI content, where markup is literal data.
        def normalize_markup(markup)
          markup.gsub(EMPTY_ELEMENT_RE) do
            "<#{Regexp.last_match(1)}#{Regexp.last_match(2)}></#{Regexp.last_match(1)}>"
          end
        end
      end
    end
  end
end
