# frozen_string_literal: true

module Moxml
  # Canonical, adapter-independent attribute-name resolution.
  #
  # XML Namespaces 1.0 semantics, implemented once on the Moxml object
  # model (the unified interface); adapters provide raw access only:
  #
  # - An attribute's expanded name is (namespace URI or none) + local
  #   name. Unprefixed attributes are never in a namespace — the
  #   default namespace declaration does not apply to attributes
  #   (Namespaces 1.0 §5.2).
  # - "prefix:local" resolves the prefix against the element's
  #   in-scope declarations and matches by expanded name: an attribute
  #   written as q:type matches a lookup as p:type whenever both
  #   prefixes are bound to the same URI.
  # - "xml" is prebound to the XML namespace URI; it never needs a
  #   declaration (Namespaces 1.0 §4).
  # - "xmlns"/"xmlns:*" are declarations, not attributes: a read never
  #   matches them; a write or removal through this face is the
  #   declaration's own (Element#add_namespace / #remove_namespace).
  # - An undeclared prefix names nothing: nil. No silent prefix-string
  #   or bare-name fallback.
  #
  # When several attributes match (only possible in namespace-ill-formed
  # documents), the first in document order wins, matching every
  # adapter's attributes() ordering contract.
  module AttributeResolver
    XML_NAMESPACE_URI = "http://www.w3.org/XML/1998/namespace"

    module_function

    # @return [Moxml::Attribute, nil] the matching attribute wrapper
    # Value-only prefixed resolution for Element#[]: prefix
    # resolution is the resolver's real work; the match step goes to
    # the engine's expanded-name lookup where the adapter offers it,
    # skipping the attribute-list materialization and per-attr URI
    # probes. Bare names take Element#'s adapter fast path instead.
    def resolve_value(element, name)
      prefix, local = name.split(":", 2)
      return nil if prefix == "xmlns"

      uri = prefix_uri(element, prefix)
      return nil if uri.nil?

      adapter = element.adapter
      return adapter.expanded_attr_value(element.native, uri, local) if adapter.expanded_attr_reads?

      attr = resolve(element, name)
      attr&.value
    end

    def resolve(element, name)
      name = name.to_s
      if name.include?(":")
        prefix, local = name.split(":", 2)
        return nil if prefix == "xmlns"

        uri = prefix_uri(element, prefix)
        return nil if uri.nil?

        element.attributes.find do |attr|
          # attr.name allocates on several adapters (native string,
          # plus leptris' force_encoding dup) — read it once per probe
          attr_name = attr.name
          local_name(attr_name) == local && attribute_uri(element, attr, attr_name) == uri
        end
      else
        element.attributes.find do |attr|
          attr_name = attr.name
          local_name(attr_name) == name && attribute_uri(element, attr, attr_name).nil?
        end
      end
    end

    # URI a prefix is bound to for lookups on this element, or nil when
    # the prefix is undeclared.
    def prefix_uri(element, prefix)
      return XML_NAMESPACE_URI if prefix == "xml"

      element.in_scope_namespaces
        .find { |candidate| candidate.prefix == prefix }&.uri
    end

    # "xmlns" / "xmlns:prefix" — exactly those two shapes. An attribute
    # merely starting with the letters ("xmlns:url") is an attribute.
    def declaration_name?(name)
      name == "xmlns" || name.start_with?("xmlns:")
    end

    # The prefix a declaration name declares: nil for the default.
    def declaration_prefix(name)
      name == "xmlns" ? nil : name.delete_prefix("xmlns:")
    end

    # Assign a value to the attribute named by XML-correct resolution,
    # mirroring #resolve:
    #
    # - "xmlns"/"xmlns:*" are namespace declarations, not attributes:
    #   the write declares the prefix on the element (the one
    #   declaration rule — a no-op for the URI already declared, a
    #   named error over a different one).
    # - A bare name replaces the no-namespace attribute only — a
    #   namespaced attribute sharing the local name is left alone.
    # - A prefixed name replaces by expanded name: assigning p:x
    #   overwrites an attribute spelled q:x when both prefixes are
    #   bound to the same URI.
    #
    # When nothing matches, the attribute is created with the given
    # spelling. A prefix not yet in scope is stored raw — builders
    # legitimately write detached children before attaching them under
    # the declaring ancestor, and reads resolve by expanded name once
    # the prefix is in scope (matching nokogiri/libxml creation
    # behavior; namespace validity is a property of the serialized
    # document).
    #
    # @return [String] the assigned value
    def assign(element, name, value)
      name = name.to_s
      # "xmlns" and "xmlns:p" are declarations, not attributes: the
      # write declares the prefix through the one declaration rule
      # (Element#add_namespace) — never a raw attribute the engine may
      # duplicate, ignore, or store as a look-alike (#653).
      if declaration_name?(name)
        value = value.to_s
        element.add_namespace(declaration_prefix(name), value)
        element.invalidate_attribute_cache!
        return value
      end

      adapter = element.adapter

      # Fast path: every adapter's set_attribute writes by qualified
      # name, and XML cannot namespace an unprefixed attribute — so
      # a bare-name set replaces only the no-namespace attribute and
      # can never touch a namespaced p:<local> sibling. The full
      # expanded-name resolve (wrap every attribute, resolve each
      # prefix against in-scope namespaces) is only needed for
      # prefixed names; it dominated programmatic-builder attribute
      # writes.
      if !name.include?(":") && adapter.bare_set_qname_safe?
        adapter.set_attribute(element.native, name, value)
        element.invalidate_local_attribute_cache!
        return value
      end

      existing = resolve(element, name)
      if existing
        existing.value = value
        return value
      end

      adapter.set_attribute(element.native, name, value)
      element.invalidate_local_attribute_cache!
      value
    end

    # Remove the attribute named by XML-correct resolution (see
    # #assign for the name semantics).
    #
    # #378: a bare name that matches no no-namespace attribute falls
    # back to the SINGLE namespaced attribute carrying that local
    # name — callers spelling the local part (the name
    # attribute_nodes-style listings expose) expect removal, and the
    # silent no-op broke remediation flows. Bare-name resolution
    # keeps Namespaces 1.0 §5.2 semantics for reads; removal widens
    # only when unambiguous. Several prefixed spellings sharing the
    # local name remove nothing — guessing a prefix would corrupt
    # documents.
    #
    # @return [Moxml::Attribute, nil] the removed attribute
    def remove(element, name)
      name = name.to_s
      # A declaration is not an attribute: nothing attribute-shaped is
      # handed back; the declaration itself goes (#653).
      if declaration_name?(name)
        element.remove_namespace(declaration_prefix(name))
        element.invalidate_attribute_cache!
        return nil
      end

      adapter = element.adapter

      attr = resolve(element, name)
      attr ||= resolve_unique_local(element, name) unless name.include?(":")

      return nil unless attr

      adapter.remove_attribute_native(attr.native)
      element.invalidate_local_attribute_cache!
      attr
    end

    # The single namespaced attribute whose local name matches, or
    # nil when none or several do (see #remove).
    def resolve_unique_local(element, local)
      matches = element.attributes.select do |attr|
        attr_name = attr.name
        local_name(attr_name) == local &&
          !attribute_uri(element, attr, attr_name).nil?
      end
      matches.one? ? matches.first : nil
    end

    # XPath 1.0 attribute node test, sharing the resolver's
    # expanded-name semantics:
    #
    # @param prefix [String, Symbol, nil]
    #   - String: match by namespace URI resolved against the
    #     element's in-scope declarations; the prefix spelling is
    #     irrelevant (q:x matches a p:x test when URIs agree)
    #   - :any: any namespace, including none (*:local)
    #   - nil: bare name — no-namespace attributes only (Namespaces
    #     1.0 §5.2)
    # @param local [String, nil] local name, or nil for any (p:*)
    # @return [Boolean]
    def attribute_test?(element, attr, prefix, local)
      return false if local && local_name(attr.name) != local

      case prefix
      when :any then true
      when nil then attribute_uri(element, attr).nil?
      else
        uri = prefix_uri(element, prefix)
        !uri.nil? && uri == attribute_uri(element, attr)
      end
    end

    # Attribute node test with a URI resolved at XPath compile time
    # (the static context's prefix mapping wins over the document's
    # own declarations). See #attribute_test? for local semantics.
    #
    # @return [Boolean]
    def attribute_test_uri?(element, attr, uri, local)
      return false if local && local_name(attr.name) != local

      attribute_uri(element, attr) == uri
    end

    # Local part of a wrapper attribute name. Local names cannot
    # contain ':' in namespace-well-formed documents; splitting is for
    # adapters whose natives carry the qualified name (leptris).
    def local_name(name)
      name.include?(":") ? name.split(":", 2)[1] : name
    end

    # URI of an attribute's namespace, nil for the no-namespace case.
    #
    # Uses the attribute's own namespace when the native binding
    # exposes one with a URI (nokogiri/oga/libxml, and rexml/ox for
    # declared prefixes). Otherwise reconstructs it from the attribute
    # prefix via the element's in-scope declarations — covering
    # adapters that report a prefix without resolving it (rexml/ox for
    # the prebound xml prefix) and adapters that expose neither
    # namespace nor separate prefix (leptris qualified names).
    def attribute_uri(element, attr, attr_name = nil)
      ns = attr.namespace
      return ns.uri unless ns.nil? || ns.uri.to_s.empty?

      prefix = ns&.prefix || prefix_part(attr_name || attr.name)
      return nil if prefix.nil? || prefix.empty?
      return XML_NAMESPACE_URI if prefix == "xml"

      element.in_scope_namespaces
        .find { |candidate| candidate.prefix == prefix }&.uri
    end

    def prefix_part(name)
      name.include?(":") ? name.split(":", 2)[0] : nil
    end
  end
end
