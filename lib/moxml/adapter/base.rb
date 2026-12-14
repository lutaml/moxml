# frozen_string_literal: true

module Moxml
  module Adapter
    class Base
      # include XmlUtils

      # Whether this adapter ships an XSLT engine (nokogiri/libxslt
      # and leptris do). Class-body level so the capability probe is
      # a plain constant read from outside.
      XSLT_SUPPORTED = false

      class << self
        include XmlUtils

        # Binding-level markup-accumulating builder face
        # (leptris 1.9.313, #374 lever 2): nil = the adapter has no
        # face and the Builder takes the per-node tree path.
        def builder_face(_native_document)
          nil
        end

        # A built subtree carried entity references as marker text —
        # arm the document's marker restoration (the entity
        # preservation contract).
        def mark_entity_markers(_native_document); end

        def preprocess_entities(xml)
          Entity.preprocess_entities(xml)
        end

        # The document-parse-entry variant (#604): adds the
        # declared-encoding rewrite on top of the general path.
        def preprocess_for_parse(xml)
          Entity.preprocess_for_parse(xml)
        end

        def decode_entities(text)
          Entity.decode_entities(text)
        end

        def restore_entities(text)
          Entity.restore_entities(text)
        end

        def set_root(_doc, _element)
          raise Moxml::NotImplementedError.new(
            "set_root not implemented",
            feature: "set_root",
            adapter: name,
          )
        end

        # Engines that carry the document URI natively update it here
        # (leptris: the engine's document-URI property, which
        # base-uri() and document-uri() evaluate against). The
        # facade's Document#base_uri is the answer on every adapter;
        # engines without the property keep the default no-op.
        def set_document_base_uri(_native_document, _uri); end

        # Uniform fragment parsing: returns the fragment's top-level
        # nodes as native objects. Engines without a fragment node
        # type (everything but Nokogiri) get the wrapper-parse
        # shape — the same trick Element#append_xml and #inner_xml=
        # use — with a synthetic root whose children are the
        # fragment's top-level nodes.
        def root(_document)
          raise Moxml::NotImplementedError.new(
            "root not implemented", feature: "root", adapter: name
          )
        end

        def parse_fragment(xml, _context = nil)
          doc = parse("<m>#{xml}</m>")
          # doc.root is a wrapper (adapter root overrides answer
          # patched/unpatched natives indifferently); children() and
          # every adapter below expect natives.
          root_node = doc.root
          root_node ? children(root_node.native) : []
        end

        # Streaming incremental parse (leptris engine): yields each
        # completed element while the parse runs, releasing prior
        # subtrees — memory bounded by the largest subtree, not the
        # document. Adapters without an engine iterator raise.
        def iterparse(_xml, _mode = :top_level, _context = nil)
          raise Moxml::AdapterError.new(
            "Streaming iteration is not supported by the #{name.split('::').last} adapter",
            adapter: name, operation: "iterparse",
          )
        end

        def iterparse_file(_path, _mode = :top_level, _context = nil)
          raise Moxml::AdapterError.new(
            "Streaming file iteration is not supported by the #{name.split('::').last} adapter",
            adapter: name, operation: "iterparse_file",
          )
        end

        # HTML serialization through the engine's HTML method
        # (issue #354): void elements slash-less, raw text verbatim,
        # no declaration. indent:/indent_text: thread the
        # pretty-print knobs where the adapter's engine carries
        # them. Adapters without an HTML serializer raise.
        # XHTML-shaped serialization (issue #390): void elements
        # self-closed, non-void paired, indent knobs composing.
        # Adapters with an HTML engine answer this; the default
        # raises so consumers get a named error, not mangled bytes.
        def serialize_xhtml(_node, _options = {})
          raise Moxml::NotImplementedError,
                "XHTML serialization requires an adapter with an HTML engine"
        end

        def serialize_html(_node, _options = {})
          raise Moxml::AdapterError.new(
            "HTML serialization is not supported by the #{name.split('::').last} adapter",
            adapter: name, operation: "serialize_html",
          )
        end

        # Tolerant HTML4/5 parsing into the standard DOM (engine
        # issue leptris/leptris#659): implied end tags, void elements,
        # case-insensitive lowercased names, the HTML named-entity
        # table. Adapters whose engine has an HTML mode override this.
        def parse_html(_html, _options = {}, _context = nil)
          raise Moxml::AdapterError.new(
            "HTML parsing is not supported by the #{name.split('::').last} adapter",
            adapter: name, operation: "parse_html",
          )
        end

        def parse(_xml, _options = {}, _context = nil)
          raise Moxml::NotImplementedError.new(
            "parse not implemented",
            feature: "parse",
            adapter: name,
          )
        end

        # WHATWG fragment parsing with a context element (issue
        # #353, the parse_html_fragment contract): body context by
        # default; table contexts (td/th/tr/tbody/thead/tfoot/
        # caption/colgroup/table) where the adapter's engine
        # carries them. Returns the adapter's native fragment for
        # HtmlFragment to wrap.
        def parse_html_fragment(_html, _context_tag = :body, _context = nil)
          raise Moxml::AdapterError.new(
            "HTML fragment parsing is not supported by the #{name.split('::').last} adapter",
            adapter: name, operation: "parse_html_fragment",
          )
        end

        # The native fragment's top-level children (native nodes).
        def fragment_children(_native_fragment)
          raise Moxml::NotImplementedError.new(
            "fragment_children not implemented",
            feature: "fragment_children", adapter: name,
          )
        end

        # The native fragment serialized as its children joined.
        def serialize_fragment(_native_fragment)
          raise Moxml::NotImplementedError.new(
            "serialize_fragment not implemented",
            feature: "serialize_fragment", adapter: name,
          )
        end

        # Parse XML using SAX (event-driven) parsing
        #
        # SAX parsing provides a memory-efficient way to process XML
        # by triggering events as the document is parsed, rather than
        # building a complete DOM tree.
        #
        # @param xml [String, IO] XML string or IO object to parse
        # @param handler [Moxml::SAX::Handler] Handler object receiving events
        # @return [void]
        # @raise [Moxml::NotImplementedError] if adapter doesn't support SAX
        def sax_parse(_xml, _handler)
          raise Moxml::NotImplementedError.new(
            "sax_parse not implemented",
            feature: "sax_parse",
            adapter: name,
          )
        end

        # Check if this adapter supports SAX parsing
        #
        # @return [Boolean] true if SAX parsing is supported
        def sax_supported?
          method(:sax_parse).owner != Moxml::Adapter::Base.singleton_class
        end

        # Whether the SAX engine reports an event family as distinct
        # events. Engines that cannot must raise the named error when
        # the handler subscribes (model, SAX: the callback stream is
        # authoritative; absence is loud, never a silent fold).
        #
        # @param family [Symbol] :cdata, :comment, or
        #   :processing_instruction
        # @return [Boolean]
        def sax_event_family_supported?(_family)
          true
        end

        def create_document(_native_doc = nil)
          raise Moxml::NotImplementedError.new(
            "create_document not implemented",
            feature: "create_document",
            adapter: name,
          )
        end

        # Whether this adapter's #children accepts the
        # entity_bearing: keyword (the built-ins do; downstream
        # overrides may keep the pre-0.5.36 one-argument signature —
        # issue #218). Reflected once per adapter class.
        def children_accepts_entity_flag?
          return @children_accepts_entity_flag unless @children_accepts_entity_flag.nil?

          # Opal records parameter data only when compiling with arity
          # checking, which is off by default (opal-rspec turns it on, so
          # the Opal spec run never sees this). Without it
          # Method#parameters returns a bare JS undefined, which answers no
          # method call (not even nil?), so it is matched with `case`,
          # whose Module#=== tolerates it. Without the data the keyword is
          # assumed: every built-in adapter's #children accepts it.
          @children_accepts_entity_flag =
            children_params_flag(method(:children).parameters)
        end

        # The decision over a parameters VALUE, so the Opal shape (a
        # bare JS undefined, matched by `case`) is spec-able with real
        # values. Without parameter data the keyword is assumed: every
        # built-in adapter's #children accepts it.
        KEYWORD_PARAM_KINDS = %i[key keyrest keyreq].freeze

        def children_params_flag(params)
          case params
          when Array
            params.any? { |kind, _| KEYWORD_PARAM_KINDS.include?(kind) }
          else true
          end
        end

        # Protocol-level native equality; engines with more than one
        # wrapper class over one C node override (leptris native
        # read layer). Shared adapter examples compare through this.
        # Extend-in-place capability (#230): an adapter whose native
        # objects can carry the contract modules directly returns the
        # extended native here (its @native is itself); the default
        # mints a wrapper shell.
        def wrap_native(_node, _type, _context)
          nil
        end

        # Canonical node identity: adapters carrying more than one
        # Ruby representation over one C node answer the representation
        # the tree walk mints, so every wrap path resolves one wrapper
        # per logical node (moxml#311). Default: the node is canonical.
        def canonical_native(node)
          node
        end

        # Cross-document root adoption: adapters whose engine deep-copies
        # a foreign root into the target document natively answer the
        # installed native here (leptris >= 1.9.292, engine #1495);
        # nil keeps the Ruby splice.
        def adopt_root(_doc, _element)
          nil
        end

        # Element-only children: adapters whose engine carries the
        # face override (leptris C filter, nokogiri native); the
        # default type-filters the native child list so non-element
        # wrappers never mint on element-only traversals.
        def element_children(node)
          children(node).select { |child| node_type(child) == :element }
        end

        # Whether #element_children answers contract-carrying rows that
        # NodeSet can iterate prewrapped (the C-mint lanes). Default
        # false: rows are raw natives and the wrapped-buffer path wraps.
        def element_children_prewrapped?
          false
        end

        # Prefixed-attribute value fast path: adapters whose engine
        # resolves expanded-name (uri, local) lookups natively answer
        # the value here; others fall back to the resolver's
        # attribute-list match. Capability probe, not a class
        # identity check — Moxml::Adapter::Leptris is only defined
        # once that adapter loads (issue #242).
        def expanded_attr_reads?
          false
        end

        def expanded_attr_value(_element, _uri, _local)
          nil
        end

        # Engine-side inclusive C14N delegation: adapters whose
        # engine canonicalizes byte-identically to the Ruby reference
        # answer the String here; others (and unsupported shapes)
        # return nil and the Ruby reference runs. Capability probe —
        # same reasoning as expanded_attr_reads? (issue #242).
        def native_inclusive10(_native)
          nil
        end

        # Source position {line, col_start, col_end} for a node where
        # the engine exposes it (leptris 1.9.181+ source_position);
        # nil elsewhere and for nodes without a position (created
        # nodes answer zeros upstream — pass those through as-is).
        def source_position(_native)
          nil
        end

        # Subtree walk capability: an adapter with a C-side pre-order
        # traversal (leptris >= 1.9.174.6 visit) walks descendants in
        # one dispatch; nil keeps the recursive children walk. Self
        # is not yielded (each_node semantics).
        def walk_descendants(_native, _context)
          nil
        end

        def same_node?(one, other)
          one == other
        end

        # XSLT transformation. Only engines with an XSLT processor
        # implement the trio below (currently nokogiri/libxslt and
        # leptris; leptris covering XSLT 2.0/3.0 per its engine) and
        # declare XSLT_SUPPORTED = true at class-body level. Base
        # raises so unsupported adapters fail fast at the seam.

        # Compile a stylesheet source string into an engine handle.
        # @raise [Moxml::XsltError] on a malformed stylesheet
        def xslt_compile(_sheet_source)
          raise Moxml::NotImplementedError, XSLT_UNSUPPORTED_MESSAGE
        end

        # XSD validation (moxml XSD contract): engines without a
        # validator raise; leptris gates on >= 1.9.321.0.
        XSD_SUPPORTED = false

        # RELAX NG validation (moxml RelaxNG contract): the same
        # loud-capability rule.
        RELAXNG_SUPPORTED = false

        def relaxng_compile(_schema_source)
          raise Moxml::NotImplementedError,
                "RELAX NG validation requires an adapter with an RNG engine"
        end

        def relaxng_compile_file(_path)
          raise Moxml::NotImplementedError,
                "RELAX NG validation requires an adapter with an RNG engine"
        end

        def relaxng_validate_errors(_handle, _native_document)
          raise Moxml::NotImplementedError,
                "RELAX NG validation requires an adapter with an RNG engine"
        end

        def relaxng_valid?(_handle, _native_document)
          raise Moxml::NotImplementedError,
                "RELAX NG validation requires an adapter with an RNG engine"
        end

        # Issue #384: schema handles are adapter-native objects — a
        # handle compiled through one adapter must not dispatch
        # through another. Adapters with an XSD engine answer their
        # handle type; the default (no engine) matches nothing, so a
        # mismatched wrap raises a clear error at construction
        # instead of a NoMethodError deep in the first validate.
        def xsd_handle_match?(_handle)
          false
        end

        def xsd_compile(_schema_source)
          raise Moxml::NotImplementedError,
                "XSD validation requires an adapter with an XSD engine"
        end

        def xsd_validate(_xsd_handle, _native_document)
          raise Moxml::NotImplementedError,
                "XSD validation requires an adapter with an XSD engine"
        end

        def xsd_compile_file(_path)
          raise Moxml::NotImplementedError,
                "XSD validation requires an adapter with an XSD engine"
        end

        def xsd_compile_set(_paths)
          raise Moxml::NotImplementedError,
                "Schema-set compilation requires an XSD engine with the " \
                "compile_set face"
        end

        def xsd_declarations(_xsd_handle); end

        def xsd_compile_error(_xsd_handle); end

        # Deterministic drop (#362.3): true when the engine-side
        # schema was freed NOW, false when the adapter can only
        # wait for GC (the default — document the capability per
        # adapter). moxml's Schema#release surfaces this. The name
        # is the contract (release), not a predicate.
        def xsd_release(_xsd_handle) # rubocop:disable Naming/PredicateMethod
          false
        end

        def xsd_simple_valid?(_xsd_handle, _type_name, _lexical)
          raise Moxml::NotImplementedError,
                "XSD validation requires an adapter with an XSD engine"
        end

        def xsd_content_valid?(_xsd_handle, _element_name, _children)
          raise Moxml::NotImplementedError,
                "XSD validation requires an adapter with an XSD engine"
        end

        # Apply a compiled stylesheet; returns the engine's result
        # document, or nil when the output method cannot produce one
        # (text). @params is the flat quoted name/value list.
        def xslt_apply_document(_sheet, _document_native, _params)
          raise Moxml::NotImplementedError, XSLT_UNSUPPORTED_MESSAGE
        end

        # Apply a compiled stylesheet and serialize in one call —
        # fragments and text output survive.
        def xslt_apply_string(_sheet, _document_native, _params)
          raise Moxml::NotImplementedError, XSLT_UNSUPPORTED_MESSAGE
        end

        # Plain string: no Moxml::XSLT reference at load time (Opal
        # resolves the autoload differently); keep in sync with
        # Moxml::XSLT::SUPPORTED_ADAPTERS.
        XSLT_UNSUPPORTED_MESSAGE =
          "XSLT requires an engine; supported adapters: nokogiri, leptris"

        # Owner element native for an attribute native, where the
        # engine exposes it (nil elsewhere).
        def attribute_element(_attribute)
          nil
        end

        # Backends without a native subtree digest answer nil —
        # the wrapper contract Node#digest gates on (issue #173).
        def digest(*)
          nil
        end

        def create_element(name, owner_doc: nil)
          validate_element_name(name)
          create_native_element(name, owner_doc)
        end

        def create_text(content, owner_doc: nil)
          create_native_text(normalize_xml_value(content), owner_doc)
        end

        def create_cdata(content, owner_doc: nil)
          create_native_cdata(normalize_xml_value(content), owner_doc)
        end

        def create_comment(content, owner_doc: nil)
          validate_comment_content(content)
          create_native_comment(normalize_xml_value(content), owner_doc)
        end

        def create_doctype(name, external_id, system_id)
          create_native_doctype(name, external_id, system_id)
        end

        def create_processing_instruction(target, content)
          validate_pi_target(target)
          create_native_processing_instruction(target,
                                               normalize_xml_value(content))
        end

        def create_declaration(version = "1.0", encoding = "UTF-8",
                               standalone = nil)
          validate_declaration_version(version)
          validate_declaration_encoding(encoding)
          validate_declaration_standalone(standalone)
          create_native_declaration(version, encoding, standalone)
        end

        def create_namespace(element, prefix, uri,
namespace_validation_mode: :strict)
          if prefix && uri.to_s.empty?
            raise NamespaceError.new(
              "Prefixed namespace declaration cannot have an empty URI",
              prefix: prefix,
              uri: uri,
            )
          end
          if namespace_validation_mode == :strict
            validate_prefix(prefix) if prefix
            validate_uri(uri, mode: :strict)
          else
            validate_uri(uri, mode: :lenient)
          end
          create_native_namespace(element, prefix, uri)
        end

        # Remove the element's own declaration of +prefix+ (nil = the
        # default namespace; the wrapper has checked it is declared).
        # The default is the raw removal of the declaration's spelling:
        # engines that keep declarations among the attributes (rexml,
        # ox) remove them that way. An engine with a declaration face
        # or registry of its own overrides (leptris, oga); one with no
        # removal at all raises Moxml::NotImplementedError (nokogiri,
        # libxml) — never a silent no-op (#653).
        def remove_namespace_definition(element, prefix)
          remove_attribute(element, prefix ? "xmlns:#{prefix}" : "xmlns")
          nil
        end

        def create_entity_reference(name, owner_doc = nil)
          validate_entity_reference_name(name)
          create_native_entity_reference(name, owner_doc)
        end

        # Mutation return contract: protocol methods that may change
        # which native a wrapper tracks (set_attribute_name,
        # set_namespace, set_attribute_value) always return the native
        # the wrapper must keep tracking — the same object when
        # mutated in place, a fresh object when the adapter recreates
        # the node.
        def set_attribute_name(attribute, name)
          attribute.name = name
          attribute
        end

        def set_namespace(_node, _namespace)
          raise Moxml::NotImplementedError.new(
            "set_namespace not implemented",
            feature: "set_namespace",
            adapter: name,
          )
        end

        def set_attribute_value(attribute, value)
          attribute.value = value
          attribute
        end

        # Remove a specific native attribute node from its owning
        # element. Semantics (which attribute a name addresses) live
        # in Moxml::AttributeResolver; this is the raw primitive.
        def remove_attribute_native(attr)
          attr.remove
        end

        def entity_reference_name(node)
          node.name
        end

        def duplicate_node(node)
          node.dup
        end

        def patch_node(node, _parent = nil)
          # monkey-patch the native node if necessary
          node
        end

        # Whether add_next_sibling/add_previous_sibling answer the
        # native actually installed (libxml imports cross-document
        # fragments and answers the copy) — the facade then refreshes
        # the caller's wrapper to it.
        def add_sibling_returns_inserted?
          false
        end

        # Whether element-level to_xml(indent:) is honored. The
        # facade raises a named AdapterError on incapable engines
        # instead of returning unindented output silently (D-09).
        def element_indent_supported?
          false
        end

        # Whether adapter.at_xpath is safe as the primary first-node
        # lane. leptris: its at_xpath falls back to the model's Ruby
        # engine when the native lane answers nothing (an engine index
        # left stale by sibling insertion), so it reflects the live
        # tree where the node-set lane does not.
        def native_at_xpath?
          false
        end

        # libxml2 (nokogiri and libxml-ruby alike) rejects an empty
        # namespace URI in an XPath binding context, but the model's
        # `xmlns:` idiom must be able to address the no-namespace
        # default. Adapters route such expressions through the
        # reference engine.
        def empty_default_namespace_binding?(namespaces)
          return false unless namespaces

          namespaces.any? do |prefix, uri|
            prefix.to_s == "xmlns" && uri.to_s.empty?
          end
        end

        # Whether children() results need per-child patch_node
        # rewriting. Adapters whose natives arrive pre-wrapped (all but
        # ox and libxml) answer false so the wrapper layer can skip
        # the identity map over every child list.
        def patches_children?
          false
        end

        # Whether the mint pre-writes the consumer's contract ivars
        # in C (create_primed_element), letting Document#create_element
        # skip its Ruby prime pass. Base: never.
        def mints_primed?
          false
        end

        # Whether add_child can keep tracking the same native —
        # adapters that may recreate the node on attach (libxml's
        # doc.root=) override to false so the wrapper refresh path
        # stays armed.
        def native_identity_stable?
          false
        end

        # Whether attach_child records the wrapper-side parent link
        # (@parent_node) on the attached node. Adapters whose natives
        # cannot resolve a parent through the adapter layer (raw-text
        # natives, re-mints) need the link for remove/replace to find
        # the tree — leave it on unless the adapter proves otherwise.
        def attach_sets_parent_link?
          true
        end

        # Whether a BARE-name attribute READ addresses only the
        # no-namespace attribute (qualified-name semantics) — the
        # gate for Element#[]'s fast path (bare_attr_value).
        # Differs per engine: rexml's bare read returns a namespaced
        # sibling's value; oga's raw values need resolver-only
        # marker restoration.
        def bare_get_qname_safe?
          false
        end

        # Whether set_attribute with a BARE name behaves as a
        # qualified-name write: replaces only the no-namespace
        # attribute and never touches a namespaced p:<local> sibling.
        # Verified per engine; oga's repeated bare writes diverge, so
        # it stays false there and assign keeps the full resolve.
        def bare_set_qname_safe?
          false
        end

        # Generation of adapter-level state that cached serialize
        # decisions depend on (leptris: the entity-marker document
        # flag). Bumping invalidates wrapper-level memos; adapters
        # whose answers are static keep the constant zero.
        def serialize_generation
          0
        end

        # Whether the subtree at native can contain entity markers.
        # Marker-tracking adapters override this so the post-serialize
        # restore can skip its full-output scans on marker-free
        # documents; the default stays conservative.
        def entity_bearing?(_native, _doc = nil)
          true
        end

        # Serialization of the node's children (Element#inner_xml).
        # Built over the children/serialize contract; adapters with a
        # native inner-serialization face may override.
        def inner_xml(node)
          children(node).map { |child| serialize(child) }.join
        end

        # Whether the engine offers a bulk materialization path for
        # Materializer (issue #132). When true, the adapter gets
        # #materialize_fields(native, buffers, &block) — fill the
        # reused flat buffers and yield the eight record fields per
        # node. Returning nil (e.g. for document shapes the bulk path
        # cannot express) falls back to the generic wrapper walk.
        def bulk_materialize?
          false
        end

        def materialize_fields(_native, _buffers)
          nil
        end

        # Single-crossing construction contract
        # (Moxml::Element#add_element): create + attach under parent
        # + all attributes in one call, returning the new native
        # element. This default has no bulk face — nil sends the
        # caller down the portable create_element + add_child path;
        # adapters with the face override (leptris — #312/#1344).
        def create_element_with_attrs(_parent, _name, _attrs)
          nil
        end

        # Read-only attribute listing as [name, value] pairs
        # (Moxml::Element#attribute_pairs) — document order,
        # duplicates included, no Attribute node wrappers. The
        # walk-hot shape for consumers that only read name/value;
        # mutation and per-attribute namespace resolution stay on
        # #attributes. This default derives from #attributes;
        # adapters with a bulk face override (leptris answers in
        # one C crossing — leptris-ruby#278).
        def attribute_pairs(element)
          attributes(element).map do |attr|
            [attribute_name(attr), attr.value.to_s]
          end
        end

        # Plan row stream (Moxml::Plan) — ADAPTER CONTRACT. Yields
        # |name, attrs_pairs (flat [k, v, ...]), first-text, depth|
        # per element in document order (pre-order); first-text is
        # the element's first text child or nil. Adapters implement
        # this natively off their engine nodes (nokogiri, ox, oga,
        # rexml, libxml, leptris do) — Moxml::Plan executes entirely
        # on these rows with no wrapper materialization. This default
        # returns nil, which makes Moxml::Plan fall back to the
        # generic wrapper walk — correct but slow; last resort only.
        def plan_rows(_native)
          nil
        end

        # The engine capability report (#493): a frozen hash of the
        # runtime-variable faces this adapter serves, plus its engine
        # version — queried once at attach, never version-gate
        # constants. Adapters without a capability story answer nil
        # (documented last resort, plan_rows-style).
        def capabilities
          nil
        end

        # Struct-plan executor (Moxml::StructPlan): +spec+ compiles
        # the consumer's shape as {name => [Struct class, attrs
        # Hash (name => slot Symbol), text slot, children slot]}.
        # Returns the array of top-level minted structs, or nil when
        # the adapter has no C executor (the StructPlan then runs
        # its Moxml::Plan fallback over plan_rows).
        def plan_structs(_native, _spec)
          nil
        end

        # Deterministic native-memory release for adapters backed by
        # C trees (issue #134). GC-managed engines no-op; released
        # documents raise the engine's use-after-free error on
        # further access.
        def free_document(_native)
          nil
        end

        # Parse diagnostics (issue #271): recover-class events the
        # engine recorded during the parse — duplicate-attribute
        # recoveries and siblings — as [{ kind:, message: }] in
        # record order, [] for a clean parse. Reads must happen
        # while the native document is alive (the engine owns the
        # list); adapters without the surface answer []. Distinct
        # from #parse_errors (the strict-parse failure channel):
        # diagnostics describe RECOVERED documents.
        def parse_diagnostics(_native_doc)
          []
        end

        # Recover-mode parse diagnostics (issue #147): the error
        # messages the engine recorded while parsing, [] when the
        # parse was clean. Engines with a native recover channel
        # (Nokogiri's `doc.errors`) or a non-strict path that loses
        # the raised error (leptris) override this.
        def parse_errors(_native_doc)
          []
        end

        # Check if the native document has an XML declaration
        # @param native_doc the native document object
        # @param wrapper [Moxml::Document] the wrapper with has_xml_declaration flag
        # @return [Boolean]
        def has_declaration?(_native_doc, wrapper)
          wrapper.has_xml_declaration
        end

        # Clear the declaration state from the native document.
        # Called when a Declaration node is removed from a document.
        def remove_declaration(_native_doc); end

        # Source line of a native node (1-based), or nil when the
        # underlying backend does not track source positions.
        # Adapters that track lines (Nokogiri, LibXML) override this.
        def line_number(_node)
          nil
        end

        # Local name of a native attribute node. Adapters whose natives
        # carry qualified names override this to expose the local part;
        # the wrapper composes the prefix.
        def attribute_name(attr)
          attr.name
        end

        # The native's own qualified spelling of an attribute name —
        # the attributes surface's bracket lookup matches it (#582
        # bug 2). Default: the native name is already qualified.
        def attribute_qualified_name(attr)
          attr.name.to_s
        end

        # The streaming record face behind Moxml::Reader (#582 gap 4):
        # a table answering count/kind/parent/view/attr_* over the
        # document's pre-order stream. Adapters without a streaming
        # face raise loudly — the Reader never falls back to a
        # materializing parse.
        def reader_records(_source)
          raise Moxml::NotImplementedError.new(
            "#{name.split('::').last} does not provide a streaming " \
            "Reader face",
            adapter: name,
          )
        end

        # Return the actual native node after an add_child operation.
        # Override for adapters where node identity may change (e.g., LibXML doc.root=).
        def actual_native(child_native, _parent_native)
          child_native
        end

        # Whether `Node.wrap` may safely memoize the wrapper for this
        # native across calls. Adapters whose parser hands back the
        # same Ruby object for the same logical node (nokogiri, ox,
        # oga, rexml, leptris) opt in (default true). Adapters that
        # mint a new Ruby object per access (libxml) opt out so the
        # identity map does not accumulate dead entries.
        def wrappers_recyclable?
          true
        end

        # Whether the engine's element→namespace link follows a default
        # declaration added at runtime: libxml2 never re-resolves nodes
        # that existed before the declaration (Nokogiri and libxml
        # answer false), so the wrapper hands them the binding at
        # declaration time (#655).
        def namespace_resolves_runtime_declarations?
          true
        end

        # Give the element's EXISTING unprefixed descendants the binding
        # a node attached under a default declaration gets. Engines
        # whose link already follows the declaration need nothing;
        # libxml2's do not (Nokogiri and libxml override).
        def rebind_default_subtree(_element, _namespace); end

        # Returns all namespaces in scope for this element, including
        # inherited from ancestors. Adapters with native support (Nokogiri)
        # override this. Default walks the ancestor chain.
        def in_scope_namespaces(element)
          namespaces = {}
          node = element

          while node
            break unless node_type(node) == :element

            namespace_definitions(node).each do |ns|
              prefix = namespace_prefix(ns)
              namespaces[prefix] = ns unless namespaces.key?(prefix)
            end
            node = parent(node)
          end

          namespaces.values
        end

        protected

        def create_native_element(_name, _owner_doc = nil)
          raise Moxml::NotImplementedError.new(
            "create_native_element not implemented",
            feature: "create_native_element",
            adapter: name,
          )
        end

        def create_native_text(_content, _owner_doc = nil)
          raise Moxml::NotImplementedError.new(
            "create_native_text not implemented",
            feature: "create_native_text",
            adapter: name,
          )
        end

        def create_native_cdata(_content, _owner_doc = nil)
          raise Moxml::NotImplementedError.new(
            "create_native_cdata not implemented",
            feature: "create_native_cdata",
            adapter: name,
          )
        end

        def create_native_comment(_content, _owner_doc = nil)
          raise Moxml::NotImplementedError.new(
            "create_native_comment not implemented",
            feature: "create_native_comment",
            adapter: name,
          )
        end

        def create_native_doctype(_name, _external_id, _system_id)
          raise Moxml::NotImplementedError.new(
            "create_native_doctype not implemented",
            feature: "create_native_doctype",
            adapter: name,
          )
        end

        def create_native_processing_instruction(_target, _content)
          raise Moxml::NotImplementedError.new(
            "create_native_processing_instruction not implemented",
            feature: "create_native_processing_instruction",
            adapter: name,
          )
        end

        def create_native_declaration(_version, _encoding, _standalone)
          raise Moxml::NotImplementedError.new(
            "create_native_declaration not implemented",
            feature: "create_native_declaration",
            adapter: name,
          )
        end

        def create_native_namespace(_element, _prefix, _uri)
          raise Moxml::NotImplementedError.new(
            "create_native_namespace not implemented",
            feature: "create_native_namespace",
            adapter: name,
          )
        end

        def create_native_entity_reference(_name)
          raise Moxml::NotImplementedError.new(
            "create_native_entity_reference not implemented",
            feature: "create_native_entity_reference",
            adapter: name,
          )
        end
      end
    end
  end
end
