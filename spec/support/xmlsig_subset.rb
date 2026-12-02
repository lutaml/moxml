# frozen_string_literal: true

# The XMLDsig XPath-transform driver for the conformance specs: the
# expression is evaluated once PER NODE of the input document (each
# node its own context — elements, texts, comments, PIs, attributes
# and every element's namespace nodes) and a node joins the node-set
# when its evaluation is truthy (a non-empty node-set, true, a
# non-zero number, or a non-empty string).
module XmlsigSubset
  module_function

  def nodes(root)
    collected = []
    walk = lambda do |node|
      collected << node
      node.attributes.to_a.each { |attr| collected << attr }
      node.namespaces.each { |ns| collected << ns } if node.is_a?(Moxml::Element)
      node.children.each(&walk)
    end
    walk.call(root)
    collected
  end

  def truthy?(result)
    if result.is_a?(Moxml::NodeSet) || result.is_a?(String)
      !result.empty?
    elsif result.is_a?(Numeric)
      !result.zero?
    else
      result == true || !(result.nil? || result == false)
    end
  end

  def select(root, expression)
    nodes(root).select { |node| truthy?(node.xpath(expression)) }
  end
end
