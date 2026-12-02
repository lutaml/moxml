# frozen_string_literal: true

module Moxml
  # Canonicalization engine. Core moxml feature — sibling to
  # Moxml::XPath, Moxml::Builder, Moxml::SAX.
  #
  # Inclusive C14N (1.0 and 1.1) is ported from canon (lutaml/canon):
  # mature, tested, full-featured (xml:base fixup, inheritable xml:*
  # attribute resolution, node-set subset canonicalization).
  #
  # Exclusive C14N (1.0) is a moxml-native implementation; canon does
  # not implement exclusive. It is required by XML signature to keep
  # signatures valid when subdocuments are moved between contexts.
  module C14n
    autoload :Node, "moxml/c14n/node"
    autoload :Nodes, "moxml/c14n/nodes"
    autoload :DataModel, "moxml/c14n/data_model"
    autoload :Processor, "moxml/c14n/processor"
    autoload :CharacterEncoder, "moxml/c14n/character_encoder"
    autoload :NamespaceHandler, "moxml/c14n/namespace_handler"
    autoload :AttributeHandler, "moxml/c14n/attribute_handler"
    autoload :XmlBaseHandler, "moxml/c14n/xml_base_handler"

    # Engine classes used directly by signature algorithms.
    autoload :Writer, "moxml/c14n/writer"
    autoload :NamespaceContext, "moxml/c14n/namespace_context"
    autoload :Exclusive, "moxml/c14n/exclusive"
    autoload :Inclusive10, "moxml/c14n/inclusive_10"
    autoload :Inclusive11, "moxml/c14n/inclusive_11"
    autoload :ExclusiveProcessor, "moxml/c14n/exclusive_processor"

    XMLNS_URI = "http://www.w3.org/2000/xmlns/"
    XML_URI = "http://www.w3.org/XML/1998/namespace"

    # Canonicalize using the named algorithm.
    #
    # algorithm is one of:
    #   :inclusive10  Canonical XML 1.0 (default; W3C REC-xml-c14n-20010315)
    #   :inclusive11  Canonical XML 1.1 (W3C REC-xml-c14n11-20080502)
    #   :exclusive10  Exclusive C14N 1.0 (W3C REC-xml-exc-c14n-20020718)
    # Testing helper (TODO.c14n/15): do two XML inputs share one
    # canonical form? Both sides canonicalize inclusively (C14N 1.0,
    # comments dropped) — the default digest shape.
    def self.same_canonical_form?(left, right)
      canonicalize(left) == canonicalize(right)
    end

    def self.canonicalize(node_or_xml, with_comments: false,
                          algorithm: :inclusive10, inclusive_namespaces: [])
      if (native = native_inclusive10(node_or_xml, algorithm, with_comments,
                                      inclusive_namespaces))
        return native
      end

      engine_for(algorithm).canonicalize(
        node_or_xml,
        with_comments: with_comments,
        inclusive_namespaces: inclusive_namespaces,
      )
    end

    # The leptris engine canonicalizes in C — 23x the Ruby reference.
    # Delegated only for the exact default shape (Inclusive 1.0
    # algorithm, no comments, no InclusiveNamespace prefix list) on
    # wrappers whose adapter passed the byte-safety probe; every
    # other combination keeps the Ruby engine (node-set subsets,
    # xml:base fixup, exclusive, 1.1 stay on the ported
    # implementation regardless).
    def self.native_inclusive10(node_or_xml, algorithm, with_comments,
                                inclusive_namespaces)
      return nil unless algorithm.nil? || algorithm == :inclusive10
      return nil if with_comments || !inclusive_namespaces.empty?
      return nil unless algorithm_shape_inclusive10?(node_or_xml)

      node_or_xml.context.config.adapter.native_inclusive10(node_or_xml.native)
    end

    def self.algorithm_shape_inclusive10?(node_or_xml)
      node_or_xml.is_a?(Moxml::Element) || node_or_xml.is_a?(Moxml::Document)
    end

    def self.canonicalize_inclusive10(node_or_xml, with_comments: false)
      Inclusive10.new.canonicalize(node_or_xml, with_comments: with_comments)
    end

    # Canonicalize an XPath-selected subset of the document (spec §3).
    # The node-set is whatever the expression matches (elements,
    # attributes, text): matched elements render with their
    # namespaces, attributes and descendants; matched attributes
    # render on their owner element alone. Enveloped-signature flows
    # use this to digest the document minus the Signature element
    # without deep-copying.
    # Canonicalize a node-set subset of +node_or_xml+.
    #
    # +xpath+ — evaluated once from +node_or_xml+ as the context; the
    # matched nodes are the subset.
    #
    # +nodes:+ — an explicit matched-node list, skipping the xpath
    # evaluation. This is the XMLDsig XPath-transform face: that
    # contract evaluates the expression once PER NODE of the input
    # document (each node its own context) and keeps the nodes with a
    # truthy result — a shape a single document-context expression
    # cannot express (e.g. ancestor-or-self axes from the document
    # node select nothing). Callers implementing that contract drive
    # the per-node evaluation themselves and hand over the matched
    # list; it is then the literal node-set (namespace and attribute
    # membership included).
    #
    # +algorithm:+ / +inclusive_namespaces:+ select the processor —
    # :inclusive10 (default), :inclusive11, or :exclusive10 with the
    # InclusiveNamespaces PrefixList (#default names the default
    # namespace).
    def self.canonicalize_subset(node_or_xml, xpath, with_comments: false,
                                 nodes: nil, algorithm: :inclusive10,
                                 inclusive_namespaces: [])
      source = node_or_xml.is_a?(String) ? ::Moxml.parse(node_or_xml) : node_or_xml
      root = DataModel.from_node(source)
      adapter = source.context.config.adapter
      matched = nodes || source.xpath(xpath).to_a
      # The source node itself in the set makes the set the whole
      # subtree: the caller passed the subtree root as the
      # canonicalization source, so every descendant is in scope (the
      # c14n-27 SignedInfo vector).
      subtree_root = matched.any? do |wrapper|
        wrapper.equal?(source) ||
          (wrapper.respond_to?(:native) && wrapper.native.equal?(source.native))
      end
      exclusive = algorithm == :exclusive10
      if subtree_root
        DataModel.mark_all(root, true)
      else
        paths = matched.filter_map { |wrapper| DataModel.path_key_for(wrapper, source, adapter) }
        # The explicit-nodes face is the literal per-node node-set:
        # membership rides the matched list (strict), the way the
        # XMLDsig per-node contract builds it.
        DataModel.mark_subset_paths(root, paths, strict: !nodes.nil?,
                                                 carry_inheritable: !exclusive)
      end
      if exclusive
        ExclusiveProcessor.new(with_comments: with_comments,
                               inclusive_namespaces: inclusive_namespaces).process(root)
      else
        Processor.new(with_comments: with_comments).process(root)
      end
    end

    def self.canonicalize_inclusive11(node_or_xml, with_comments: false)
      Inclusive11.new.canonicalize(node_or_xml, with_comments: with_comments)
    end

    def self.canonicalize_exclusive(node_or_xml, with_comments: false,
                                    inclusive_namespaces: [])
      Exclusive.new.canonicalize(
        node_or_xml,
        with_comments: with_comments,
        inclusive_namespaces: inclusive_namespaces,
      )
    end

    # Compare two XML inputs by their canonical forms.
    def self.equivalent?(left, right, with_comments: false,
                         algorithm: :inclusive10, inclusive_namespaces: [])
      canonicalize(left, with_comments: with_comments, algorithm: algorithm,
                         inclusive_namespaces: inclusive_namespaces) ==
        canonicalize(right, with_comments: with_comments, algorithm: algorithm,
                            inclusive_namespaces: inclusive_namespaces)
    end

    def self.escape_text(text)
      CharacterEncoder.new.encode_text(text)
    end

    def self.escape_attribute(value)
      CharacterEncoder.new.encode_attribute(value)
    end

    def self.engine_for(algorithm)
      case algorithm
      when :inclusive10 then Inclusive10.new
      when :inclusive11 then Inclusive11.new
      when :exclusive10 then Exclusive.new
      else
        raise ArgumentError,
              "unknown C14N algorithm #{algorithm.inspect}; expected one of " \
              ":inclusive10, :inclusive11, :exclusive10"
      end
    end
    private_class_method :engine_for
  end
end
