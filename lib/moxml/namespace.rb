# frozen_string_literal: true

module Moxml
  module Namespace
    include Node

    def prefix
      adapter.namespace_prefix(@native)
    end

    def uri
      adapter.namespace_uri(@native)
    end

    # The element whose namespace axis carries this node (the XPath
    # data model's namespace-node parent). Each element owns its own
    # namespace nodes while adapters share one native per
    # declaration, so the owner rides the wrapper-side parent link,
    # set at mint (the attribute owner-wiring precedent, #474).
    def parent
      @parent_node
    end

    # A namespace context node evaluates on the reference engine: its
    # owner lives on the wrapper, which only the Ruby engine's axis
    # handlers read — the adapter entries take natives and would
    # mint an owner-less shell (the native lanes have no
    # namespace-context contract at all).
    def xpath(expression, namespaces = {})
      reference_xpath(expression, namespaces)
    end

    # Nokogiri parity (#582 gap 5): the migration idiom reads
    # node.namespace&.href — same value as #uri.
    def href
      uri
    end

    def ==(other)
      other.is_a?(Namespace) && prefix == other.prefix && uri == other.uri
    end

    def to_s
      if prefix && prefix != "xmlns"
        %(xmlns:#{prefix}="#{uri}")
      else
        %(xmlns="#{uri}")
      end
    end

    def default?
      prefix.nil? || prefix.to_s == "xmlns"
    end

    def namespace?
      true
    end
  end
end
