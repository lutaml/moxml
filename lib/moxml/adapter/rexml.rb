# frozen_string_literal: true

require "rexml/document"
require "rexml/xpath"
require "rexml/streamlistener"
require "set"

module Moxml
  module Adapter
    class Rexml < Base
      class << self
        def attachments
          @attachments ||= Moxml::NativeAttachment.new
        end

        def bare_set_qname_safe?
          true
        end

        def native_identity_stable?
          true
        end

        def element_indent_supported?
          true
        end

        def parse(xml, options = {}, _context = nil)
          xml = "" if xml.nil?

          # Transcode from the input's own encoding tag; encode returns
          # a fresh string (or self, already UTF-8) — the caller's
          # buffer is never retagged in place. The old non-frozen
          # branch force_encoding!-mutated the CALLER's string,
          # corrupting it (invalid UTF-8 tag) for every later parse.
          processed_xml = xml.encode("UTF-8")

          # Preprocess entities to avoid double-escaping on output
          processed_xml = preprocess_for_parse(processed_xml)

          native_doc = begin
            ::REXML::Document.new(processed_xml)
          rescue ::REXML::ParseException => e
            if options[:strict]
              raise Moxml::ParseError.new(
                e.message,
                line: e.line,
                source: xml.is_a?(String) ? xml[0..100] : nil,
              )
            end
            create_document
          rescue ::RuntimeError => e
            # REXML's entity-expansion cap (and any engine-level
            # guard) surfaces as a bare RuntimeError; the facade
            # names it (issue: taxonomy differential, huge-entity
            # class; the cap itself is D-16).
            raise Moxml::ParseError.new(
              e.message,
              source: xml.is_a?(String) ? xml[0..100] : nil,
            )
          end

          # Rootless parses (empty or declaration-only input) are
          # malformed: XML requires exactly one root. Nokogiri and
          # leptris raise at the engine; rexml returns a bare
          # document — the facade names it instead (loudness
          # differential, TODO.sota/01). Recover mode keeps the
          # rootless-document fallback with its diagnostics (#147).
          if options[:strict] && native_doc.respond_to?(:root) &&
              native_doc.root.nil?
            raise Moxml::ParseError.new(
              "document has no root element",
              source: xml.is_a?(String) ? xml[0..100] : nil,
            )
          end

          ctx = _context || Context.new(:rexml)
          doc = Wrappers::Document.new(native_doc, ctx)
          Entity::Restorer.new(doc).run if ctx.config.restore_entities
          doc
        end

        def extract_encoding_from_xml(xml)
          return "UTF-8" unless xml.start_with?("<?xml")

          decl_end = xml.index("?>")
          return "UTF-8" unless decl_end

          decl = xml[0...decl_end]
          match = decl.match(/encoding\s*=\s*["']([^"']+)["']/i)
          match ? match[1] : "UTF-8"
        end

        # SAX parsing implementation for REXML
        #
        # @param xml [String, IO] XML to parse
        # @param handler [Moxml::SAX::Handler] Moxml SAX handler
        # @return [void]
        def sax_parse(xml, handler)
          require "rexml/parsers/streamparser"
          require "rexml/source"

          bridge = REXMLStreamBridge.new(handler)

          xml_string = xml.is_a?(IO) || xml.is_a?(StringIO) ? xml.read : xml.to_s

          # StreamParser (rather than SAX2Parser) is used because
          # SAX2Parser normalizes plain "&#NN;" and "&amp;#NN;" attribute
          # literals to the same raw string, making spec-correct decoding
          # impossible after the fact. StreamParser delivers values in
          # the same decoded form as REXML's DOM.
          handler.on_start_document
          ::REXML::Parsers::StreamParser.new(xml_string, bridge).parse
          handler.on_end_document
        rescue ::REXML::ParseException => e
          error = Moxml::ParseError.new(e.message, line: e.line)
          handler.on_error(error)
        end

        def create_document(_native_doc = nil)
          ::REXML::Document.new
        end

        def create_native_element(name, _owner_doc = nil)
          ::REXML::Element.new(name.to_s)
        end

        def create_native_text(content, _owner_doc = nil)
          ::REXML::Text.new(content.to_s, true, nil)
        end

        def create_native_entity_reference(name, _owner_doc = nil)
          ::Moxml::Adapter::CustomizedRexml::EntityReference.new(name)
        end

        def entity_reference_name(node)
          node.name if node.is_a?(::Moxml::Adapter::CustomizedRexml::EntityReference)
        end

        def create_native_cdata(content, _owner_doc = nil)
          ::REXML::CData.new(content.to_s)
        end

        def create_native_comment(content, _owner_doc = nil)
          ::REXML::Comment.new(content.to_s)
        end

        def create_native_processing_instruction(target, content)
          # Clone strings to avoid frozen string errors
          ::REXML::Instruction.new(target.to_s.dup, content.to_s.dup)
        end

        def create_native_declaration(version, encoding, standalone)
          ::REXML::XMLDecl.new(version, encoding&.downcase, standalone)
        end

        def create_native_doctype(name, external_id, system_id)
          return nil unless name

          external = if external_id
                       system_id ? %(PUBLIC "#{external_id}" "#{system_id}") : %(PUBLIC "#{external_id}")
                     elsif system_id
                       %(SYSTEM "#{system_id}")
                     end
          external ? ::REXML::DocType.new(name.to_s, external) : ::REXML::DocType.new(name.to_s)
        end

        def set_root(doc, element)
          doc.delete_element(doc.root) if doc.root
          doc.add_element(element)
        end

        def node_type(node)
          case node
          when ::REXML::Document then :document
          when ::REXML::Element then :element
          when ::REXML::CData then :cdata
          when ::REXML::Text then :text
          when ::REXML::Comment then :comment
          when ::REXML::Attribute
            namespace_native?(node) ? :namespace : :attribute # but in fact it may be a namespace as well
          when ::REXML::Namespace then :namespace # we don't use this one
          when ::REXML::Instruction then :processing_instruction
          when ::REXML::DocType then :doctype
          when ::REXML::XMLDecl then :declaration
          when ::Moxml::Adapter::CustomizedRexml::EntityReference then :entity_reference
          else :unknown
          end
        end

        def set_node_name(node, name)
          case node
          when ::REXML::Element
            node.name = name.to_s
          when ::REXML::Instruction
            node.target = name.to_s
          end
        end

        def node_name(node)
          case node
          when ::REXML::Element, ::REXML::DocType
            node.name
          when ::REXML::XMLDecl
            "xml"
          when ::REXML::Instruction
            node.target
          end
        end

        def duplicate_node(node)
          if node.is_a?(::REXML::Parent)
            node.deep_clone
          else
            Marshal.load(Marshal.dump(node))
          end
        end

        def children(node, **_entity_bearing)
          return [] unless node.is_a?(::REXML::Parent)

          # Return all children preserving whitespace text nodes. The XML
          # declaration is document state, not a child node (model,
          # Object model), so it is never listed.
          result = node.children.grep_v(::REXML::XMLDecl)

          # Include any EntityReference wrappers stored alongside native
          # children. Native children are identity-unique; only this
          # concat can duplicate (the same wrapper added twice), so the
          # dedupe lives here and the common path stays scan-free.
          entity_refs = attachments.get(node, :entity_refs)
          if entity_refs
            result.concat(entity_refs).uniq!(&:object_id) || result
          else
            result
          end
        end

        def parent(node)
          node.parent
        end

        def next_sibling(node)
          current = node.next_sibling

          seen = {}
          while current
            if current.is_a?(::REXML::Text) && current.to_s.strip.empty?
              current = current.next_sibling
              next
            end

            if seen[current.object_id]
              current = current.next_sibling
              next
            end

            seen[current.object_id] = true
            break
          end

          current
        end

        def previous_sibling(node)
          current = node.previous_sibling

          seen = {}
          while current
            if current.is_a?(::REXML::Text) && current.to_s.strip.empty?
              current = current.previous_sibling
              next
            end

            if seen[current.object_id]
              current = current.previous_sibling
              next
            end

            seen[current.object_id] = true
            break
          end

          current
        end

        def document(node)
          node.document
        end

        def parse_fragment(xml, _context = nil)
          doc = parse("<m>#{xml}</m>").native
          children(root(doc))
        end

        def root(document)
          document.root
        end

        def attributes(element)
          return [] unless element.is_a?(::REXML::Element)

          # Each real Attribute node, not Attributes#values: when two
          # attributes share a local name across namespaces, REXML's
          # values leaks its internal prefix-grouping Hash alongside
          # the Attribute objects (issue #95).
          result = []
          element.attributes.each_attribute do |attr|
            next if attr.prefix.to_s.start_with?("xmlns")
            # REXML yields the default declaration with an empty prefix
            # and name "xmlns"; treat it like any other declaration.
            next if attr.name == "xmlns" && attr.prefix.to_s.empty?

            result << attr
          end
          result
        end

        def attribute_element(attribute)
          attribute.element
        end

        def set_attribute(element, name, value)
          element.attributes[name&.to_s] = value&.to_s
          element.attributes.get_attribute(name&.to_s)
        end

        def set_attribute_name(attribute, name)
          old_name = attribute.expanded_name
          attribute.name = name
          # Rexml doesn't change the keys of the attributes hash
          element = attribute.element
          element.attributes.delete(old_name)
          element.attributes << attribute
          attribute
        end

        def set_attribute_value(attribute, value)
          attribute.normalized = value
          attribute
        end

        def remove_attribute_native(attribute)
          attribute.element.attributes.delete(attribute.expanded_name)
          attribute
        end

        def get_attribute(element, name)
          element.attributes.get_attribute(name)
        end

        def get_attribute_value(element, name)
          element.attributes[name]
        end

        def remove_attribute(element, name)
          element.delete_attribute(name.to_s)
        end

        def add_child(element, child)
          # Special handling for declarations on REXML documents
          if element.is_a?(::REXML::Document) && child.is_a?(::REXML::XMLDecl)
            # Track declaration state in attachment map
            attachments.set(element, :xml_declaration, child)
          end

          case child
          when String
            element.add_text(child)
            append_child_sequence(element, :native)
          when ::Moxml::Adapter::CustomizedRexml::EntityReference
            # REXML doesn't support custom node types in its tree.
            # Store alongside native children via attachment map.
            refs = attachments.get(element, :entity_refs) || []
            refs << child
            attachments.set(element, :entity_refs, refs)
            append_child_sequence(element, :eref)
          else
            element.add(child)
            append_child_sequence(element, :native)
          end
        end

        def append_child_sequence(element, type)
          seq = attachments.get(element, :child_sequence) || []
          seq << type
          attachments.set(element, :child_sequence, seq)
        end

        def add_previous_sibling(node, sibling)
          parent = node.parent
          # caveat: Rexml fails if children belong to the same parent and are already in a correct order
          # example: "<root><a/><b/></root>"
          # add_previous_sibling(node_b, node_a)
          # result: "<root><b/><a/></root>"
          # expected result: "<root><a/><b/></root>"
          parent.insert_before(node, sibling)
        end

        def add_next_sibling(node, sibling)
          parent = node.parent
          parent.insert_after(node, sibling)
        end

        def remove(node)
          # Special handling for declarations on REXML documents
          if node.is_a?(::REXML::XMLDecl) && node.parent.is_a?(::REXML::Document)
            # Clear declaration state in attachment map
            attachments.set(node.parent, :xml_declaration, nil)
          end

          node.remove
        end

        def replace(node, new_node)
          node.replace_with(new_node)
        end

        def replace_children(element, children)
          element.children.each(&:remove)
          children.each { |child| element.add(child) }
        end

        def declaration_attribute(node, name)
          case name
          when "version"
            node.version
          when "encoding"
            node.encoding
          when "standalone"
            node.standalone
          end
        end

        def set_declaration_attribute(node, name, value)
          case name
          when "version"
            node.version = value
          when "encoding"
            node.encoding = value
          when "standalone"
            node.standalone = value
          end
        end

        def comment_content(node)
          node.string
        end

        def set_comment_content(node, content)
          node.string = content.to_s
        end

        def cdata_content(node)
          node.value
        end

        def set_cdata_content(node, content)
          node.value = content.to_s
        end

        def processing_instruction_target(node)
          node.target
        end

        def processing_instruction_content(node)
          node.content.to_s
        end

        def set_processing_instruction_content(node, content)
          node.content = content.to_s
        end

        def text_content(node)
          case node
          when ::REXML::Text, ::REXML::CData
            node.value.to_s
          when ::Moxml::Adapter::CustomizedRexml::EntityReference
            ""
          when ::REXML::Element
            # Extract text recursively from all children to match other adapters
            extract_text_recursively(node)
          end.to_s
        end

        def extract_text_recursively(element)
          return "" unless element

          text = ""
          begin
            element.children.each do |child|
              case child
              when ::REXML::Text
                # Preserve original spacing from text nodes exactly including newlines and all whitespace
                text += child.value
              when ::REXML::Element
                # Extract text recursively from child element
                child_text = extract_text_recursively(child)
                # Concatenate directly like other adapters - NO SPACE INSERTION
                text += child_text
              end
            end
          rescue ::RuntimeError => e
            # rexml expands entities lazily: the parse accepts, the
            # read hits the expansion guard (D-16). The facade names
            # it instead of leaking the bare RuntimeError.
            raise Moxml::Error,
                  "entity expansion limit exceeded (rexml guard, D-16): " \
                  "#{e.message}"
          end
          # Don't strip - preserve original spacing including newlines
          text
        end

        def inner_text(node)
          # Get direct text children only, filter duplicates
          text_children = node.children
            .grep(::REXML::Text)
            .uniq(&:object_id)
          text_children.map(&:value).join
        end

        def set_text_content(node, content)
          case node
          when ::REXML::Text, ::REXML::CData
            node.value = content.to_s
          when ::REXML::Element
            # Remove existing text nodes to prevent duplicates
            node.texts.each(&:remove)
            # Add new text content
            node.add_text(content.to_s)
          end
        end

        # add a namespace definition, keep the element name unchanged
        def create_native_namespace(element, prefix, uri)
          element.add_namespace(prefix.to_s, uri)
          ::REXML::Attribute.new(prefix.to_s, uri, element)
        end

        # REXML keys a default declaration made at runtime as "xmlns:"
        # and one parsed with the document as "xmlns", the Attribute
        # being named "xmlns" either way — a lookup by name finds only
        # the parsed one, so the declaration is found by its shape and
        # removed under its own key.
        def remove_namespace_definition(element, prefix)
          namespace_definitions(element).each do |attr|
            next unless attr.name == (prefix || "xmlns").to_s

            element.attributes.delete(attr.expanded_name)
          end
          nil
        end

        # add a namespace prefix to the element name AND a namespace definition
        def set_namespace(element, ns)
          if ns.nil?
            # Nil-clear contract (issue #164): the XML Namespaces 1.0
            # undeclaration, plus an unqualified name.
            element.add_namespace(nil, "") if element.is_a?(::REXML::Element)
            element.name = element.name.to_s.sub(/\A(?:\w+):/, "")
            return element
          end

          prefix = ns.name.to_s.empty? ? "xmlns" : ns.name.to_s
          if element.is_a?(::REXML::Element)
            element.add_namespace(prefix,
                                  ns.value)
          end
          # Renames the node in place (works for elements and
          # attributes alike); the caller keeps tracking the same
          # native.
          # Local part only — a qname create_element leaves "p:c"
          # and prefixing it again would double (issue #208).
          local = element.name.to_s.split(":", 2)[-1]
          element.name = "#{prefix}:#{local}"
          element
        end

        def namespace_prefix(node)
          node.name unless node.name == "xmlns"
        end

        def namespace_uri(node)
          node.value
        end

        # REXML has no namespace object: declarations are xmlns
        # attributes, and the synthetic natives minted below carry the
        # same spelling so node_type recognizes either as :namespace.
        def namespace_native?(node)
          return false unless node.is_a?(::REXML::Attribute)

          node.prefix == "xmlns" ||
            (node.name == "xmlns" && node.prefix.to_s.empty?)
        end

        def namespace_native(prefix, uri, owner)
          key = prefix.to_s.empty? ? "xmlns" : "xmlns:#{prefix}"
          ::REXML::Attribute.new(key, uri, owner)
        end

        def namespace(node)
          prefix = node.prefix
          uri = node.namespace(prefix)
          return if prefix.to_s.empty? && uri.to_s.empty?

          owner = node.is_a?(::REXML::Attribute) ? node.element : node
          namespace_native(prefix, uri, owner)
        end

        def namespace_definitions(node)
          return [] unless node.is_a?(::REXML::Element)

          result = []
          node.attributes.each_attribute do |attr|
            next unless attr.prefix == "xmlns" || (attr.name == "xmlns" && attr.prefix.to_s.empty?)

            result << attr
          end
          result
        end

        def in_scope_namespaces(element)
          element.namespaces.map do |prefix, uri|
            namespace_native(prefix, uri, element)
          end
        end

        # Doctype accessor methods
        def doctype_name(native)
          native.name
        end

        def doctype_external_id(native)
          # Constructed doctypes keep the identifier as a raw
          # external_id string; parsed ones populate public directly
          native.public ||
            native.external_id&.match(/PUBLIC\s+"([^"]*)"/)&.[](1)
        end

        def doctype_system_id(native)
          return native.system if native.system

          quoted = native.external_id&.scan(/"([^"]*)"/)
          quoted&.last&.first
        end

        # not used at the moment
        # but may be useful when the xpath is upgraded to work with namespaces
        def prepare_xpath_namespaces(node)
          ns = {}

          # Get all namespace definitions in scope
          all_ns = namespace_definitions(node)

          # Convert to XPath-friendly format
          all_ns.each do |prefix, uri|
            if prefix.to_s.empty?
              ns["xmlns"] = uri
            else
              ns[prefix] = uri
            end
          end

          ns
        end

        # rubocop:disable Lint/UnusedMethodArgument -- the protocol passes the
        # priming triple; engines without a bulk mint ignore it
        def xpath(node, expression, namespaces = {}, context: nil)
          # rubocop:enable Lint/UnusedMethodArgument
          # REXML's engine answers no text nodes for text() node
          # tests (D-07, both axes), matches unprefixed name tests
          # against default-namespaced elements (the model's
          # no-namespace rule), and silently answers an empty set for
          # an XPath 2.0+ function call; the reference engine answers
          # the first two and names the unsupported function.
          if expression.match?(/\btext\s*\(/) ||
              Moxml::XPath.namespace_axis_expression?(expression) ||
              Moxml::XPath.unprefixed_name_test_expression?(expression) ||
              Moxml::XPath.xpath20_function_expression?(expression)
            return Moxml::XPath.evaluate_natives(
              node, expression, namespaces || {}, adapter: :rexml
            )
          end

          # XPath.match for every expression: get_elements only
          # handles simple child-name paths — attribute terminals,
          # absolute paths and predicates silently degrade there.
          # REXML resolves prefixes by string spelling — symbol-keyed
          # bindings (the common Nokogiri idiom) must normalize or
          # namespaced elements never match (issue #395).
          namespaces = namespaces.transform_keys(&:to_s) if
            namespaces.is_a?(Hash)
          results = if namespaces && !namespaces.empty?
                      ::REXML::XPath.match(node, expression, namespaces).to_a
                    else
                      ::REXML::XPath.match(node, expression).to_a
                    end
          # REXML answers unions in expression order (//a | //b on
          # <r><b/><a/></r> answers a,a,b); path results are
          # document-ordered by the model (TODO.sota/02, M3) —
          # re-order here, the oga lane's pattern.
          return results if results.empty?

          # Scalar arm: count()/string()/boolean()/arithmetic answer a
          # one-element array holding the value; the adapter contract
          # passes scalars through unwrapped (numbers as Float,
          # uniform with the other adapters).
          unless results.first.is_a?(::REXML::Node)
            value = results.first
            return value.is_a?(Numeric) ? value.to_f : value
          end

          ctx = Context.new(:rexml)
          wrapped = results.map { |n| Moxml::Node.wrap(n, ctx) }
          Moxml::XPath::Ordering.document_order(wrapped).map(&:native)
        rescue ::REXML::ParseException => e
          raise Moxml::XPathError.new(
            e.message,
            expression: expression,
            adapter: "REXML",
            node: node,
          )
        end

        def at_xpath(node, expression, namespaces = {})
          results = xpath(node, expression, namespaces)
          results.first
        end

        def serialize(node, options = {})
          output ||= +""

          if node.is_a?(::REXML::Document)
            # Check if we should include declaration
            # Priority: explicit option > check if document has xml_decl
            should_include_decl = if options.key?(:no_declaration)
                                    !options[:no_declaration]
                                  else
                                    # Include declaration only if document has xml_decl
                                    !node.xml_decl.nil?
                                  end

            # Include XML declaration only if should_include_decl and xml_decl exists
            if should_include_decl && node.xml_decl
              decl = node.xml_decl
              decl.encoding = options[:encoding] if options[:encoding]
              output << "<?xml"
              output << %( version="#{decl.version}") if decl.version
              output << %( encoding="#{decl.encoding}") if decl.encoding
              output << %( standalone="#{decl.standalone}") if decl.standalone
              output << "?>"
            end

            # output << "\n"
            node.doctype&.write(output)

            # Write processing instructions
            node.children.each do |child|
              next unless [::REXML::Instruction, ::REXML::CData,
                           ::REXML::Comment, ::REXML::Text].include?(child.class)

              write_with_formatter(child, output, options[:indent] || 2)
              # output << "\n"
            end

            if node.root
              write_with_formatter(node.root, output,
                                   options[:indent] || 2)
            end
          else
            write_with_formatter(node, output, options[:indent] || 2)
          end

          result = output.is_a?(StringIO) ? output.string : output
          result.strip
        end

        def has_declaration?(native_doc, wrapper)
          xml_decl = attachments.get(native_doc, :xml_declaration)
          if xml_decl.nil?
            if attachments.key?(native_doc, :xml_declaration)
              false
            else
              wrapper.has_xml_declaration
            end
          else
            true
          end
        end

        def remove_declaration(native_doc)
          attachments.set(native_doc, :xml_declaration, nil)
        end

        private

        def write_with_formatter(node, output, indent = 2)
          formatter = ::Moxml::Adapter::CustomizedRexml::Formatter.new(
            indentation: indent, self_close_empty: false, adapter: self,
          )
          formatter.write(node, output)
        end

        # Plan row stream (Moxml::Plan contract): pre-order element
        # rows over REXML's Ruby node objects.
        def plan_rows(native)
          root = native.is_a?(::REXML::Document) ? native.root : native
          return nil unless root

          walk = lambda do |el, depth|
            attrs = []
            el.attributes.each { |k, v| attrs << k << v }
            yield(el.name, attrs, el.text, depth)
            el.elements.each { |c| walk.call(c, depth + 1) }
          end
          walk.call(root, 0)
          true
        end

        public :plan_rows
      end
    end

    # Bridge between REXML StreamParser and Moxml SAX
    #
    # StreamParser (rather than SAX2Parser) is used because SAX2Parser
    # normalizes plain "&#NN;" and "&amp;#NN;" attribute literals to
    # the same raw string, which makes spec-correct decoding impossible
    # after the fact. StreamParser delivers attribute values in the
    # same decoded form as REXML's DOM.
    #
    # @private
    class REXMLStreamBridge
      include ::REXML::StreamListener
      include Moxml::SAX::NamespaceSplitter

      def initialize(handler)
        @handler = handler
      end

      def tag_start(name, attributes)
        attr_hash, ns_hash = split_attributes_and_namespaces(attributes)
        @handler.on_start_element(name, attr_hash, ns_hash)
      end

      def tag_end(name)
        @handler.on_end_element(name)
      end

      def text(text)
        @handler.on_characters(text)
      end

      def cdata(content)
        @handler.on_cdata(content)
      end

      def comment(text)
        @handler.on_comment(text)
      end

      def instruction(target, data)
        @handler.on_processing_instruction(target, data || "")
      end
    end
  end
end
