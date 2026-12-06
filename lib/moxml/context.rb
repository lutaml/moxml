# frozen_string_literal: true

module Moxml
  class Context
    # Opal's default runtime excludes ObjectSpace entirely; the weak
    # registry needs WeakMap, so the strong Hash (with its
    # wholesale-clear valve) covers that platform.
    # MRI 3.3's ObjectSpace::WeakMap has a mark-time hazard: a
    # dangling VALUE in the weak table is dereferenced during
    # incremental-GC marking (SIGSEGV in wmap_mark_weak_table_i —
    # lutaml/moxml#303, reproduced with the leptris adapter on the
    # xmi suite; 100% crash rate 1.9.261-1.9.282, clean with these
    # registries strong). Ruby 3.4 rewrote WeakMap and is safe.
    # MRI < 3.4 takes the strong identity-Hash fallback (the Opal
    # shape, with the 65,536 valve in register_wrapper).
    # Ruby >= 4.0 joins the strong fallback (ruby#489 / #487 class):
    # 4.0's GC rework drops the weak wrapper entries mid-hydration —
    # orphaned Leptris documents, freed pools, segfaults in
    # leptris_element_get_document and 'Memory allocation failed' on
    # the adoption walk. The gate reads as a version ALLOWLIST of
    # WeakMap semantics we have validated, not a floor.
    WEAK_WRAPPERS = !defined?(ObjectSpace::WeakMap).nil? &&
      !(RUBY_ENGINE == "ruby" &&
        (Gem::Version.new(RUBY_VERSION) < Gem::Version.new("3.4") ||
         Gem::Version.new(RUBY_VERSION) >= Gem::Version.new("4.0")))
    attr_reader :config

    def initialize(adapter = nil, parent: nil)
      Adapter.warn_deprecated!(adapter) if adapter && !adapter.is_a?(Config)
      # A Config instance is accepted as-is (moxml#523): the probe
      # builds a fully-specified Config so selection is never
      # re-entered through Config.default.
      @config = adapter.is_a?(Config) ? adapter : Config.new(adapter)
      # The context a document-scoped one was derived from (#for_document):
      # its entity registry is answered instead of a fresh build.
      @parent = parent
      # Bumped on any namespace-scope mutation; Element scope caches
      # compare against it so every wrapper sees changes without
      # needing wrapper identity.
      @namespace_scope_generation = 0
      # Native → wrapper identity map: repeated traversals hand back
      # the same wrapper instead of allocating a fresh one per
      # access. Keyed by object identity; re-keyed by
      # Node#refresh_native! when an adapter swaps a native.
      # WeakMap where safe: entries die with their native —
      # parse-and-drop workloads release wrappers, natives, and (via
      # the binding's finalizer) the C subtrees, instead of pinning
      # up to the old 65,536 wholesale-clear valve which also
      # destroyed identity for live wrappers when it fired. On the
      # strong engines each entry pins its native and the native's
      # whole document for this context's lifetime: a long-lived
      # context scopes (#for_document) or releases (#release) — #648.
      @wrappers = WEAK_WRAPPERS ? ObjectSpace::WeakMap.new : {}.compare_by_identity
      # Static per context (the registry flavor never changes).
      @wrappers_strong = !WEAK_WRAPPERS
      # Resolved on first registration — the adapter-resolution
      # chain ran per mint and the decision never changes for a
      # context's adapter (re-configuring an adapter mid-context is
      # unsupported: minted wrappers already carry the old one).
      @register_wrappers = nil
    end

    def wrapper_for(native)
      @wrappers[native]
    end

    def register_wrapper(native, wrapper)
      # Adapter opt-in, resolved once (see initialize): adapters
      # whose natives are recreated per access (libxml mints fresh
      # Ruby objects for the same C node) opt out so the map does
      # not accumulate dead entries; the default is opt-in.
      if @register_wrappers.nil?
        @register_wrappers =
          @config&.adapter&.wrappers_recyclable? != false
      end
      return unless @register_wrappers

      # The strong fallback (Opal) needs the wholesale-clear valve;
      # the WeakMap registry is self-cleaning.
      @wrappers.clear if @wrappers_strong && @wrappers.size >= 65_536
      @wrappers[native] = wrapper
    end

    # WeakMap has no delete — a nil value tombstones the entry (reads
    # as a miss) and dies with the native like any other.
    def unregister_wrapper(native)
      if WEAK_WRAPPERS
        @wrappers[native] = nil
      else
        @wrappers.delete(native)
      end
    end

    # Lets the registry go (#648): the context forgets every wrapper
    # it tracked. On the strong engines each entry pinned its native
    # and, through it, the native's whole document; after a release
    # the tree is collected once no wrapper references it. Wrappers
    # already handed out stay valid — each carries its native and
    # this context — and the context keeps minting as before. What a
    # release gives up is identity: a native wrapped again afterwards
    # may be a distinct wrapper, which the model never ruled out
    # (§Object model, Identity). Release between documents, or once a
    # consumer is done with the trees it bridged through this context.
    def release
      # WeakMap has no clear; a fresh table leaves the old entries to
      # die with their natives as usual.
      @wrappers = WEAK_WRAPPERS ? ObjectSpace::WeakMap.new : @wrappers.clear
      self
    end

    # A context for ONE document (#648): this context's configuration
    # — adapter, entity registry — under a wrapper registry of its
    # own. Hold it with the document it serves and nothing else: the
    # registry, its wrappers and (through the binding's finalizer)
    # the native tree are then collected together when the document
    # is dropped, where a long-lived context would have pinned them
    # for the process on the strong engines. Costs no configuration:
    # the parent's is shared, not rebuilt.
    def for_document
      self.class.new(config, parent: self)
    end

    # Children-memo generation: bumped by every tree mutation so
    # per-wrapper children memos can self-invalidate even when the
    # same logical node is reachable through multiple wrapper
    # representations (native vs binding duality).
    def children_generation
      @children_generation ||= 0
    end

    def bump_children_generation
      # One dispatch, not two: children_generation re-dispatched just
      # to default nil. Shared counter — node wrappers' children memos
      # key on it.
      @children_generation = @children_generation.to_i + 1
    end

    def namespace_scope_generation
      @namespace_scope_generation
    end

    def bump_namespace_scope_generation
      @namespace_scope_generation += 1
    end

    # Namespace scopes only need the per-mutation generation bump
    # while namespaces can exist. A builder-only document (no parse,
    # no xmlns write) never has one, and the bump sat on the attach
    # hot path (deletion experiment: build row 2.128x -> 1.923x).
    # Every namespace introduction route marks the context active
    # first — parse faces and the xmlns attribute-write face — so
    # the sticky flag never misses an introduction.
    def namespace_scopes_active?
      @namespace_scopes_active = false if @namespace_scopes_active.nil?
      @namespace_scopes_active
    end

    def mark_namespaces_active!
      @namespace_scopes_active = true
    end

    def entity_registry
      @entity_registry ||= @parent ? @parent.entity_registry : build_entity_registry
    end

    def create_document(native_doc = nil)
      Wrappers::Document.new(config.adapter.create_document(native_doc), self)
    end

    # Parse XML. `base_uri:` records the document's base URI (model
    # §Parsing): a File input defaults to its path, an explicit
    # `base_uri: nil` means none. Document#base_uri answers it on
    # every adapter; engines that carry the URI evaluate base-uri()
    # and document-uri() against it.
    def parse(xml, options = {})
      xml_string = if xml.is_a?(String)
                     xml
                   else
                     xml.read.tap do
                       xml.rewind if xml.is_a?(IO) || xml.is_a?(StringIO)
                     end
                   end
      # Allocation-free declaration sniff: String#strip would copy the
      # whole buffer just to test its prefix.
      # Invalid byte sequences would raise from the regex before any
      # adapter sees them; the adapters' named parse errors own
      # malformed input (taxonomy differential, malformed class).
      has_declaration = xml_string.valid_encoding? &&
        xml_string.match?(/\A[ \t\r\n\f\v\0]*<\?xml/)

      base_uri = if options.key?(:base_uri)
                   options[:base_uri]
                 elsif xml.is_a?(File)
                   xml.path
                 end

      # Parse with adapter, passing self (context) so adapter can use our config
      parsed_options = default_options.merge(options)
      # libxml2 takes the document URL at parse only (no url= setter):
      # the File-derived URI must ride the options like an explicit one.
      parsed_options[:base_uri] = base_uri if base_uri
      doc = config.adapter.parse(xml_string, parsed_options, self)
      mark_namespaces_active!

      # Set declaration flag on Document wrapper (proper OOP)
      doc.has_xml_declaration = has_declaration if doc.is_a?(Document)
      doc.base_uri = base_uri if base_uri && doc.is_a?(Document)

      doc
    end

    # Tolerant HTML4/5 parsing into the standard DOM: implied end
    # tags, void elements, case-insensitive lowercased names, the
    # HTML named-entity table, synthesized html/head/body. Supported
    # by adapters with an engine HTML mode (leptris >= 1.9.80,
    # nokogiri); others raise Moxml::AdapterError.
    def parse_html(html, options = {})
      config.adapter.parse_html(html, options, self)
    end

    # WHATWG fragment parse (issue #353): the parsed top-level
    # nodes with fragment semantics — the context element's
    # insertion mode governs tree construction (:body default keeps
    # head-swept elements at fragment top level; the table
    # contexts take the in-table rules). Returns an
    # Moxml::HtmlFragment whose #children are the moxml-wrapped
    # top-level nodes.
    #
    # @param html [String, IO] the fragment source
    # @param context_tag [Symbol] :body (default) or a table
    #   context (:td, :th, :tr, :tbody, :thead, :tfoot, :caption,
    #   :colgroup, :table)
    # @return [Moxml::HtmlFragment]
    # @raise [Moxml::AdapterError] on adapters without fragment
    #   support or an unknown context tag
    def parse_html_fragment(html, context_tag: :body)
      html_string = html.is_a?(IO) || html.is_a?(StringIO) ? html.read : html.to_s
      HtmlFragment.new(
        config.adapter.parse_html_fragment(html_string, context_tag, self),
        self,
      )
    end

    # Compile an XSLT stylesheet with this context's adapter
    # (implementation-agnostic; nokogiri/libxslt and leptris ship
    # engines, leptris covering XSLT 2.0/3.0 per its engine). Apply
    # the returned Stylesheet to documents parsed by this context.
    #
    # @param stylesheet [String, Moxml::Document] the stylesheet
    #   source; documents from other adapters serialize through their
    #   own adapter first
    # @return [Moxml::XSLT::Stylesheet]
    # @raise [Moxml::NotImplementedError] on adapters without an engine
    # @raise [Moxml::XsltError] on a malformed stylesheet
    # Compile an XSD schema for validation (moxml XSD contract).
    # Returns a Moxml::XSD::Schema; #validate/#valid? take a node or
    # raw XML string. Adapters without an engine raise
    # Moxml::NotImplementedError; Moxml::XSD.supported?(self)
    # answers without raising.
    #
    # Composing sources — xs:include / xs:redefine / xs:override
    # (moxml#522) — are REFUSED here with actionable guidance: the
    # bare-string face cannot resolve their schemaLocation
    # attributes, so the compile silently misses every included
    # component and validation fails with misleading "not declared"
    # findings. Use #xsd_file (the engine resolves schemaLocation
    # against the file's directory) or #xsd_set (imports resolve
    # across the whole set).
    #
    # @raise [Moxml::NotImplementedError] on adapters without a validator
    # @raise [ArgumentError] on a composing source (#522)
    COMPOSITION_DIRECTIVE = /<(?:[\w.-]+:)?(?:include|redefine|override)[\s>]/

    def xsd(schema_source)
      source = schema_source.to_s
      if source.match?(COMPOSITION_DIRECTIVE)
        raise ArgumentError,
              "the schema composes other documents (include/redefine/" \
              "override); the bare-string face cannot resolve their " \
              "schemaLocation — use Context#xsd_file (per-file include " \
              "resolution) or Context#xsd_set (multi-document compile)"
      end
      handle = config.adapter.xsd_compile(source)
      Moxml::XSD::Schema.new(handle, self, source)
    end

    # Compile an XSD schema from a file path — <xs:include href>
    # resolves relative to the file's directory (the engine
    # resolves it; reading the file into #xsd would lose that).
    # The path is kept on the Schema (moxml#522): #validate resolves
    # the instance's xsi:schemaLocation hints against it and unions
    # the hinted documents into the compiled set.
    def xsd_file(path)
      handle = config.adapter.xsd_compile_file(path.to_s)
      source = File.read(path.to_s)
      Moxml::XSD::Schema.new(handle, self, source, path: path.to_s)
    end

    # Compile a SET of schema documents (paths) into one schema:
    # imports resolve across the whole set, so components declared
    # in importing documents (substitution-group members, derived
    # types) are visible to the head's content models — the
    # single-document faces cannot see them (#483 item 4). The
    # Schema's #version / SchemaRules index read the HEAD document
    # (the first path); engine-set semantics cover the rest. A set
    # is composition-shaped by contract, so the strict re-checks
    # stay off (#510): the index under-reports instead of
    # false-reporting components that live in a member.
    # Adapters without a set-capable engine raise
    # Moxml::NotImplementedError.
    def xsd_set(*paths)
      paths = paths.first if paths.size == 1 && paths.first.is_a?(Array)
      raise ArgumentError, "schema set needs at least one path" if paths.empty?

      handle = config.adapter.xsd_compile_set(paths.map(&:to_s))
      source = File.read(paths.first.to_s)
      Moxml::XSD::Schema.new(handle, self, source, self_contained: false)
    end

    # Compile a RELAX NG schema from source or from a file path (the
    # engine resolves relative includes against the file's directory).
    # Adapters without an RNG engine raise Moxml::NotImplementedError.
    def relaxng(schema_source)
      handle = config.adapter.relaxng_compile(schema_source.to_s)
      Moxml::RelaxNG::Schema.new(handle, self)
    end

    def relaxng_file(path)
      handle = config.adapter.relaxng_compile_file(path.to_s)
      Moxml::RelaxNG::Schema.new(handle, self)
    end

    def xslt(stylesheet)
      source = case stylesheet
               when Moxml::Document then stylesheet.to_xml
               else stylesheet.to_s
               end
      sheet = config.adapter.xslt_compile(source)
      Moxml::XSLT::Stylesheet.new(sheet, self)
    end

    # Streaming incremental parse (leptris): yields each completed
    # element while parsing — :top_level yields the root's children,
    # :full_document every element in completion (post-order) order.
    # Memory stays bounded by the largest subtree, not the document
    # (iterparse_file streams the file C-side). Yielded elements are
    # parentless and valid only inside the block.
    # Parse an XML fragment: returns its top-level nodes as an
    # Array of wrappers, uniformly across adapters (issue #188 —
    # fragment: true was Nokogiri-only). Engines without a fragment
    # node type parse inside a synthetic root; the fragment's nodes
    # are the result either way.
    def parse_fragment(xml)
      adapter = config.adapter
      nodes = adapter.parse_fragment(xml, self)
      mark_namespaces_active!
      nodes.map do |node|
        # Adapters that tie a parent_node lifetime chain (#245)
        # return wrapped nodes — pass them through untouched;
        # re-wrapping would race the weak wrapper map.
        node.is_a?(Moxml::Node) ? node : Moxml::Node.wrap(node, self)
      end
    end

    def iterparse(xml, mode: :top_level, &block)
      mark_namespaces_active!
      config.adapter.iterparse(xml, mode, self, &block)
    end

    def iterparse_file(path, mode: :top_level, &block)
      config.adapter.iterparse_file(path, mode, self, &block)
    end

    # Parse then flatten in one call — see Moxml::Materializer
    # (issue #132). Yields records; returns an Enumerator when no
    # block is given.
    def materialize(xml, options = {}, &block)
      parse(xml, options).materialize(&block)
    end

    # Parse then stream the zero-allocation field form (issue #143) —
    # see Moxml::Materializer.
    def materialize_fields(xml, options = {}, &block)
      raise ArgumentError, "materialize_fields requires a block" unless block

      parse(xml, options).materialize_fields(&block)
    end

    # Parse XML using SAX (event-driven) parsing
    #
    # SAX parsing is memory-efficient and suitable for large XML files.
    # Provide either a handler object or a block with DSL.
    #
    # @param xml [String, IO] XML string or IO object to parse
    # @param handler [Moxml::SAX::Handler, nil] Handler object (optional if block given)
    # @yield [block] DSL block for defining handlers (optional if handler given)
    # @return [void]
    # @raise [ArgumentError] if neither handler nor block is provided
    #
    # @example With handler object
    #   handler = MyHandler.new
    #   context.sax_parse(xml_string, handler)
    #
    # @example With block
    #   context.sax_parse(xml_string) do
    #     start_element { |name, attrs| puts name }
    #     characters { |text| puts text }
    #   end
    #
    def sax_parse(xml, handler = nil, &block)
      # Create block handler if block given
      handler ||= SAX::BlockHandler.new(&block) if block

      # Validate handler
      raise ArgumentError, "Handler or block required" unless handler
      unless handler.is_a?(SAX::Handler)
        raise ArgumentError, "Handler must inherit from Moxml::SAX::Handler"
      end

      # Loud degradation: an engine that cannot report an event family
      # raises the named error when the handler subscribes, rather than
      # answering a silently incomplete stream (model, SAX).
      SAX::Handler::EVENT_METHODS.each_key do |family|
        next unless handler.handles?(family)
        next if config.adapter.sax_event_family_supported?(family)

        raise Moxml::NotImplementedError.new(
          "SAX #{family} events are not supported by the " \
          "#{config.adapter.name.split('::').last} adapter",
          feature: "sax_#{family}",
          adapter: config.adapter.name,
        )
      end

      # Delegate to adapter
      config.adapter.sax_parse(xml, handler)
    end

    # strict: (issue #371) flips unknown method_missing calls to
    # NoMethodError instead of silently creating empty elements —
    # nil defers to config.builder_strict.
    def build(strict: nil, &block)
      Builder.new(self, strict: strict).build(&block)
    end

    # Frozen serialization defaults, memoized per context — Node#to_xml
    # merged these from live config reads on every call (bulk element
    # serialization pays a hash build + 4 chain derefs per element).
    def default_serialize_options
      @default_serialize_options ||= {
        encoding: config.default_encoding,
        indent: config.default_indent,
        line_ending: config.default_line_ending,
        expand_empty: true,
      }.freeze
    end

    # The argless element.to_xml form resolves every option statically
    # (no declaration for non-document nodes, context defaults for the
    # rest) — this prebuilt frozen hash makes that path allocation-free.
    def default_element_serialize_options
      @default_element_serialize_options ||=
        default_serialize_options.merge(no_declaration: true).freeze
    end

    private

    def build_entity_registry
      registry = EntityRegistry.new(
        mode: config.entity_load_mode,
        entity_provider: config.entity_provider,
      )
      config.preload_entity_sets.each do |set_name|
        case set_name
        when :html5 then registry.load_html5
        when :mathml then registry.load_mathml
        when :iso then registry.load_iso
        end
      end
      registry
    end

    def default_options
      {
        encoding: config.default_encoding,
        strict: config.strict_parsing,
        indent: config.default_indent,
        ox_skip: config.ox_skip,
        ox_mode: config.ox_mode,
      }
    end
  end
end
