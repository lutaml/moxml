# frozen_string_literal: true

module Moxml
  module C14n
    # Builds a C14N data model from a Moxml::Node tree (or XML string).
    #
    # The data model exists because canonicalization needs:
    #   - sorted namespace and attribute axes (spec §2.3, §2.4)
    #   - in_node_set flags for subset canonicalization (spec §3)
    #   - xml:* inheritable attribute resolution
    #
    # Ported from canon (lutaml/canon) — adapted to build directly from
    # Moxml::Node rather than via a separate Nokogiri pass. Matches
    # canon's document-level node iteration (PIs and comments outside
    # the document root element).
    class DataModel
      def self.from_xml(xml_string)
        from_node(::Moxml.parse(xml_string))
      end

      def self.from_node(moxml_node)
        @source_map = {}
        return build_from_document(moxml_node) if moxml_node.is_a?(::Moxml::Document)

        root = Nodes::RootNode.new
        built = build_node(moxml_node, [0])
        root.add_child(built) if built
        root
      end

      # Position keys for subset selection: adapters mint fresh
      # wrappers per traversal, so XPath-matched wrappers cannot be
      # keyed by object identity. Both sides instead compute the same
      # child-index path — the build walks dm children in order, the
      # match side climbs parents counting buildable siblings (the
      # same types build_node answers non-nil for).
      class << self
        attr_reader :source_map
      end

      BUILDABLE_TYPES = [::Moxml::Element, ::Moxml::Text, ::Moxml::Cdata,
                         ::Moxml::Comment,
                         ::Moxml::ProcessingInstruction].freeze

      def self.buildable?(node)
        BUILDABLE_TYPES.any? { |type| node.is_a?(type) }
      end

      # Path key of a matched wrapper relative to the source the data
      # model was built from; nil when the wrapper is outside it.
      # Attributes extend their owner's path with [:attribute, index].
      # The adapter comes from the caller: the Attribute contract
      # keeps its own adapter hop protected.
      def self.path_key_for(wrapper, source, adapter)
        case wrapper
        when ::Moxml::Attribute
          owner = wrapper.parent
          unless owner.is_a?(::Moxml::Element)
            # XPath results are re-wrapped from natives: attribute
            # wrappers carry no minted parent. The adapter answers
            # the owner element instead.
            owner_native = adapter.attribute_element(wrapper.native)
            owner = owner_native && ::Moxml::Node.wrap(owner_native, wrapper.context)
          end
          return nil unless owner.is_a?(::Moxml::Element)

          owner_path = node_path(owner, source)
          return nil unless owner_path

          idx = owner.attributes.index { |a| a == wrapper }
          return nil unless idx

          owner_path + [:attribute, idx]
        when ::Moxml::Namespace
          # Namespace nodes mint per element axis with their owner on
          # the wrapper-side parent link (natives carry none).
          owner = wrapper.parent
          return nil unless owner.is_a?(::Moxml::Element)

          owner_path = node_path(owner, source)
          return nil unless owner_path

          prefix = wrapper.prefix.to_s
          idx = owner.namespaces.index { |n| n.prefix.to_s == prefix }
          return nil unless idx

          owner_path + [:namespace, idx]
        when *BUILDABLE_TYPES
          node_path(wrapper, source)
        end
      end

      def self.node_path(node, source)
        parts = []
        cur = node
        loop do
          if !source.is_a?(::Moxml::Document) && cur.equal?(source)
            parts.unshift(0)
            return parts
          end

          parent = cur.parent
          return nil unless parent

          idx = parent.children.select { |c| buildable?(c) }.index { |c| c == cur }
          return nil unless idx

          parts.unshift(idx)
          return parts if source.is_a?(::Moxml::Document) && parent.is_a?(::Moxml::Document)

          cur = parent
        end
      end

      # Build from a Moxml::Document. Matches canon's Nokogiri path:
      # the root element is added first, then all other document-level
      # children (PIs, comments) in document order.
      def self.build_from_document(document)
        root = Nodes::RootNode.new

        if document.root
          # Document-level children (PIs and comments outside the
          # document element) are part of the canonical form and must
          # keep document order — a leading PI canonicalizes before the
          # root element (spec §2.1; the native engines emit it there
          # too). The document element is the first element child: some
          # adapters mint fresh wrappers per children call, so wrapper
          # identity cannot locate it.
          seen_root = false
          idx = 0
          document.children.each do |child|
            # Whitespace between document-level nodes is not part of
            # the canonical form (C14N §2.1 renders the document
            # element and the PIs/comments outside it only). rexml
            # retains such text nodes at parse (D-15); every engine's
            # form must still exclude them.
            next if child.is_a?(::Moxml::Text) ||
              child.is_a?(::Moxml::Cdata)

            if child.is_a?(::Moxml::Element)
              next if seen_root

              seen_root = true
            end

            built = build_node(child, [idx])
            next unless built

            root.add_child(built)
            idx += 1
          end
          root.add_child(build_element_node(document.root, [idx])) unless seen_root
        end

        root
      end

      def self.build_node(moxml_node, path)
        case moxml_node
        when ::Moxml::Element then build_element_node(moxml_node, path)
        # CDATA sections are character data to canonicalization: their
        # content is emitted as escaped text (spec §3.1 "text nodes").
        when ::Moxml::Text, ::Moxml::Cdata then build_text_node(moxml_node, path)
        when ::Moxml::Comment then build_comment_node(moxml_node, path)
        when ::Moxml::ProcessingInstruction then build_pi_node(moxml_node, path)
        end
      end

      def self.build_element_node(moxml_element, path)
        ns = moxml_element.namespace
        element = Nodes::ElementNode.new(
          name: moxml_element.name,
          namespace_uri: ns&.uri,
          prefix: ns&.prefix,
        )
        source_map[path] = element

        build_namespace_nodes(moxml_element, element)
        build_attribute_nodes(moxml_element, element, path)

        idx = 0
        moxml_element.children.each do |child|
          built = build_node(child, path + [idx])
          next unless built

          element.add_child(built)
          idx += 1
        end

        element
      end

      def self.build_namespace_nodes(moxml_element, element)
        moxml_element.in_scope_namespaces.each do |ns|
          element.add_namespace(
            Nodes::NamespaceNode.new(prefix: ns.prefix || "", uri: ns.uri),
          )
        end

        return if element.namespace_nodes.any? { |n| n.prefix == "xml" }

        element.add_namespace(
          Nodes::NamespaceNode.new(prefix: "xml", uri: XML_URI),
        )
      end

      def self.build_attribute_nodes(moxml_element, element, path)
        moxml_element.attributes.each_with_index do |attr, idx|
          ns = attr.namespace
          # The xml prefix is reserved: any attribute bound to the XML
          # namespace URI renders (and sorts) as prefix "xml" regardless
          # of how the adapter reports it (spec §2.3 attribute-axis key).
          prefix = ns&.prefix
          uri = ns&.uri
          if prefix == "xml" || uri == XML_URI
            prefix = "xml"
            uri = XML_URI
          end
          node = Nodes::AttributeNode.new(
            name: attr.name,
            value: attr.value,
            namespace_uri: uri,
            prefix: prefix,
          )
          source_map[path + [:attribute, idx]] = node
          element.add_attribute(node)
        end
      end

      def self.build_text_node(moxml_text, path)
        node = Nodes::TextNode.new(value: moxml_text.content)
        source_map[path] = node
        node
      end

      def self.build_comment_node(moxml_comment, path)
        node = Nodes::CommentNode.new(value: moxml_comment.content)
        source_map[path] = node
        node
      end

      def self.build_pi_node(moxml_pi, path)
        node = Nodes::ProcessingInstructionNode.new(
          target: moxml_pi.target || moxml_pi.name,
          data: moxml_pi.content || "",
        )
        source_map[path] = node
        node
      end

      def self.mark_all(node, value)
        node.in_node_set = value
        # The namespace and attribute axes hang off elements outside
        # the children walk — construction defaults them in-set, so a
        # subset reset must clear them too or stale flags render
        # (namespace nodes default true).
        if node.is_a?(Nodes::ElementNode)
          node.namespace_nodes.each { |ns| ns.in_node_set = value }
          node.attribute_nodes.each { |attr| attr.in_node_set = value }
        end
        node.children.each { |child| mark_all(child, value) }
      end

      class << self
        public :mark_all
      end

      # Mark an XPath-selected subset: reset the whole model, then
      # flag each matched node by position path. Node-set semantics
      # follow the enveloped-signature interop (libxml2/xmlsec): an
      # included element renders with its namespaces, attributes and
      # DIRECT character data, but child ELEMENTS render only if
      # matched too — an unmatched Signature subtree stays out even
      # though its ancestors are matched. Comments and PIs render
      # only when the expression itself selects them (spec §3: the
      # node-set is literal).
      #
      # strict mode (the nodes: face — the XMLDsig per-node transform
      # contract) marks ONLY the matched nodes: the caller's list is
      # the literal node-set, namespace and attribute membership
      # included, so the merlin vectors' selective namespace sets
      # survive (C14N 1.0 §2.3 renders namespace nodes only when in
      # the node-set).
      def self.mark_subset_paths(root_node, paths, strict: false,
                                 carry_inheritable: true)
        mark_all(root_node, false)
        paths.each do |path|
          node = lookup_path(root_node, path)
          next unless node

          if !strict && node.is_a?(Nodes::ElementNode)
            node.in_node_set = true
            node.namespace_nodes.each { |ns| ns.in_node_set = true }
            node.attribute_nodes.each { |attr| attr.in_node_set = true }
            node.children.each do |child|
              child.in_node_set = true if child.is_a?(Nodes::TextNode)
            end
          else
            node.in_node_set = true
          end
        end
        # Exclusive C14N has no inheritable-attribute subset rule:
        # xml:* never crosses an omitted ancestor.
        carry_xml_attributes_over_excluded_ancestors(root_node) if carry_inheritable
      end

      # The xml:* inheritable attributes (xml:lang, xml:space) carry
      # onto a subset element whose PARENT is outside the node-set
      # (C14N 1.0 §2.4): every ancestor is examined for the nearest
      # occurrence of each, whether or not that ancestor is in the
      # set, and the element's own declaration wins. The merlin
      # c14n-3 vector pins both halves — the apex and every element
      # under an omitted parent carry xml:lang from the document
      # root, while a child of an in-set element does not.
      # xml:base is excluded: its fixup is the XmlBaseHandler's job.
      def self.carry_xml_attributes_over_excluded_ancestors(root_node)
        marked_elements(root_node).each do |element|
          parent = element.parent
          next if parent.is_a?(Nodes::ElementNode) && parent.in_node_set?

          inherited = {}
          ancestor = parent
          while ancestor
            if ancestor.is_a?(Nodes::ElementNode)
              ancestor.attribute_nodes.each do |attr|
                next unless attr.simple_inheritable?

                inherited[attr.name] ||= Nodes::AttributeNode.new(
                  name: attr.name, value: attr.value,
                  namespace_uri: attr.namespace_uri, prefix: attr.prefix
                )
              end
            end
            ancestor = ancestor.parent
          end
          next if inherited.empty?

          inherited.each do |name, attr|
            own = element.attribute_nodes.find do |a|
              a.namespace_uri == Moxml::C14n::XML_URI && a.name == name
            end
            element.attribute_nodes << attr unless own
          end
        end
      end

      def self.marked_elements(node, acc = [])
        acc << node if node.is_a?(Nodes::ElementNode) && node.in_node_set?
        node.children.each { |child| marked_elements(child, acc) }
        acc
      end

      def self.lookup_path(root_node, path)
        cur = root_node
        i = 0
        while i < path.length && path[i].is_a?(Integer)
          cur = cur.children[path[i]]
          return nil unless cur

          i += 1
        end
        return cur if i >= path.length
        return cur.attribute_nodes[path[i + 1]] if path[i] == :attribute
        return cur.namespace_nodes[path[i + 1]] if path[i] == :namespace

        nil
      end

      public_class_method :mark_all

      private_class_method :build_from_document, :build_node,
                           :build_element_node, :build_namespace_nodes,
                           :build_attribute_nodes, :build_text_node,
                           :build_comment_node, :build_pi_node,
                           :lookup_path
    end
  end
end
