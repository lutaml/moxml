# frozen_string_literal: true

require "nokogiri"

module Moxml
  module Adapter
    class Nokogiri < Base
      # libxslt-backed XSLT 1.0 (Moxml::XSLT contract).
      XSLT_SUPPORTED = true

      # XSD over libxml2 (issue #362.2): structured #362
      # ValidationError entries — libxml2 carries line/column in
      # the message ("L:C: SEV: ..."), which the mapping lifts.
      XSD_SUPPORTED = true

      class << self
        def attachments
          @attachments ||= Moxml::NativeAttachment.new
        end

        def bare_set_qname_safe?
          true
        end

        # Qualified-name reads are clean on this engine (verified by
        # the expanded-name specs); markers restore in-line when the
        # parse recorded them.
        def bare_get_qname_safe?
          true
        end

        # Nokogiri has a real fragment node type — its children ARE
        # the fragment's top-level nodes.
        def parse_fragment(xml, _context = nil)
          processed = Entity.preprocess_for_parse(xml)
          ::Nokogiri::XML::DocumentFragment.parse(processed) do |config|
            config.strict.nonet
            config.recover
            config.huge
          end.children.to_a
        end

        # Fast bare-name read for Element#[]: the native call plus,
        # only when the parse recorded entity markers, their
        # restoration (the resolver path's other real semantic).
        # The marker flag is constant per document — a WeakMap on
        # the adapter beats the per-read document fetch + attachment
        # hash chain.
        # Raw qualified-name read; the entity-restore decision is
        # the wrapper's (Element#[] rides its generation memo).
        def bare_attr_value(element, name)
          element[name.to_s]
        end

        def native_identity_stable?
          true
        end

        def element_indent_supported?
          true
        end

        # --- XSLT (Moxml::XSLT contract, libxslt-backed) ---

        def xslt_compile(sheet_source)
          ::Nokogiri::XSLT.parse(sheet_source)
        rescue ::RuntimeError => e
          # Nokogiri raises bare RuntimeError for compilation errors.
          raise Moxml::XsltError, "stylesheet compile failed: #{e.message}"
        end

        def xslt_apply_document(sheet, document_native, params)
          sheet.transform(document_native, params)
        rescue ::RuntimeError => e
          raise Moxml::XsltError, "transform failed: #{e.message}"
        end

        def xslt_apply_string(sheet, document_native, params)
          # libxslt always yields a document; the string face is its
          # serialization AS_XML (compact — the default to_xml would
          # re-indent and diverge from engines that serialize without
          # formatting).
          result = xslt_apply_document(sheet, document_native, params)
          result.to_xml(
            save_with: ::Nokogiri::XML::Node::SaveOptions::AS_XML,
          )
        end

        # libxml2-native inclusive C14N: delegated for the default
        # shape (Inclusive 1.0, no comments, no InclusiveNamespaces
        # prefix list) when the probe below proves libxml2's output
        # byte-identical to the Ruby reference (ported from canon).
        # Every other combination keeps the Ruby engine.
        # Lazy, not load-time: the probe exercises the wrapper layer
        # (Document/C14n), which is circular while THIS adapter file
        # is still loading.
        def native_inclusive10(native)
          return nil if native.nil?
          return nil unless native_c14n_byte_safe?

          native.canonicalize(::Nokogiri::XML::XML_C14N_1_0)
        end

        def native_c14n_byte_safe?
          return @native_c14n_byte_safe unless @native_c14n_byte_safe.nil?

          @native_c14n_byte_safe = begin
            probe_xml = %(<?xml version="1.0"?><doc xmlns:p="urn:p" xmlns="urn:d" b="2" a="1"><e p:x="v" z="w">t &amp; u</e><!-- c --></doc>)
            native_doc = ::Nokogiri::XML(probe_xml) { |c| c.strict.nonet }
            native = native_doc.root.canonicalize(::Nokogiri::XML::XML_C14N_1_0)
            wrapper = Wrappers::Document.new(native_doc, Context.new(:nokogiri))
            reference = Moxml::C14n::Inclusive10.new.canonicalize(wrapper.root)
            native == reference
          rescue StandardError
            false
          end
        end

        def set_root(doc, element)
          doc.root = element
        end

        def parse(xml, options = {}, _context = nil)
          processed_xml, entity_markers = Entity.preprocess_with_marker_flag(xml)

          # preprocess_entities always returns UTF-8, so tell Nokogiri to
          # parse as UTF-8 regardless of any original encoding option.
          native_doc = begin
            if options[:fragment]
              ::Nokogiri::XML::DocumentFragment.parse(processed_xml) do |config|
                config.strict.nonet
                config.recover unless options[:strict]
                config.noblanks if options[:noblanks]
                config.huge
              end
            else
              # libxml2 takes the document URL at parse only (there is
              # no url= setter): the base URI rides the url argument,
              # and Document#url answers it natively.
              ::Nokogiri::XML(processed_xml, options[:base_uri], "UTF-8") do |config|
                config.strict.nonet
                config.recover unless options[:strict]
                config.noblanks if options[:noblanks]
                # XML_PARSE_HUGE: lifts libxml2's arbitrary limits —
                # text nodes > 10MB are silently TRUNCATED at 10MB in
                # recover mode, so large documents lose data without
                # it (users parse >10MB XML).
                config.huge
              end
            end
          rescue ::Nokogiri::XML::SyntaxError => e
            raise Moxml::ParseError.new(e.message, line: e.line,
                                                   column: e.column)
          end

          # Use provided context if available, otherwise create new one
          ctx = _context || Context.new(:nokogiri)
          attachments.set(native_doc, :entity_markers, entity_markers)
          Wrappers::Document.new(native_doc, ctx)
        end

        # Tolerant HTML parsing through libxml2's HTML mode: implied
        # html/head/body structure, void elements, lowercased names,
        # the HTML named-entity table. Recovery is inherent —
        # malformed input never raises.
        def parse_html(html, _options = {}, _context = nil)
          html_string = html.is_a?(IO) || html.is_a?(StringIO) ? html.read : html.to_s
          # #364: preserve-input-only — libxml2's HTML parser
          # synthesizes an HTML 4.0 doctype when the input has none
          # (leptris doesn't); dropping the synthesized node keeps
          # the shared contract doctype-faithful. A doctype before
          # the root (after optional BOM/xml-decl/whitespace) means
          # the source had one.
          had_doctype = html_string.match?(
            /\A(\xEF\xBB\xBF|\s|<\?xml[^>]*\?>)*<!DOCTYPE/i,
          )
          native_doc = ::Nokogiri::HTML(html_string, &:huge)
          if !had_doctype &&
              (dtd = native_doc.children.find { |n| n.is_a?(::Nokogiri::XML::DTD) })
            dtd.unlink
          end
          Wrappers::Document.new(native_doc, _context || Context.new(:nokogiri))
        end

        # HTML method pass-through: the engine's own bytes (libxml2
        # HTML serializer; the HTML5/gumbo serializer ignores indent
        # kwargs — pass-through parity with direct Nokogiri calls,
        # which is the byte contract of this adapter's to_html).
        def serialize_html(node, options = {})
          kwargs = {}
          kwargs[:indent] = options[:indent] if options[:indent]
          kwargs[:indent_text] = options[:indent_text] if options[:indent_text]
          kwargs[:encoding] = options[:encoding] if options[:encoding]
          node.to_html(**kwargs)
        end

        # Nokogiri's AS_XHTML save flag is the byte reference for the
        # XHTML shape (issue #390): FORMAT layout, self-closed voids,
        # no declaration.
        def serialize_xhtml(node, options = {})
          save_with = ::Nokogiri::XML::Node::SaveOptions::FORMAT |
            ::Nokogiri::XML::Node::SaveOptions::AS_XHTML |
            ::Nokogiri::XML::Node::SaveOptions::NO_DECLARATION
          io = StringIO.new
          kwargs = { save_with: save_with }
          kwargs[:indent] = options[:indent] if options[:indent]
          kwargs[:indent_text] = options[:indent_text] if options[:indent_text]
          kwargs[:encoding] = options[:encoding] if options[:encoding]
          node.write_to(io, **kwargs)
          io.string
        end

        # WHATWG fragment parse through Nokogiri::HTML5.fragment
        # (issue #353) — the same tree construction the leptris
        # lane composes over its WHATWG engine.
        def parse_html_fragment(html, context_tag = :body, _context = nil)
          unless context_tag == :body
            raise Moxml::AdapterError.new(
              "nokogiri fragment contexts beyond :body are not supported " \
              "(got #{context_tag.inspect})",
              adapter: name, operation: "parse_html_fragment",
            )
          end
          ::Nokogiri::HTML5.fragment(html)
        end

        def fragment_children(native_fragment)
          native_fragment.children.to_a
        end

        def serialize_fragment(native_fragment)
          native_fragment.children.map(&:to_html).join
        end

        def xsd_compile(schema_source)
          ::Nokogiri::XML::Schema.new(schema_source.to_s)
        end

        def xsd_handle_match?(handle)
          handle.is_a?(::Nokogiri::XML::Schema)
        end

        def xsd_compile_file(path)
          path = path.to_s
          # libxml2 resolves schemaLocation hrefs against the
          # process CWD (the reader form carries no base) — chdir
          # to the file's directory so relative hrefs resolve like
          # leptris's engine-side base_dir.
          dir = File.dirname(File.expand_path(path))
          Dir.chdir(dir) { ::Nokogiri::XML::Schema(File.read(path)) }
        end

        # Compile failures RAISE from Schema.new; a constructed
        # handle carries any pooled errors here (empty = none).
        # Nokogiri/libxml2's schema object does not expose a
        # declaration census — the base's nil default documents
        # the capability gap rather than guessing.
        def xsd_declarations(_xsd_handle)
          nil
        end

        def xsd_compile_error(xsd_handle)
          msgs = xsd_handle.errors.map(&:to_s)
          msgs.empty? ? nil : msgs.join("; ")
        end

        def xsd_validate(xsd_handle, native_document)
          xsd_handle.validate(native_document).map do |entry|
            line = entry.line
            line = line.to_i if line.is_a?(String)
            Moxml::XSD::ValidationError.new(
              message: strip_libxml2_position(entry.message),
              line: line&.positive? ? line : nil,
              column: nil,
            )
          end
        end

        # libxml2's nokogiri face prefixes "L:C: SEVERITY: " onto
        # the message; the position rides the structured fields.
        def strip_libxml2_position(message)
          msg = message.to_s
          if (m = msg.match(/\A\d+:\d+: (?:ERROR|WARNING|FATAL): (.*)\z/m))
            m[1]
          else
            msg
          end
        end

        # Nokogiri parses with `config.recover` unless strict, so
        # recoverable syntax errors land on `doc.errors` instead of
        # raising (issue #147).
        def parse_errors(native_doc)
          native_doc.errors.map(&:message)
        end

        # SAX parsing implementation for Nokogiri
        #
        # @param xml [String, IO] XML to parse
        # @param handler [Moxml::SAX::Handler] Moxml SAX handler
        # @return [void]
        def sax_parse(xml, handler)
          # Create bridge that translates Nokogiri SAX to Moxml SAX
          bridge = NokogiriSAXBridge.new(handler)

          # Create Nokogiri SAX parser
          parser = ::Nokogiri::XML::SAX::Parser.new(bridge)

          # Parse
          if xml.is_a?(IO) || xml.is_a?(StringIO)
            parser.parse(xml)
          else
            parser.parse(xml.to_s)
          end
        rescue ::Nokogiri::XML::SyntaxError => e
          error = Moxml::ParseError.new(e.message, line: e.line,
                                                   column: e.column)
          handler.on_error(error)
        end

        def create_document(_native_doc = nil)
          ::Nokogiri::XML::Document.new
        end

        def create_fragment
          # document fragments are weird and should be used with caution:
          # https://github.com/sparklemotion/nokogiri/issues/572
          ::Nokogiri::XML::DocumentFragment.new(
            ::Nokogiri::XML::Document.new,
          )
        end

        def create_native_element(name, owner_doc = nil)
          ::Nokogiri::XML::Element.new(name, owner_doc || create_document)
        end

        def create_native_text(content, owner_doc = nil)
          ::Nokogiri::XML::Text.new(content, owner_doc || create_document)
        end

        def create_native_cdata(content, owner_doc = nil)
          ::Nokogiri::XML::CDATA.new(owner_doc || create_document, content)
        end

        def create_native_comment(content, owner_doc = nil)
          ::Nokogiri::XML::Comment.new(owner_doc || create_document, content)
        end

        def create_native_doctype(name, external_id, system_id)
          create_document.create_internal_subset(
            name, external_id, system_id
          )
        end

        def create_native_processing_instruction(target, content)
          ::Nokogiri::XML::ProcessingInstruction.new(
            ::Nokogiri::XML::Document.new, target, content
          )
        end

        def create_native_declaration(version, encoding, standalone)
          ::Nokogiri::XML::ProcessingInstruction.new(
            create_document,
            "xml",
            build_declaration_attrs(version, encoding, standalone),
          )
        end

        def create_native_entity_reference(name, _owner_doc = nil)
          ::Nokogiri::XML::EntityReference.new(create_document, name)
        end

        def entity_reference_name(node)
          node.name
        end

        def declaration_attribute(declaration, attr_name)
          return nil unless declaration.content

          match = declaration.content.match(/#{attr_name}="([^"]*)"/)
          match && match[1]
        end

        def set_declaration_attribute(declaration, attr_name, value)
          attrs = current_declaration_attributes(declaration)
          if value.nil?
            attrs.delete(attr_name)
          else
            attrs[attr_name] = value
          end

          declaration.native_content =
            attrs.map { |k, v| %(#{k}="#{v}") }.join(" ")
        end

        def set_namespace(element, ns)
          # Strip any existing name prefix before binding: create_element
          # with a qname ("p:c") leaves name="p:c", and Nokogiri's
          # bare namespace= then serializes p: + p:c → p:p:c (issue
          # #208). Local-name-only + namespace= is the correct shape;
          # consumers that pass the qname get the same result.
          if ns && element.respond_to?(:name=) && element.name.to_s.include?(":")
            element.name = element.name.split(":", 2)[-1]
          end
          element.namespace = ns
          element
        end

        def namespace(element)
          element.namespace
        end

        def processing_instruction_target(node)
          node.name
        end

        def create_native_namespace(element, prefix, uri)
          element.add_namespace_definition(prefix, uri)
        end

        # libxml2 exposes no declaration removal through Nokogiri (no
        # public face on Node or Namespace) — a named error, where the
        # raw attribute removal used to answer nil and leave the
        # declaration in place (#653).
        def remove_namespace_definition(_element, prefix)
          raise Moxml::NotImplementedError.new(
            "removing the declaration of #{prefix ? "prefix #{prefix.inspect}" : 'the default namespace'} " \
            "is not supported by the nokogiri adapter",
            feature: "remove_namespace_definition",
            adapter: name,
          )
        end

        def node_type(node)
          case node
          when ::Nokogiri::XML::Element then :element
          when ::Nokogiri::XML::CDATA then :cdata
          when ::Nokogiri::XML::Text then :text
          when ::Nokogiri::XML::Comment then :comment
          when ::Nokogiri::XML::Attr then :attribute
          when ::Nokogiri::XML::Namespace then :namespace
          when ::Nokogiri::XML::ProcessingInstruction then :processing_instruction
          when ::Nokogiri::XML::Document, ::Nokogiri::XML::DocumentFragment then :document
          when ::Nokogiri::XML::DTD then :doctype
          when ::Nokogiri::XML::EntityReference then :entity_reference
          else :unknown
          end
        end

        def node_name(node)
          node.name
        end

        def set_node_name(node, name)
          node.name = name
        end

        def children(node, **_entity_bearing)
          node.children
        end

        def element_children(node)
          node.element_children
        end

        def adjacent_to_entity_reference?(node)
          node.previous_sibling.is_a?(::Nokogiri::XML::EntityReference) ||
            node.next_sibling.is_a?(::Nokogiri::XML::EntityReference)
        end

        def replace_children(node, new_children)
          node.children.unlink
          new_children.each { |child| add_child(node, child) }
        end

        def parent(node)
          node.parent
        end

        def next_sibling(node)
          node.next_sibling
        end

        def previous_sibling(node)
          node.previous_sibling
        end

        def document(node)
          node.document
        end

        def root(document)
          document.is_a?(::Nokogiri::XML::Document) ? document.root : document.children.first
        end

        def line_number(node)
          node.line
        end

        def attribute_element(attr)
          attr.parent
        end

        def set_attribute(element, name, value)
          element[name.to_s] = value.to_s
        end

        # Cross-adapter parity for Document#parse_diagnostics
        # (#271): Nokogiri's doc.errors already carries recover-
        # mode entries; mapped into the same { kind:, message: }
        # shape. Kind is :error — Nokogiri does not classify.
        def parse_diagnostics(native_doc)
          return [] unless native_doc.respond_to?(:errors)

          native_doc.errors.map do |e|
            { kind: :error, message: e.message.to_s }
          end
        end

        def attributes(element)
          # attribute_nodes, not attributes.values: the attributes Hash
          # is keyed by local name, so xmi:type and type collide and
          # one is silently dropped (issue #94).
          element.attribute_nodes
        end

        def get_attribute(element, name)
          name_s = name.to_s
          if name_s.include?(":")
            prefix, local = name_s.split(":", 2)
            href = element.namespace_definitions
              .find { |ns| ns.prefix == prefix }&.href
            element.attribute_with_ns(local, href)
          else
            element.attribute_with_ns(name_s, nil) ||
              element.attributes[name_s]
          end
        end

        def get_attribute_value(element, name)
          # get the attribute value by its name including a namespace
          element[name.to_s]
        end

        def remove_attribute(element, name)
          element.remove_attribute(name.to_s)
        end

        def add_child(element, child)
          if element.is_a?(::Nokogiri::XML::Document) &&
              child.is_a?(::Nokogiri::XML::ProcessingInstruction) &&
              child.name == "xml"
            version = declaration_attribute(child, "version") || "1.0"
            encoding = declaration_attribute(child, "encoding")
            standalone = declaration_attribute(child, "standalone")

            attachments.set(element, :xml_decl, {
              version: version,
              encoding: encoding,
              standalone: standalone,
            }.compact)
            return
          end

          if node_type(child) == :doctype
            element.create_internal_subset(
              child.name, child.external_id, child.system_id
            )
          else
            element.add_child(child)
          end
        end

        def add_previous_sibling(node, sibling)
          node.add_previous_sibling(sibling)
        end

        def add_next_sibling(node, sibling)
          node.add_next_sibling(sibling)
        end

        def remove(node)
          # Special handling for declarations on Nokogiri documents
          if node.is_a?(::Nokogiri::XML::ProcessingInstruction) &&
              node.name == "xml" &&
              node.parent.is_a?(::Nokogiri::XML::Document)
            # Clear document's xml_decl when removing declaration
            attachments.set(node.parent, :xml_decl, nil)
          end

          node.remove
        end

        def replace(node, new_node)
          node.replace(new_node)
        end

        def text_content(node)
          node.text.to_s
        end

        def inner_text(node)
          text_children = node.children.reject do |c|
            c.element? || c.comment?
          end
          text_children.map(&:content).join
        end

        def set_text_content(node, content)
          node.native_content = content
        end

        def cdata_content(node)
          node.content
        end

        def set_cdata_content(node, content)
          node.content = content
        end

        def comment_content(node)
          node.content
        end

        def set_comment_content(node, content)
          node.native_content = content
        end

        def processing_instruction_content(node)
          node.content
        end

        def set_processing_instruction_content(node, content)
          node.native_content = content
        end

        def namespace_prefix(namespace)
          namespace.prefix
        end

        def namespace_uri(namespace)
          namespace.href
        end

        def namespace_definitions(node)
          node.namespace_definitions
        end

        # libxml2 binds a node attached under a default declaration but
        # never revisits the nodes that were already there (#655).
        def namespace_resolves_runtime_declarations?
          false
        end

        # Give those nodes the binding at declaration time, on the
        # native tree: the wrapper reads and the native XPath then
        # agree with the serialized form.
        def rebind_default_subtree(element, namespace)
          bind_default_below(element, namespace)
        end

        def in_scope_namespaces(element)
          element.namespace_scopes
        end

        # Doctype accessor methods
        def doctype_name(native)
          native.name
        end

        def doctype_external_id(native)
          native.external_id
        end

        def doctype_system_id(native)
          native.system_id
        end

        # rubocop:disable Lint/UnusedMethodArgument -- the protocol passes the
        # priming triple; engines without a bulk mint ignore it
        def xpath(node, expression, namespaces = nil, context: nil)
          # rubocop:enable Lint/UnusedMethodArgument
          if empty_default_namespace_binding?(namespaces) ||
              Moxml::XPath.namespace_axis_expression?(expression)
            return Moxml::XPath.evaluate_natives(node, expression,
                                                 namespaces,
                                                 adapter: :nokogiri)
          end

          # An explicit bindings hash — even EMPTY — makes nokogiri
          # register a prefix context, which disables libxml2's
          # literal xmlns: default-namespace handling. Only pass the
          # hash when the caller actually bound something.
          result = namespaces.nil? || namespaces.empty? ? node.xpath(expression) : node.xpath(expression, namespaces)
          # Adapter contract: Array<native> | LazyNodeSet | scalar
          # (count(), string-length(), boolean functions return
          # scalars). The native node-set passes through lazily —
          # to_a would materialize every result wrapper up front.
          result.is_a?(Enumerable) ? result.extend(Moxml::LazyNodeSet) : result
        rescue ::Nokogiri::XML::XPath::SyntaxError => e
          raise Moxml::XPathError.new(
            e.message,
            expression: expression,
            adapter: "Nokogiri",
            node: node,
          )
        end

        def at_xpath(node, expression, namespaces = nil)
          node.at_xpath(expression, namespaces)
        rescue ::Nokogiri::XML::XPath::SyntaxError => e
          raise Moxml::XPathError.new(
            e.message,
            expression: expression,
            adapter: "Nokogiri",
            node: node,
          )
        end

        def serialize(node, options = {})
          save_options = ::Nokogiri::XML::Node::SaveOptions::AS_XML

          # Don't force expand empty elements if they're really empty
          if options[:expand_empty]
            save_options |= ::Nokogiri::XML::Node::SaveOptions::NO_EMPTY_TAGS
          end
          if options[:indent].to_i.positive?
            save_options |= ::Nokogiri::XML::Node::SaveOptions::FORMAT
          end

          custom_decl = nil
          if options[:no_declaration]
            save_options |= ::Nokogiri::XML::Node::SaveOptions::NO_DECLARATION
          elsif attachments.key?(node, :xml_decl) && (xml_decl = attachments.get(node, :xml_decl))
            save_options |= ::Nokogiri::XML::Node::SaveOptions::NO_DECLARATION
            attrs = ["version=\"#{xml_decl[:version]}\""]
            attrs << "encoding=\"#{xml_decl[:encoding]}\"" if xml_decl[:encoding]
            attrs << "standalone=\"#{xml_decl[:standalone]}\"" if xml_decl[:standalone]
            custom_decl = "<?xml #{attrs.join(' ')}?>"
          end

          serialize_kwargs = {
            indent: options[:indent],
            encoding: options[:encoding],
            save_with: save_options,
          }
          serialize_kwargs[:indent_text] = options[:indent_text] if options[:indent_text]
          result = node.to_xml(**serialize_kwargs)

          if custom_decl
            result = "#{custom_decl}\n#{result}"
          end

          result
        end

        def has_declaration?(native_doc, wrapper)
          if attachments.key?(native_doc, :xml_decl)
            !attachments.get(native_doc, :xml_decl).nil?
          else
            wrapper.has_xml_declaration
          end
        end

        def remove_declaration(native_doc)
          attachments.set(native_doc, :xml_decl, nil)
        end

        # Plan row stream (Moxml::Plan contract): pre-order element
        # rows |name, attrs_pairs, first-text, depth| straight off
        # the libxml2-backed nodes — no wrapper minting.
        def plan_rows(native)
          root = native.is_a?(::Nokogiri::XML::Document) ? native.root : native
          return nil unless root

          walk = lambda do |el, depth|
            attrs = []
            el.attribute_nodes.each { |a| attrs << a.name << a.value }
            first_text = nil
            el.children.each { |c| first_text ||= c.content if c.text? }
            yield(el.name, attrs, first_text, depth)
            el.element_children.each { |c| walk.call(c, depth + 1) }
          end
          walk.call(root, 0)
          true
        end

        private

        # Only unprefixed, still-unbound elements, and only where no
        # descendant of the declaring element carries a default
        # declaration of its own (an empty one undeclares): such an
        # element governs itself and its subtree (#655).
        def bind_default_below(element, namespace)
          element.children.each do |child|
            next unless child.element?
            next if child.namespace_definitions.any? { |definition| definition.prefix.nil? }

            if child.namespace.nil? && !child.name.include?(":")
              child.namespace = namespace
            end
            bind_default_below(child, namespace)
          end
        end

        def build_declaration_attrs(version, encoding, standalone)
          attrs = { "version" => version }
          attrs["encoding"] = encoding if encoding
          attrs["standalone"] = standalone if standalone
          attrs.map { |k, v| %(#{k}="#{v}") }.join(" ")
        end

        def current_declaration_attributes(declaration)
          ::Moxml::Declaration::ALLOWED_ATTRIBUTES.inject({}) do |hsh, attr_name|
            value = declaration_attribute(declaration, attr_name)
            next hsh if value.nil?

            hsh.merge(attr_name => value)
          end
        end

        # Plan row stream (Moxml::Plan contract): pre-order element
        # rows |name, attrs_pairs, first-text, depth| straight off
        # the libxml2-backed nodes — no wrapper minting.
      end

      # Bridge between Nokogiri SAX and Moxml SAX
      #
      # Translates Nokogiri::XML::SAX::Document events to Moxml::SAX::Handler events
      #
      # @private
      class NokogiriSAXBridge < ::Nokogiri::XML::SAX::Document
        include Moxml::SAX::NamespaceSplitter

        def initialize(handler)
          super()
          @handler = handler
        end

        # Map Nokogiri events to Moxml events

        def start_document
          @handler.on_start_document
        end

        def end_document
          @handler.on_end_document
        end

        # libxml hands over namespace declaration URIs already decoded,
        # while attribute values still carry their entity references;
        # decoding the URIs again corrupts "&amp;#38;" into "&".
        def start_element_namespace(name, attrs = [], prefix = nil, _uri = nil,
                                    namespaces = [])
          attr_hash = {}
          attrs.each do |attr|
            key = attr.prefix ? "#{attr.prefix}:#{attr.localname}" : attr.localname
            attr_hash[key] = Moxml::Adapter::Base.decode_entities(attr.value)
          end
          ns_hash = namespaces.empty? ? EMPTY_NAMESPACES : namespaces.to_h
          qualified = prefix ? "#{prefix}:#{name}" : name
          @handler.on_start_element(qualified, attr_hash, ns_hash)
        end

        def end_element(name)
          @handler.on_end_element(name)
        end

        def characters(string)
          @handler.on_characters(string)
        end

        def cdata_block(string)
          @handler.on_cdata(string)
        end

        def comment(string)
          @handler.on_comment(string)
        end

        def processing_instruction(target, data)
          @handler.on_processing_instruction(target, data || "")
        end

        def error(string)
          @handler.on_error(Moxml::ParseError.new(string))
        end

        def warning(string)
          @handler.on_warning(string)
        end
      end
    end
  end
end
