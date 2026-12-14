# frozen_string_literal: true

module Moxml
  # Instance behavior for Moxml::Element, extracted so the leptris
  # adapter can extend natives with it in place (issue #230); the
  # class remains the consumer-facing contract.
  module ElementBehavior
    def name
      # The adapter read is an FFI call plus (on several adapters) a
      # defensive string copy; names only change through name= and
      # native adoption, both of which clear this.
      @name ||= adapter.node_name(@native)
    end

    def name=(value)
      @name = nil
      adapter.set_node_name(@native, value)
    end

    # Returns the primary identifier for this element (its tag name)
    # @return [String] the element name
    def identifier
      name
    end

    # Returns the expanded name including namespace prefix
    def expanded_name
      if namespace_prefix && !namespace_prefix.empty?
        "#{namespace_prefix}:#{name}"
      else
        name
      end
    end

    # Returns the namespace prefix of this element
    def namespace_prefix
      ns = namespace
      ns&.prefix
    end

    # Returns the namespace URI of this element
    def namespace_uri
      ns = namespace
      ns&.uri
    end

    # Write path shares the resolver's expanded-name semantics (see
    # AttributeResolver.assign): bare names target no-namespace
    # attributes only; prefixed names replace by namespace URI and
    # require a declared prefix. Cache coherence is the resolver's.
    def []=(name, value)
      # Every assign path (native set or value=) ends in
      # invalidate_attribute_cache!, which bumps the generation —
      # a leading bump here was one per write.
      Moxml::AttributeResolver.assign(self, name, normalize_xml_value(value))
    end

    # Unified XML-correct name resolution (see AttributeResolver):
    # bare names match only no-namespace attributes; prefixed names
    # resolve through in-scope declarations to expanded names.
    def [](name)
      key = name.to_s
      # Bare names on qualified-name engines: one adapter call with
      # the adapter's own marker restoration (bare_attr_value). The
      # resolver's expanded-name semantics only pay for prefixed
      # names, where resolution is real work.
      adapter = self.adapter
      # Capability memo: the adapter predicate is a per-read
      # dispatch for a lifetime constant.
      if !key.include?(":") &&
          ((@bare_qname_safe ||= adapter.bare_get_qname_safe?) == true)
        # The entity-restore decision rides the wrapper's generation
        # memo (as Element#text) — the adapter-level probe walks to
        # the document and the attachment store on every read, which
        # dominated the fast path.
        value = adapter.bare_attr_value(@native, key)
        return adapter.restore_entities(value) if value.is_a?(String) && entity_bearing?

        return value
      end

      cache = attribute_read_cache
      unless cache.key?(key)
        cache[key] = if key.include?(":")
                       Moxml::AttributeResolver.resolve_value(self, key)
                     else
                       Moxml::AttributeResolver.resolve(self, key)&.value
                     end
      end
      cache[key]
    end

    def attribute(name)
      Moxml::AttributeResolver.resolve(self, name)
    end

    # Resolution reads the element.s in-scope namespaces, so the
    # cache rides the context.s namespace-scope generation clock —
    # every attribute or namespace mutation anywhere bumps it.
    def attribute_read_cache
      generation = context.namespace_scope_generation
      # @attribute_cache.nil? covers the local invalidation clears —
      # a value or list change without a scope bump (see
      # invalidate_local_attribute_cache!) — so writes never allocate
      # a replacement hash; the next read materializes one lazily.
      if @attribute_cache.nil? || @attribute_cache_generation != generation
        @attribute_cache = {}
        @attribute_cache_generation = generation
      end
      @attribute_cache
    end

    # Returns attribute value by name (used by XPath engine)
    def get(attr_name)
      self[attr_name]
    end

    # Read-only [name, value] pairs in document order, duplicates
    # included — no Attribute node wrappers. The walk-hot shape for
    # consumers that only read name/value (leptris-ruby#278): on
    # leptris >= 1.9.208.1 this answers in one C crossing with zero
    # per-attribute objects. Names may be shared frozen strings —
    # dup before mutating. Mutation and per-attribute namespace
    # resolution stay on #attributes.
    # One C crossing per read re-allocates the row set (moxml#329);
    # memoized on the attribute-value clock — element-side value
    # writes bump it (see invalidate_attribute_value_cache!).
    def attribute_pairs
      generation = attribute_value_generation
      @attribute_pairs = nil if @attribute_pairs_gen != generation
      @attribute_pairs_gen = generation
      @attribute_pairs ||= adapter.attribute_pairs(@native)
    end

    # Create an element with attributes and attach it under this
    # element — ONE construction on adapters with the bulk face
    # (leptris, #312/#1344 consumer face): create + attach + all
    # attributes in a single Ruby->C crossing. Returns the child
    # wrapper. Equivalent to create_element + attribute writes +
    # add_child, minus two crossings and the intermediate churn.
    def add_element(name, attrs = {})
      # TODO.sota/04: one crossing when the binding serves it.
      native_child = adapter.add_element_full(@native, name, attrs)
      if native_child
        attach_built_child(native_child)
        return Moxml::Node.wrap_with(native_child, context, adapter)
      end
      native_child = adapter.create_element_with_attrs(
        @native, name, attrs
      )
      if native_child
        attach_built_child(native_child)
        Moxml::Node.wrap_with(native_child, context, adapter)
      else
        fallback = Moxml::Node.wrap_with(
          adapter.create_element(name), context, adapter
        )
        attrs.each { |k, v| fallback[k] = v.to_s }
        add_child(fallback)
        fallback
      end
    end

    # The construction fast paths bypass add_child, so they owe the
    # same invalidation contract: the ctx children clock retires every
    # wrapper's generation-checked memo (the receiver's own included —
    # the read re-checks the generation before serving).
    def attach_built_child(native_child)
      context.bump_children_generation
      native_child.parent_node = self
      native_child
    end

    def attributes
      # A NodeSet (not a bare Array) so the surface answers Nokogiri's
      # hash-style lookup — `attributes["xmi:idref"]` (#582 bug 2).
      # The RAW adapter output rides the lazy wrap path: Node.wrap
      # mints properly-typed Attribute wrappers per item.
      @attributes ||= NodeSet.new(adapter.attributes(@native), context, self)
    end

    # Nokogiri-compatible: delete(name) removes the attribute
    def delete(name)
      remove_attribute(name)
    end

    # Nokogiri-compatible: element-only children. The adapter seam
    # filters at the engine level where the binding carries the face
    # (leptris bulk element children, nokogiri native), so interleaved
    # text/comment nodes never mint wrappers on hot traversals.
    # Memo rides the children generation (#310's mutation clock). The
    # set is prewrapped on adapters whose element_children face mints
    # contract-carrying rows (leptris C lane) — NodeSet's adoption
    # memo switches those iterations to raw-row passes.
    def elements
      @elements = nil if @elements_gen != context.children_generation
      @elements_gen = context.children_generation
      @elements ||= NodeSet.new(adapter.element_children(@native), context, self,
                                prewrapped: adapter.element_children_prewrapped?)
    end
    alias element_children elements

    # Nokogiri-compatible: children= replaces the entire child list
    def children=(node_or_nodes)
      source_docs = nil
      natives = case node_or_nodes
                when String
                  wrapper = "_moxml_children_#{Process.pid}_#{object_id}"
                  wrapper_doc = context.parse("<#{wrapper}>#{node_or_nodes}</#{wrapper}>")
                  # #355: engines that move/copy across documents by
                  # reference (leptris absorb) leave the attached
                  # nodes pool-owned by the SOURCE document; the
                  # wrapper is otherwise unreferenced and its free
                  # can dangle the attached subtree (windows GC
                  # timing). Retain it for this element's lifetime.
                  source_docs = [wrapper_doc]
                  wrapper_doc.root.children.map(&:native)
                when Moxml::Node
                  retain_children_source(node_or_nodes.document)
                  [node_or_nodes.native]
                when Array, NodeSet
                  node_or_nodes.each { |n| retain_children_source(n.document) }
                  node_or_nodes.map(&:native)
                else
                  raise ArgumentError, "children= accepts String, Node, or Array"
                end
      adapter.replace_children(@native, natives)
      retain_children_source_docs(source_docs) if source_docs
      @text = nil
      context.bump_children_generation
      invalidate_children_cache!
    end

    # #355: keep every distinct source document whose nodes were
    # attached here reachable for as long as this element lives —
    # absorbed/moved pools must not be freed out from under the
    # tree. Accumulates: a pool absorbed by this document stays
    # referenced even after later children= calls replace the
    # nodes that came from it.
    def retain_children_source(source_doc)
      retain_children_source_docs([source_doc])
    end

    def retain_children_source_docs(docs)
      docs = docs.compact.uniq
      docs.delete_if { |d| d.equal?(document) }
      return if docs.empty?

      existing = adapter.attachments.get(@native, :children_source_docs)
      merged = existing ? (existing + docs).uniq : docs
      adapter.attachments.set(@native, :children_source_docs, merged)
    end

    # Removes the attribute named by XML-correct resolution — a
    # qualified name ("p:x"), or a bare name (the no-namespace
    # attribute, falling back to the single namespaced attribute
    # carrying that local name when no bare one exists, #378).
    #
    # @return [Moxml::Attribute, nil] the removed attribute, nil
    #   when nothing matched (nokogiri-compatible)
    def remove_attribute(name)
      Moxml::AttributeResolver.remove(self, name)
    end

    # Append a raw XML fragment's top-level nodes as children.
    #
    # Bulk construction rides the engine's parser instead of
    # per-node create/attach calls — measured 2.0x faster than
    # per-node building through the same adapter, and faster than
    # per-node building on Nokogiri (the parse is C; the per-node
    # path pays an FFI crossing per node).
    #
    # The fragment must be namespace-self-contained (declarations
    # inside it ride along with the moved subtrees; prefixes relying
    # on THIS element's scope must be spelled out in the fragment)
    # and well-formed as the content of a single wrapper element —
    # declarations and doctypes raise ParseError.
    #
    # @return [Moxml::Element] self
    def append_xml(fragment)
      if context.config.adapter_name == :ox
        raise Moxml::AdapterError.new(
          "append_xml is not supported by the Ox adapter (its customized node wrappers do not survive cross-document attachment)",
          adapter: "Ox", operation: "append_xml",
        )
      end

      wrapper = context.parse("<m>#{fragment}</m>")
      children = wrapper.root.children.to_a
      children.each { |child| add_child(child) }
      self
    end

    # Declare +prefix+ (nil = the default namespace) as +uri+ on THIS
    # element — the one primitive behind the Builder's xmlns: keys,
    # the attribute face (element["xmlns"] / element["xmlns:p"]) and
    # default_namespace= (model §Names and namespaces).
    #
    # An element declares a prefix at most once: declaring the URI it
    # already declares is a no-op, and a different URI over an existing
    # declaration raises Moxml::NamespaceError. XML has no second
    # declaration of one prefix on an element, and no engine offers a
    # safe in-place rebind — the lanes used to answer four ways
    # (a duplicate xmlns attribute on leptris/oga/rexml, an ignored
    # write on nokogiri, a silent replacement on ox; #653). Remove the
    # declaration first (#remove_namespace), or declare on the element
    # that should carry the new binding.
    #
    # @return [self]
    def add_namespace(prefix, uri)
      declare_namespace(prefix, uri)
      invalidate_namespace_cache!
      self
    end
    alias add_namespace_definition add_namespace

    # Remove THIS element's declaration of +prefix+ (nil = the default
    # namespace); nothing happens when it declares no such prefix.
    # Nodes bound through the declaration resolve as their engine then
    # sees scope. Engines without a declaration-removal face raise
    # Moxml::NotImplementedError (nokogiri, libxml — #653).
    #
    # @return [self]
    def remove_namespace(prefix)
      prefix = nil if prefix.to_s.empty?
      return self unless declared_namespace(prefix)

      adapter.remove_namespace_definition(@native, prefix)
      invalidate_namespace_cache!
      self
    end

    # it's NOT the same as namespaces.first
    # Per-read namespace resolution pays an FFI fetch plus a wrapper
    # mint on every call (moxml#329: a top attribution site in the
    # fallback-path census). Memoized on the namespace-scope clock —
    # every scope mutation bumps it (see invalidate_namespace_cache!).
    # The memo is nil-inclusive: an element in no namespace is the
    # common case, and the `||=` form re-crossed into the adapter on
    # every read of one.
    def namespace
      generation = context.namespace_scope_generation
      if @namespace_gen != generation
        @namespace_gen = generation
        ns = adapter.namespace(@native)
        @namespace = ns && owned_namespace(ns)
      end
      @namespace
    end

    # add the prefix to the element name
    # and add the namespace to the list of namespace definitions
    def namespace=(ns_or_hash)
      if ns_or_hash.is_a?(Hash)
        prefix, uri = ns_or_hash.to_a.first
        adapter.set_namespace(@native, declare_namespace(prefix, uri))
      else
        adapter.set_namespace(@native, ns_or_hash&.native)
      end
      invalidate_namespace_cache!
    end

    # Nokogiri-compatible: bind the element to +uri+ as its DEFAULT
    # namespace — the name drops any prefix and the declaration lands
    # on this element. Children keep their own bindings. Skip when an
    # identical default namespace is already in scope: the element
    # would carry a redundant declaration below the one already
    # binding it.
    def default_namespace=(uri)
      self.name = name.split(":", 2)[-1] if name.to_s.include?(":")
      return if namespace_prefix.to_s.empty? && namespace_uri.to_s == uri.to_s

      add_namespace(nil, uri.to_s)
    end

    # All namespaces IN SCOPE for this element — its own
    # declarations plus everything inherited from ancestors —
    # matching the Nokogiri #namespaces contract consumers port
    # against (issue #198: this returned only own declarations,
    # losing ancestor scope under every backend).
    def namespaces
      in_scope_namespaces
    end

    # The element's OWN namespace declarations only (not
    # inherited). C14n's visibly-utilized calculation and the
    # materializer's declaration pairs want exactly this shape.
    def namespace_definitions
      return @namespace_definitions unless @namespace_definitions.nil?

      @namespace_definitions = adapter.namespace_definitions(@native).map do |ns|
        owned_namespace(ns)
      end
    end

    # The element's OWN namespace declarations as [prefix, uri]
    # pairs (nil prefix = default namespace) — not the inherited
    # scope. The shape materialize records carry (issue #138).
    def declared_namespaces
      adapter.namespace_definitions(@native).map do |ns|
        wrapper = owned_namespace(ns)
        [wrapper.prefix, wrapper.uri]
      end
    end

    # Returns all namespaces in scope for this element,
    # including those inherited from ancestor elements.
    def in_scope_namespaces
      generation = context.namespace_scope_generation
      if @in_scope_namespaces.nil? || @in_scope_generation != generation
        @in_scope_namespaces = adapter.in_scope_namespaces(@native).map do |ns|
          owned_namespace(ns)
        end
        @in_scope_generation = generation
      end
      @in_scope_namespaces
    end

    # Returns the namespace URI of this element (alias for namespace_uri)
    def namespace_name
      namespace_uri
    end

    def text
      # Generation-gated memo: engines allocate a fresh String per read
      # (Nokogiri node.text), and hydration walks re-read the same
      # wrappers — Element#text was a top string allocation site in
      # large-document metanorma compiles. Text only changes through
      # this wrapper's writers (text=/children=), all of which clear
      # the memo.
      @text = nil if @text_gen != context.children_generation
      @text_gen = context.children_generation
      @text ||= begin
        val = adapter.text_content(@native)
        # Entity-free documents (the common case) skip the marker
        # restore scans entirely — the per-wrapper entity_bearing?
        # memo rides the adapter's serialize generation.
        entity_bearing? ? adapter.restore_entities(val) : val
      end
    end

    alias content text

    def text=(content)
      @text = nil
      # A text write replaces the whole child list; the generation
      # bump also retires @elements/@children memos across wrappers.
      context.bump_children_generation
      adapter.set_text_content(@native, normalize_xml_value(content))
      invalidate_children_cache!
    end

    alias content= text=

    # Generation-gated memo (the #321 shape): the native read
    # allocates a fresh String per call and hydration walks re-read
    # the same wrappers — 122k births over 10 passes of 2,000
    # elements before this memo, 5 after. All inner-text writers are
    # children mutations, which bump the children generation.
    def inner_text
      @inner_text = nil if @inner_text_gen != context.children_generation
      @inner_text_gen = context.children_generation
      @inner_text ||= begin
        text = raw_inner_text
        entity_bearing? ? adapter.restore_entities(text) : text
      end
    end

    # Returns inner text without entity marker restoration.
    # Used internally when raw content with markers is needed (e.g., for DOM construction).
    def raw_inner_text
      adapter.inner_text(@native)
    end

    def inner_xml
      adapter.inner_xml(@native)
    end

    def inner_xml=(xml)
      # Fragment parse, not a wrapper element around interpolated
      # input (TODO.refactor/03): the fragment face is the same one
      # add_child(String) uses, so semantics match and no wrapper
      # name can collide with content.
      nodes = context.parse_fragment(xml).to_a
      @text = nil
      # Whole-list replacement rides the children generation like
      # children= does (moxml#310) — text and elements memos across
      # wrappers recompute on next read.
      context.bump_children_generation
      adapter.replace_children(@native, nodes.map(&:native))
      invalidate_children_cache!
    end

    # Fluent interface methods
    def with_attribute(name, value)
      self[name] = value
      self
    end

    def with_namespace(prefix, uri)
      add_namespace(prefix, uri)
      self
    end

    def with_text(content)
      self.text = content
      self
    end

    # Bulk attribute setting
    def set_attributes(attributes_hash)
      attributes_hash.each { |name, value| self[name] = value }
      self
    end

    # Chainable child addition
    def with_child(child)
      add_child(child)
      self
    end

    # Convenience find methods
    def find_element(xpath)
      at_xpath(xpath)
    end

    def find_all(xpath)
      xpath(xpath).to_a
    end

    # Alias for children (used by XPath engine)
    def nodes
      children
    end

    # Attribute mutations that cannot change namespace scope (bare
    # and non-xmlns prefixed names) invalidate locally: the
    # resolved-read cache alone for value writes, the wrapper list
    # too when the attribute set changes. No context generation
    # bump — that would evict every wrapper's caches document-wide
    # on each write of a bulk build.
    # Local counter for held Attribute wrappers: value writes bump it
    # (no context-wide bump — bulk builds would evict every wrapper's
    # caches per write), and Attribute#value recomputes when its
    # owner's counter moves.
    def attribute_value_generation
      @attribute_value_generation ||= 0
    end

    def invalidate_attribute_value_cache!
      @attribute_cache = nil
      @attribute_value_generation = attribute_value_generation + 1
    end

    def invalidate_local_attribute_cache!
      @attributes = nil
      @attribute_cache = nil
      @attribute_value_generation = attribute_value_generation + 1
    end

    # Called by the namespace-scoped attribute paths (xmlns writes
    # and removals) and Attribute#name=. Clears the attribute list
    # and the resolved-read cache, and bumps the context generation
    # so cross-wrapper reads recompute.
    def invalidate_attribute_cache!
      @attributes = nil
      @attribute_cache = nil
      context.bump_namespace_scope_generation
    end

    # Clear the namespace caches and bump the context's scope
    # generation so every wrapper — including ones not reachable from
    # any children cache — recomputes on next read. While namespaces
    # cannot exist (context.namespace_scopes_active? is false) the
    # memos can only hold namespace-free reads, so skipping the whole
    # body is exact — and the nil-assignment form would MATERIALIZE
    # three unset ivars per attached node, which is the cost this
    # gate exists to remove. Every introduction route — parse faces
    # and the xmlns write face — marks the context BEFORE its own
    # invalidation, so the introducing mutation still clears and
    # bumps; in-scope reads are generation-keyed, so other wrappers
    # recompute on the bump.
    def invalidate_namespace_cache!
      return unless context.namespace_scopes_active?

      @namespaces = nil
      @namespace_definitions = nil
      @in_scope_namespaces = nil
      context.bump_namespace_scope_generation
    end

    private

    # The one declaration rule (see #add_namespace). Answers the native
    # of the declaration in effect afterwards: the existing one on the
    # no-op path, the fresh one otherwise.
    def declare_namespace(prefix, uri)
      prefix = nil if prefix.to_s.empty?
      uri = uri.to_s
      if (current = declared_namespace(prefix)) && current.uri != uri
        raise Moxml::NamespaceError.new(
          "already declares #{prefix ? "prefix #{prefix.inspect}" : 'the default namespace'} " \
          "as #{current.uri.inspect}; remove the declaration to rebind it as #{uri.inspect}",
          prefix: prefix,
          uri: uri,
          element: self,
        )
      end
      return current.native if current

      # Marked BEFORE the creation: the caller's invalidation bumps the
      # scope generation only while scopes are active, and this write's
      # bump must fan out to every wrapper's memoized scope reads.
      context.mark_namespaces_active!
      created = adapter.create_namespace(@native, prefix, uri,
                                         namespace_validation_mode: context.config.namespace_validation_mode)
      # A default declaration reaches the unprefixed elements already
      # below, exactly as a node attached under it is bound (#655) —
      # on the engines whose link does not follow the declaration.
      if prefix.nil? && !adapter.namespace_resolves_runtime_declarations?
        adapter.rebind_default_subtree(@native, created)
      end
      created
    rescue ValidationError => e
      # Re-raise as NamespaceError, provide attributes for error context
      # but the to_s will only add details if provided
      raise Moxml::NamespaceError.new(e.message, prefix: prefix, uri: uri, element: self)
    end

    # This element's OWN declaration of +prefix+ (nil = the default
    # namespace) as a Namespace wrapper, or nil. Read off the adapter,
    # not the memo: the declaration memo lags this very write.
    def declared_namespace(prefix)
      adapter.namespace_definitions(@native).each do |native|
        wrapper = owned_namespace(native)
        return wrapper if wrapper.prefix.to_s == prefix.to_s
      end
      nil
    end
  end

  module Element
    include Node
    include ElementBehavior
  end
end
