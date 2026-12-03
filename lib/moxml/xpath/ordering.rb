# frozen_string_literal: true

module Moxml
  module XPath
    # Document ordering for node-set results (TODO.sota/02, M3).
    #
    # XPath defines node-sets as unordered, but path-expression
    # results are conventionally in document order (and consumers
    # rely on it). Multi-step paths are evaluated by batching step N
    # over every step-(N-1) node, which concatenates subtree results
    # after sibling results — results must therefore be re-ordered.
    #
    # Every node's key is its ancestry path of child slots, with the
    # slot a node occupies in its parent: a child (element, text,
    # comment, PI) takes slot CHILD_SLOT_BASE + SLOT_STRIDE * index,
    # and the parent's namespace and attribute nodes take the slots
    # ahead of its children — document order is the element, then its
    # namespace nodes, then its attributes, then its children
    # (libxml2's node-set order; C14N §2.2 sorts the axes the same
    # way). Two lanes produce the base path: a one-pass position
    # index per document for wide results (native identity keyed),
    # and the ancestry walk below it — the walk is quadratic on wide
    # documents (every node compares its way through its siblings'
    # structural equality) and stays the answer only for natives the
    # index does not know (unstable identities).
    module Ordering
      module_function

      INDEXED_ELEMENT_RANK = 1
      FALLBACK_RANK = 2
      CHILD_SLOT_BASE = 3
      SLOT_STRIDE = 4
      NAMESPACE_SLOT = 1
      ATTRIBUTE_SLOT = 2
      UNPLACEABLE = 2_000_000

      # Below this result size the ancestry walk is cheaper than one
      # document traverse (the index only pays off on wide results).
      INDEX_THRESHOLD = 16

      # Sorts wrappers into document order. Nodes neither lane can
      # place keep their relative position at the end (stable sort).
      def document_order(nodes)
        return nodes if nodes.size < 2

        positions = nodes.size < INDEX_THRESHOLD ? nil : position_index(nodes.first)
        keyed = nodes.each_with_index.map do |node, i|
          [key_for(node, positions), i, node]
        end
        keyed.sort_by { |key, i, _| [key, i] }.map(&:last)
      end

      # native => [rank, position] for every traversed node in
      # document order. compare_by_identity: the natives are the
      # engine's own objects, and native equality may be structural
      # (Oga compares subtrees).
      def position_index(node)
        doc = node
        doc = doc.parent while doc && !doc.is_a?(Moxml::Document)
        return {}.compare_by_identity unless doc

        index = {}.compare_by_identity
        position = 0
        doc.traverse do |n|
          index[n.native] = [INDEXED_ELEMENT_RANK, position]
          position += 1
        end
        index
      end

      def key_for(node, positions)
        owner = axis_owner(node)
        base = positions && positions[(owner || node).native]
        return fallback_key(node) unless base

        owner ? base + axis_slot(node) : base
      end

      # The ancestry-walk key: the child-slot path from the document,
      # plus the node's own axis slot.
      def fallback_key(node)
        [FALLBACK_RANK] +
          ancestry_path(node).map { |idx| CHILD_SLOT_BASE + (SLOT_STRIDE * idx) } +
          axis_slot(node)
      end

      def axis_slot(node)
        return [NAMESPACE_SLOT] if node.is_a?(Moxml::Namespace)
        return [ATTRIBUTE_SLOT] if node.is_a?(Moxml::Attribute)

        []
      end

      # Namespace and attribute nodes hang off their element, not its
      # children: their document position is the owner's plus the
      # axis slot.
      def axis_owner(node)
        return nil unless node.is_a?(Moxml::Attribute) || node.is_a?(Moxml::Namespace)

        node.parent
      end

      # Child indices from the document down to the node (its owner
      # for axis nodes). A node without a placeable chain — an axis
      # node with no owner, or a child its parent does not list —
      # stays unplaceable.
      def ancestry_path(node)
        axis_node = node.is_a?(Moxml::Attribute) || node.is_a?(Moxml::Namespace)
        return [UNPLACEABLE] if axis_node && node.parent.nil?

        current = axis_owner(node) || node
        path = []
        while current && !current.is_a?(Moxml::Document)
          parent = current.parent
          break unless parent

          siblings = parent.children.to_a
          idx = siblings.index { |s| s.equal?(current) } ||
            siblings.index(current)
          return [UNPLACEABLE] if idx.nil?

          path.unshift(idx)
          current = parent
        end
        path
      end
    end
  end
end
