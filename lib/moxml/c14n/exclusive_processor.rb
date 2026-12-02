# frozen_string_literal: true

module Moxml
  module C14n
    # Exclusive C14N 1.0 over a node-set subset of the data model
    # (REC-xml-exc-c14n-20020718 §3). The full-subtree face is
    # Exclusive; this processor renders only in-set nodes.
    #
    # Namespace rule (§3.3): a namespace node N (prefix P, value V)
    # renders iff its owner is in the node-set, N is in the
    # node-set, P is visibly utilized by the owner (its qualified
    # name or an in-set attribute's) — and either no output ancestor
    # has rendered P yet, or the nearest output ancestor that
    # visibly utilizes P carries no in-set node with P and V.
    # PrefixList prefixes follow the inclusive rules instead (§3.2),
    # standalone owner-less nodes included. xml:* attributes are
    # never carried across omitted ancestors (§3.1).
    class ExclusiveProcessor
      DEFAULT_PREFIX = ""
      PREFIX_LIST_DEFAULT = "#default"

      def initialize(with_comments: false, inclusive_namespaces: [])
        @with_comments = with_comments
        # The PrefixList token #default names the default namespace
        # (exc-c14n §4); the data model spells that prefix "".
        @inclusive_prefixes = inclusive_namespaces.map do |prefix|
          prefix == PREFIX_LIST_DEFAULT ? DEFAULT_PREFIX : prefix
        end
      end

      def process(root_node)
        @writer = Writer.new
        root_node.children.each { |child| process_node(child, nil) }
        output = @writer.output
        output.chomp! if root_node.node_type == :root
        output
      end

      private

      def process_node(node, parent_element)
        case node.node_type
        when :element
          if node.in_node_set?
            render_element(node)
          else
            render_orphan_namespaces(node)
            node.children.each { |child| process_node(child, parent_element) }
          end
        when :text
          @writer.text(node.value) if node.in_node_set?
        when :comment
          render_comment(node, parent_element)
        when :processing_instruction
          render_pi(node, parent_element)
        end
      end

      def render_element(node)
        @writer.open_rendered_frame(node)
        @writer.open_tag(node.prefix, node.name)
        render_namespaces(node)
        render_attributes(node)
        @writer.close_tag_open
        node.children.each { |child| process_node(child, node) }
        @writer.close_tag(node.prefix, node.name)
        @writer.close_rendered_frame
      end

      def render_namespaces(node)
        ancestor = nearest_in_set_ancestor(node)
        rendered = @writer.rendered_namespaces_for(node)
        utilized = visibly_used_prefixes(node)
        default_listed = @inclusive_prefixes.include?(DEFAULT_PREFIX)

        node.sorted_namespace_nodes.each do |ns|
          next unless ns.in_node_set?
          next if ns.xml_namespace?

          prefix = ns.prefix.to_s
          if @inclusive_prefixes.include?(prefix)
            next if in_set_ancestor_declares?(ancestor, prefix, ns.uri)
          else
            next unless utilized.include?(prefix)
            next if rendered[prefix] == ns.uri &&
              !nearest_utilizing_ancestor_lacks_binding?(node, prefix, ns.uri)
          end

          @writer.namespace(prefix, ns.uri)
          @writer.mark_rendered(node, prefix, ns.uri)
        end

        render_empty_default_namespace(node, ancestor, utilized, default_listed)
      end

      # The xmlns="" rule: with #default listed it is the inclusive
      # axis rule (§3.2); otherwise an unprefixed element whose
      # nearest output ancestor utilizing the default carries an
      # in-set default node (§3.4).
      def render_empty_default_namespace(node, ancestor, utilized, default_listed)
        return if node.namespace_nodes.any? do |ns|
          ns.in_node_set? && ns.default_namespace?
        end

        emits = if default_listed
                  in_set_ancestor_declares?(ancestor, DEFAULT_PREFIX, nil,
                                            any_value: true)
                else
                  utilized.include?(DEFAULT_PREFIX) &&
                    nearest_utilizing_ancestor_has_default?(node)
                end
        return unless emits

        @writer.namespace(DEFAULT_PREFIX, "")
        @writer.mark_rendered(node, DEFAULT_PREFIX, "")
      end

      # Prefixes the element's qualified name and its in-set
      # attributes' qualified names visibly utilize.
      def visibly_used_prefixes(node)
        prefixes = Set.new
        prefixes.add(node.prefix.to_s) if node.namespace_uri && !node.namespace_uri.empty?
        node.attribute_nodes.each do |attr|
          next unless attr.in_node_set?
          next if attr.namespace_uri.nil? || attr.namespace_uri.empty?

          prefixes.add(attr.prefix.to_s)
        end
        prefixes
      end

      def render_attributes(node)
        node.sorted_attribute_nodes.each do |attr|
          next unless attr.in_node_set?

          @writer.attribute(attr.qname, attr.value)
        end
      end

      # In-set namespace nodes whose owner is not in the node-set:
      # only PrefixList prefixes render (inclusive rules, §3.2), as
      # standalone declarations at their document position.
      def render_orphan_namespaces(node)
        return if @inclusive_prefixes.empty?

        ancestor = nearest_in_set_ancestor(node)
        node.sorted_namespace_nodes.each do |ns|
          next unless ns.in_node_set?
          next unless @inclusive_prefixes.include?(ns.prefix.to_s)
          next if in_set_ancestor_declares?(ancestor, ns.prefix.to_s, ns.uri)

          @writer.namespace(ns.prefix.to_s, ns.uri)
        end
      end

      # The nearest output (in-set) ancestor element.
      def nearest_in_set_ancestor(node)
        ancestor = node.parent
        ancestor = ancestor.parent while ancestor.is_a?(Nodes::ElementNode) &&
            !ancestor.in_node_set?
        ancestor.is_a?(Nodes::ElementNode) ? ancestor : nil
      end

      # The inclusive suppression (C14N 1.0 §2.3): the nearest
      # in-set ancestor holds an in-set namespace node of the same
      # prefix and value.
      def in_set_ancestor_declares?(ancestor, prefix, uri, any_value: false)
        return false unless ancestor

        ancestor.namespace_nodes.any? do |ns|
          next false unless ns.in_node_set? && ns.prefix.to_s == prefix

          any_value || ns.uri == uri
        end
      end

      # exc-c14n §3.3(3): the nearest output ancestor visibly
      # utilizing +prefix+ has no in-set node with that prefix and
      # +uri+. False when no output ancestor utilizes the prefix.
      def nearest_utilizing_ancestor_lacks_binding?(node, prefix, uri)
        ancestor = node.parent
        while ancestor.is_a?(Nodes::ElementNode)
          if ancestor.in_node_set? && visibly_utilizes?(ancestor, prefix)
            return ancestor.namespace_nodes.none? do |ns|
              ns.in_node_set? && ns.prefix.to_s == prefix && ns.uri == uri
            end
          end
          ancestor = ancestor.parent
        end
        false
      end

      # exc-c14n §3.4(3): the nearest output ancestor visibly
      # utilizing the default namespace holds an in-set default
      # namespace node.
      def nearest_utilizing_ancestor_has_default?(node)
        ancestor = node.parent
        while ancestor.is_a?(Nodes::ElementNode)
          if ancestor.in_node_set? && visibly_utilizes?(ancestor, DEFAULT_PREFIX)
            return ancestor.namespace_nodes.any? do |ns|
              ns.in_node_set? && ns.default_namespace?
            end
          end
          ancestor = ancestor.parent
        end
        false
      end

      def visibly_utilizes?(element, prefix)
        return element.prefix.to_s.empty? if prefix == DEFAULT_PREFIX

        element.prefix.to_s == prefix ||
          element.attribute_nodes.any? do |attr|
            attr.in_node_set? && attr.prefix.to_s == prefix
          end
      end

      # Document-level comments and PIs take a newline separator
      # around them (the inclusive Processor's rule).
      def render_comment(node, parent_element)
        return unless @with_comments && node.in_node_set?

        ensure_separator if parent_element.nil?
        @writer.comment(node.value)
        @writer.raw("\n") if parent_element.nil?
      end

      def render_pi(node, parent_element)
        return unless node.in_node_set?
        return if node.target.to_s.casecmp("xml").zero?

        ensure_separator if parent_element.nil?
        @writer.raw("<?#{node.target}")
        @writer.raw(" #{node.data}") unless node.data.to_s.empty?
        @writer.raw("?>")
        @writer.raw("\n") if parent_element.nil?
      end

      def ensure_separator
        out = @writer.output
        @writer.raw("\n") if out.length.positive? && !out.end_with?("\n")
      end
    end
  end
end
