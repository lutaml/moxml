# frozen_string_literal: true

module Moxml
  module XPath
    # Module for converting XPath objects such as NodeSets to different types.
    #
    # @private
    module Conversion
      # Converts both arguments to a type that can be compared using ==.
      #
      # @param [Object] left
      # @param [Object] right
      # @return [Array<Object, Object>]
      def self.to_compatible_types(left, right)
        if left.is_a?(Moxml::NodeSet) || left.is_a?(Moxml::Node)
          left = to_string(left)
        end

        if right.is_a?(Moxml::NodeSet) || right.is_a?(Moxml::Node)
          right = to_string(right)
        end

        if left.is_a?(Numeric) && !right.is_a?(Numeric)
          right = to_float(right)
        end

        if left.is_a?(String) && !right.is_a?(String)
          right = to_string(right)
        end

        if boolean?(left) && !boolean?(right)
          right = to_boolean(right)
        end

        [left, right]
      end

      # Evaluates an XPath 1.0 §3.4 comparison where an operand may be
      # a node-set: the comparison is existential over the set's nodes
      # (true when SOME node satisfies it), so an empty node-set
      # satisfies nothing — an absent attribute answers false for
      # both `=` and `!=` (issue #697), and a multi-node set is not
      # judged by its first node alone.
      #
      # @param [Object] left
      # @param [Object] right
      # @param [Symbol] operator :eq :neq :lt :gt :lte :gte
      # @return [Boolean]
      def self.compare(left, right, operator)
        left_nodes = node_set_nodes(left)
        right_nodes = node_set_nodes(right)

        if left_nodes && right_nodes
          left_nodes.any? do |ln|
            lv = to_string(ln)
            right_nodes.any? { |rn| compare_scalar(lv, to_string(rn), operator) }
          end
        elsif left_nodes
          compare_node_set(left_nodes, right, operator, true)
        elsif right_nodes
          compare_node_set(right_nodes, left, operator, false)
        else
          compare_scalar(left, right, operator)
        end
      end

      # The nodes of a node-set operand — a bare Node counts as a
      # one-node set (the engine yields single nodes for `.` etc.).
      # nil for scalar operands.
      def self.node_set_nodes(value)
        if value.is_a?(Moxml::NodeSet)
          value.to_a
        elsif value.is_a?(Moxml::Node)
          [value]
        end
      end

      def self.compare_node_set(nodes, other, operator, set_on_left)
        if boolean?(other)
          bool = !nodes.empty?
          return set_on_left ? compare_scalar(bool, other, operator) : compare_scalar(other, bool, operator)
        end

        nodes.any? do |node|
          value = to_string(node)
          set_on_left ? compare_scalar(value, other, operator) : compare_scalar(other, value, operator)
        end
      end

      def self.compare_scalar(left, right, operator)
        case operator
        when :eq, :neq
          l, r = equality_operands(left, right)
          operator == :eq ? l == r : l != r
        else
          l = to_float(left)
          r = to_float(right)
          case operator
          when :lt then l < r
          when :gt then l > r
          when :lte then l <= r
          when :gte then l >= r
          end
        end
      end

      # XPath 1.0 scalar equality operands: boolean wins over number
      # wins over string.
      def self.equality_operands(left, right)
        if boolean?(left) || boolean?(right)
          [to_boolean(left), to_boolean(right)]
        elsif left.is_a?(Numeric) || right.is_a?(Numeric)
          [to_float(left), to_float(right)]
        else
          [to_string(left), to_string(right)]
        end
      end

      # Converts a value to an XPath string.
      #
      # @param [Object] value
      # @return [String]
      def self.to_string(value)
        # If we have a number that has a zero decimal (e.g. 10.0) we want to
        # get rid of that decimal. For this we'll first convert the number to
        # an integer.
        if value.is_a?(Float) && value.modulo(1).zero?
          value = value.to_i
        end

        if value.is_a?(Moxml::NodeSet)
          value = first_node_text(value)
        end

        # The string-value of a namespace node is its URI (the check
        # precedes the Node branch: Namespace includes Node).
        return value.uri.to_s if value.is_a?(Moxml::Namespace)

        if value.is_a?(Moxml::Node)
          value = value.text
        end

        value.to_s
      end

      # Converts a value to an XPath number (float).
      #
      # @param [Object] value
      # @return [Float]
      def self.to_float(value)
        if value.is_a?(Moxml::NodeSet)
          value = first_node_text(value)
        end

        value = value.uri.to_s if value.is_a?(Moxml::Namespace)

        if value.is_a?(Moxml::Node)
          value = value.text
        end

        if value == true
          1.0
        elsif value == false
          0.0
        else
          begin
            Float(value)
          rescue ArgumentError, TypeError
            Float::NAN
          end
        end
      end

      # Converts a value to an XPath boolean.
      #
      # @param [Object] value
      # @return [Boolean]
      def self.to_boolean(value)
        bool = false

        if value.is_a?(Float)
          bool = !value.nan? && !value.zero?
        elsif value.is_a?(Integer)
          bool = !value.zero?
        elsif value.is_a?(String) || value.is_a?(Moxml::NodeSet) || value.is_a?(Array)
          bool = !value.empty?
        elsif value
          bool = true
        end

        bool
      end

      # Checks if a value is a boolean.
      #
      # @param [Object] value
      # @return [Boolean]
      def self.boolean?(value)
        [true, false].include?(value)
      end

      # Gets the text of the first node in a NodeSet.
      #
      # @param [Moxml::NodeSet] set
      # @return [String]
      def self.first_node_text(set)
        first = set[0]
        return first.uri.to_s if first.is_a?(Moxml::Namespace)

        first.is_a?(Moxml::Node) ? first.text : ""
      end
    end
  end
end
