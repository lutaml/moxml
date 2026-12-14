# frozen_string_literal: true

module Moxml
  class NodeSet
    include Enumerable

    attr_reader :context

    # Nokogiri-compatible set difference: nodes in this set absent
    # from the other, identity-compared on natives.
    def -(other)
      excluded = {}.compare_by_identity
      other.native_nodes.each { |n| excluded[n] = true }
      remaining = native_nodes.reject { |n| excluded.key?(n) }
      self.class.new(remaining, @context, @parent_node)
    end

    # Nokogiri-compatible set intersection: nodes present in both
    # sets, identity-compared on natives, in this set's order.
    def &(other)
      included = {}.compare_by_identity
      other.native_nodes.each { |n| included[n] = true }
      common = native_nodes.select { |n| included.key?(n) }
      self.class.new(common, @context, @parent_node)
    end

    # Nokogiri-compatible set union: this set's nodes followed by the
    # other's, duplicates removed by native identity.
    def |(other)
      seen = {}.compare_by_identity
      merged = (native_nodes + other.native_nodes).select do |n|
        next false if seen.key?(n)

        seen[n] = true
      end
      self.class.new(merged, @context, @parent_node)
    end

    # nodes: Array of natives, or an adapter's LazyNodeSet — the
    # native set is held unmaterialized until an operation needs an
    # Array (#+, #<<, #delete, Range slices).
    #
    # prewrapped: the adapter vouches the entries are already
    # contract-carrying wrappers (the leptris C-mint children face),
    # so the walk path skips the wrapped-buffer allocation and the
    # per-child wrap dispatch.
    def initialize(nodes, context, parent_node = nil, prewrapped: false)
      @nodes = nodes.is_a?(Array) ? nodes : nil
      @lazy = @nodes ? nil : nodes
      @context = context
      @wrapped = nil
      @parent_node = parent_node
      @prewrapped = prewrapped
      # Generation at which every element of @nodes was observed as an
      # in-place adopted Moxml::Node (no shell wrappers, full pass
      # completed without mutation). When equal to
      # @context.children_generation, #each/#to_a/#[] serve @nodes
      # directly without per-element adoption probes; any tree mutation
      # or #<< retires it automatically.
      @adopted_gen = nil
    end

    # The raw native nodes — adapter-internal work only (issue #26).
    # The public surface is wrapper-only: every Enumerable access
    # goes through #each/#[]/#to_a, which wrap.
    def native_nodes
      return @nodes unless @nodes.nil?

      @nodes = @lazy.to_a
    end

    def each(&block)
      return to_enum(:each) unless block

      if @prewrapped
        gen = @context.children_generation
        if @nodes && @adopted_gen == gen
          @nodes.each(&block)
          return self
        end
        rows = @nodes || @lazy
        len = @nodes&.length
        all_direct = !@nodes.nil?
        rows.each do |node|
          adopted = adopt_prewrapped(node)
          all_direct = false unless adopted.equal?(node)
          yield adopted
        end
        if all_direct && @nodes.length == len && @context.children_generation == gen
          @adopted_gen = gen
        end
        return self
      end

      wrapped = wrapped_buffer
      index = 0
      (@nodes || @lazy).each do |node|
        wrapper = wrapped[index]
        unless wrapper
          wrapper = wrap_with_parent(node)
          wrapped[index] = wrapper
        end
        yield wrapper
        index += 1
      end
      self
    end

    def [](index)
      case index
      when Integer
        actual = index.negative? ? native_size + index : index
        return nil unless actual >= 0 && actual < native_size

        if @prewrapped
          node = (@nodes || @lazy)[actual]
          if @nodes && @adopted_gen == @context.children_generation
            return node
          end

          return adopt_prewrapped(node)
        end

        wrapped_buffer[actual] ||= wrap_with_parent((@nodes || @lazy)[actual])
      when Range
        self.class.new(native_nodes[index], @context)
      when String
        # Nokogiri parity for the attributes surface (#582 bug 2):
        # lookup by qualified name first, then by local name, so
        # `node.attributes["xmi:idref"]` finds its attribute instead
        # of tripping the Integer-only index.
        find do |n|
          n.name == index ||
            (n.is_a?(Moxml::Attribute) && n.qualified_name == index)
        end
      end
    end

    # Array parity: the attributes surface used to be a bare Array,
    # and consumers (c14n's path keys) call #index on it (#582).
    def index(...)
      to_a.index(...)
    end

    def first(n = nil)
      if n.nil?
        native_size.zero? ? nil : self[0]
      else
        n.times.filter_map { |i| self[i] }
      end
    end

    def last
      native_size.zero? ? nil : self[native_size - 1]
    end

    def empty?
      native_size.zero?
    end

    def size
      native_size
    end
    alias length size

    # Nokogiri-compatible: serialize the set's members in order.
    def to_xml(options = {})
      map { |n| n.to_xml(options) }.join
    end

    # Nokogiri-compatible: string interpolation of a NodeSet
    # serializes it ("#{nodes}" in cleanup code), not Object#to_s.
    def to_s
      to_xml
    end

    # Nokogiri-compatible: Array#flatten and multiple-assignment
    # treat a NodeSet as its wrapped-element array via to_ary.
    # The same node-set in document order (XPath path results are
    # conventionally document-ordered; the compiler batches multi-step
    # evaluation and must re-order). The ordered wrappers are re-pushed
    # rather than re-wrapped: a fresh wrap of the natives would drop
    # the wrapper-side owner link of attribute and namespace nodes.
    def document_order
      return self if native_nodes.size < 2

      ordered = Moxml::XPath::Ordering.document_order(to_a)
      self.class.new([], @context, @parent_node).tap do |set|
        ordered.each { |wrapper| set << wrapper }
      end
    end

    def to_ary
      to_a
    end

    def to_a
      if @prewrapped
        gen = @context.children_generation
        return @nodes.dup if @nodes && @adopted_gen == gen

        rows = @nodes || @lazy
        len = @nodes&.length
        all_direct = !@nodes.nil?
        result = Array.new(native_size)
        i = 0
        rows.each do |node|
          adopted = adopt_prewrapped(node)
          all_direct = false unless adopted.equal?(node)
          result[i] = adopted
          i += 1
        end
        if all_direct && @nodes.length == len && @context.children_generation == gen
          @adopted_gen = gen
        end
        return result
      end

      i = 0
      wrapped = wrapped_buffer
      (@nodes || @lazy).each do |node|
        wrapped[i] ||= wrap_with_parent(node)
        i += 1
      end
      wrapped.compact
    end

    def +(other)
      self.class.new(native_nodes + other.native_nodes, @context, @parent_node)
    end

    def <<(node)
      native_node = node.is_a?(Node) ? node.native : node
      # Materialize the buffer first so it allocates at the pre-append
      # size and stays in lockstep with the natives.
      # A pushed wrapper is kept: stripping it to the native and
      # re-wrapping on iteration loses wrapper state — an attribute
      # step's results carry their owner wiring (@parent_node), and
      # the fresh wrap answers nil for it, so a following parent step
      # (`./@id/..`) lost the owner element (#474).
      wrapped_buffer << (node.is_a?(Node) ? node : nil)
      native_nodes << native_node
      @prewrapped = false
      @adopted_gen = nil
      self
    end
    alias push <<

    # Deduplicate nodes based on native object identity
    # This is crucial for XPath operations like descendant-or-self
    # which may yield the same native node multiple times. The first
    # wrapper survives: a fresh wrap of the native would drop the
    # wrapper-side state (an attribute's or namespace node's owner).
    # A namespace node's identity is its native PLUS its owner —
    # adapters share one native per declaration while the data model
    # gives each element its own node.
    def uniq_by_native
      # A set that carries no wrapper state (never wrapped, not a
      # prewrapped C-mint face) holds bare natives under one parent:
      # a namespace native adopted at wrap time always takes that
      # same owner, so native identity is node identity and the
      # dedup needs no wrappers — count() over a wide result stays
      # wrap-free.
      unless @wrapped || @prewrapped
        seen = {}.compare_by_identity
        unique = native_nodes.select do |native|
          next false if seen.key?(native)

          seen[native] = true
          true
        end
        return self.class.new(unique, @context, @parent_node)
      end

      seen = {}.compare_by_identity
      unique = to_a.select do |wrapper|
        native = wrapper.native
        if wrapper.is_a?(Moxml::Namespace)
          owners = (seen[native] ||= {}.compare_by_identity)
          owner = wrapper.parent&.native
          next false if owners.key?(owner)

          owners[owner] = true
        else
          next false if seen.key?(native)

          seen[native] = true
        end
        true
      end
      self.class.new([], @context, @parent_node).tap do |set|
        unique.each { |wrapper| set << wrapper }
      end
    end

    def ==(other)
      self.class == other.class &&
        length == other.length &&
        native_nodes.each_with_index.all? do |_node, index|
          self[index] == other[index]
        end
    end

    def text
      map(&:text).join
    end

    def remove
      each(&:remove)
      self
    end

    # Delete a node from the set
    # Accepts both wrapped Moxml nodes and native nodes
    def delete(node)
      native_node = node.is_a?(Node) ? node.native : node
      idx = native_nodes.index(native_node)
      if idx
        native_nodes.delete_at(idx)
        wrapped_buffer.delete_at(idx) if @wrapped
      else
        native_nodes.delete(native_node)
      end
      self
    end

    private

    # Allocated on first wrapped access — .size/.empty? consumers of
    # large result sets never pay for the slot array.
    def wrapped_buffer
      return @wrapped unless @wrapped.nil?

      @wrapped = Array.new(native_size)
    end

    def native_size
      @nodes ? @nodes.size : @lazy.length
    end

    def wrap_with_parent(native_node)
      wrapped = Moxml::Node.wrap(native_node, @context)
      if @parent_node && wrapped
        wrapped.parent_node = @parent_node
      end
      wrapped
    end

    # The prewrapped entry path: prime a not-yet-primed C-minted
    # wrapper in place (one ivar check), attach the traversal parent,
    # and hand the document's marker verdict down the tree.
    #
    # Both attachments are first-touch-only: a children-memo hit
    # implies the generation has not advanced since the set was
    # primed, so a row whose parent backlink already matches carries
    # a current verdict too — re-writing the backlink and re-copying
    # the stamp per visit was two ivar writes per node per walk
    # (the warm-walk profile's dominant frames). A generation
    # advance drops the memo, and the re-primed rows adopt fresh.
    def adopt_prewrapped(node)
      unless node.is_a?(Moxml::Node)
        node = Moxml::Node.wrap(node, @context)
      end
      unless node.instance_variable_defined?(:@context)
        node.prime_contract(node, @context, Moxml::Node.adapter(@context))
      end
      if @parent_node && !node.parent_node.equal?(@parent_node)
        node.parent_node = @parent_node
        node.inherit_document_state(@parent_node)
      end
      node
    end
  end
end
