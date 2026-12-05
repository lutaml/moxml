# frozen_string_literal: true

module Moxml
  module XPath
    autoload :Engine, "moxml/xpath/engine"
    autoload :Context, "moxml/xpath/context"
    autoload :Conversion, "moxml/xpath/conversion"
    autoload :Cache, "moxml/xpath/cache"
    autoload :Lexer, "moxml/xpath/lexer"
    autoload :Parser, "moxml/xpath/parser"
    autoload :Compiler, "moxml/xpath/compiler"
    autoload :Ordering, "moxml/xpath/ordering"

    autoload :Error, "moxml/xpath/errors"
    autoload :SyntaxError, "moxml/xpath/errors"
    autoload :EvaluationError, "moxml/xpath/errors"
    autoload :FunctionError, "moxml/xpath/errors"
    autoload :NodeTypeError, "moxml/xpath/errors"
    autoload :InvalidContextError, "moxml/xpath/errors"

    module AST
      autoload :Node, "moxml/xpath/ast/node"
    end

    module Ruby
      autoload :Node, "moxml/xpath/ruby/node"
      autoload :Generator, "moxml/xpath/ruby/generator"
    end

    module_function

    # Evaluate an expression through the pure-Ruby XPath 1.0 engine —
    # the model's reference lane. Adapters route shapes their native
    # engine cannot answer here (the `xmlns:` idiom, `text()` node
    # tests, ...). Returns the engine's answer: an Array of wrapped
    # nodes in document order, a NodeSet, or a scalar.
    def evaluate(node, expression, namespaces = {}, adapter: nil)
      context = node.is_a?(Moxml::Node) ? node.context : ::Moxml::Context.new(adapter)
      wrapped = node.is_a?(Moxml::Node) ? node : Moxml::Node.wrap(node, context)
      compiled = Compiler.compile_with_cache(Parser.parse(expression),
                                             namespaces: namespaces)
      compiled.call(wrapped)
    end

    # The adapter-contract form of #evaluate: Array<native> | scalar.
    def evaluate_natives(node, expression, namespaces = {}, adapter: nil)
      result = evaluate(node, expression, namespaces, adapter: adapter)
      case result
      when Array
        result.map { |n| n.is_a?(Moxml::Node) ? n.native : n }
      when NodeSet
        result.to_a.map(&:native)
      else
        result
      end
    end

    # Does the expression take a namespace-axis step anywhere? Native
    # engines answer those with namespace objects that carry no owner
    # element; the reference engine mints per-element nodes with the
    # owner attached, so adapters route these expressions to it.
    def namespace_axis_expression?(expression)
      contains_namespace_axis?(Parser.parse_with_cache(expression))
    rescue SyntaxError
      false
    end

    def contains_namespace_axis?(ast)
      return true if ast.type == :axis && ast.children.first == "namespace"

      ast.children.any? do |child|
        child.is_a?(AST::Node) && contains_namespace_axis?(child)
      end
    end

    # Does the expression carry an unprefixed name test? The model's
    # rule (§Names and namespaces) is that such a test matches
    # no-namespace nodes only; engines that match them against
    # default-namespaced nodes too (REXML, oga) route these
    # expressions to the reference engine.
    def unprefixed_name_test_expression?(expression)
      contains_unprefixed_name_test?(Parser.parse_with_cache(expression))
    rescue SyntaxError
      false
    end

    def contains_unprefixed_name_test?(ast)
      return true if ast.type == :test && ast.value[:namespace].nil?

      ast.children.any? do |child|
        child.is_a?(AST::Node) && contains_unprefixed_name_test?(child)
      end
    end

    # The XPath 1.0 function set. A call to anything else is an XPath
    # 2.0+ function (base-uri, document-uri, root, ends-with, ...):
    # engines without it must answer the named unsupported-function
    # error through the reference engine, never a NoMethodError out of
    # their compiler (oga) or a silent empty set (REXML). Read off the
    # lexer — the parser drops names it does not know, so the AST
    # cannot see them; node-type tests (text(), node()) are their own
    # token kind and never count.
    XPATH10_FUNCTIONS = %w[
      id local-name namespace-uri name string concat starts-with contains
      substring-before substring-after substring string-length
      normalize-space translate boolean not true false lang number sum
      floor ceiling round position last count
    ].freeze

    def xpath20_function_expression?(expression)
      tokens = Lexer.new(expression).tokenize
      tokens.each_with_index.any? do |token, index|
        token[0] == :name && tokens[index + 1]&.first == :lparen &&
          !XPATH10_FUNCTIONS.include?(token[1])
      end
    rescue SyntaxError
      false
    end
  end
end
