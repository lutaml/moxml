# frozen_string_literal: true

require "spec_helper"

RSpec.describe "XPath Axes" do
  let(:context) { Moxml.new(:nokogiri) }
  let(:doc) do
    xml = <<~XML
      <root>
        <parent id="p1">
          <child id="c1">
            <grandchild id="g1">text1</grandchild>
          </child>
          <child id="c2">
            <grandchild id="g2">text2</grandchild>
          </child>
        </parent>
      </root>
    XML
    context.parse(xml)
  end

  describe "Implemented Axes" do
    it "lists all implemented axes" do
      compiler = Moxml::XPath::Compiler.new

      axes = [
        "child", "self", "parent",
        "descendant", "descendant_or_self", "attribute",
        "ancestor", "ancestor_or_self",
        "following_sibling", "preceding_sibling",
        "following", "preceding", "namespace"
      ]

      implemented = axes.select do |axis|
        compiler.respond_to?(:"on_axis_#{axis}", true)
      end

      implemented.each { |a| }

      missing = axes - implemented
      if missing.any?

        missing.each { |a| }
      end

      # Expect at least 6 axes (3 original + 3 new critical axes)
      expect(implemented.size).to be >= 6
      expect(implemented).to include("child", "self", "parent")
      expect(implemented).to include("descendant_or_self", "attribute",
                                     "descendant")
    end
  end

  describe "Critical Axes" do
    describe "child axis" do
      it "selects direct children only" do
        ast = Moxml::XPath::Parser.parse("/root/child::parent")
        proc = Moxml::XPath::Compiler.compile_with_cache(ast)
        result = proc.call(doc)

        expect(result.size).to eq(1)
        expect(result.first.attribute("id").value).to eq("p1")
      end

      it "does not select grandchildren" do
        ast = Moxml::XPath::Parser.parse("/root/child::child")
        proc = Moxml::XPath::Compiler.compile_with_cache(ast)
        result = proc.call(doc)

        expect(result).to be_empty
      end
    end

    describe "self axis" do
      it "selects the context node" do
        ast = Moxml::XPath::Parser.parse("/root/self::root")
        proc = Moxml::XPath::Compiler.compile_with_cache(ast)
        result = proc.call(doc)

        expect(result.size).to eq(1)
        expect(result.first.name).to eq("root")
      end
    end

    describe "namespace axis" do
      let(:ns_doc) do
        context.parse('<p:root xmlns:p="urn:p"><p:a xmlns="urn:d" xmlns:q="urn:q" id="x"/></p:root>')
      end

      def evaluate(expression, node = ns_doc)
        ast = Moxml::XPath::Parser.parse(expression)
        Moxml::XPath::Compiler.compile_with_cache(ast).call(node)
      end

      it "selects the element's in-scope namespace nodes, one per prefix" do
        namespaces = evaluate("/p:root/p:a/namespace::*").to_a
        expect(namespaces.map { |ns| [ns.prefix.to_s, ns.uri] }.sort)
          .to eq([["", "urn:d"], ["p", "urn:p"], ["q", "urn:q"]])
      end

      it "matches a name test against the node's prefix" do
        expect(evaluate("/p:root/p:a/namespace::q").to_a.map(&:uri)).to eq(["urn:q"])
        expect(evaluate("/p:root/p:a/namespace::p").to_a.map(&:uri)).to eq(["urn:p"])
      end

      it "gives each namespace node its owner element as parent" do
        expect(evaluate("/p:root/p:a/namespace::q").to_a.first.parent.name).to eq("a")
      end

      it "answers name() with the prefix and namespace-uri() with the empty string" do
        ns = evaluate("/p:root/p:a/namespace::q").to_a.first
        expect(ns.xpath("name()")).to eq("q")
        expect(ns.xpath("namespace-uri()")).to eq("")
        expect(ns.xpath("string(self::node())")).to eq("urn:q")
      end

      it "counts the context node once in a union with its owner's axis" do
        ns = evaluate("/p:root/p:a/namespace::q").to_a.first
        expect(ns.xpath("count(parent::node()/namespace::* | self::node())")).to eq(3.0)
        expect(ns.xpath("count(ancestor-or-self::node())")).to eq(4.0)
      end

      it "orders the element, then its namespace nodes, then its attributes" do
        ordered = evaluate("/p:root/p:a | /p:root/p:a/namespace::q | /p:root/p:a/@id")
        expect(ordered.to_a.map(&:node_type)).to eq(%i[element namespace attribute])
      end
    end

    describe "parent axis" do
      it "selects parent of children" do
        ast = Moxml::XPath::Parser.parse("/root/parent/child/parent::parent")
        proc = Moxml::XPath::Compiler.compile_with_cache(ast)
        result = proc.call(doc)

        expect(result.size).to eq(2) # Two children, both have same parent
        expect(result.first.attribute("id").value).to eq("p1")
      end
    end

    describe "descendant-or-self axis (enables //)" do
      it "finds all descendant nodes including self" do
        ast = Moxml::XPath::Parser.parse("/root/descendant-or-self::root")
        proc = Moxml::XPath::Compiler.compile_with_cache(ast)
        result = proc.call(doc)

        expect(result.size).to eq(1)
        expect(result.first.name).to eq("root")
      end

      it "finds deep descendants" do
        ast = Moxml::XPath::Parser.parse("/root/descendant-or-self::grandchild")
        proc = Moxml::XPath::Compiler.compile_with_cache(ast)
        result = proc.call(doc)

        expect(result.size).to eq(2)
        expect(result.map do |n|
          n.attribute("id").value
        end).to contain_exactly("g1", "g2")
      end

      it "powers the // operator" do
        ast = Moxml::XPath::Parser.parse("//grandchild")
        proc = Moxml::XPath::Compiler.compile_with_cache(ast)
        result = proc.call(doc)

        expect(result.size).to eq(2)
      end
    end

    describe "attribute axis (enables @)" do
      let(:attr_doc) do
        xml = <<~XML
          <root>
            <item id="1" name="first" type="A"/>
            <item id="2" name="second" type="B"/>
          </root>
        XML
        context.parse(xml)
      end

      it "selects specific attribute" do
        ast = Moxml::XPath::Parser.parse("/root/item/attribute::id")
        proc = Moxml::XPath::Compiler.compile_with_cache(ast)
        result = proc.call(attr_doc)

        expect(result.size).to eq(2)
        expect(result.map(&:value)).to contain_exactly("1", "2")
      end

      it "selects all attributes with wildcard" do
        ast = Moxml::XPath::Parser.parse("/root/item/attribute::*")
        proc = Moxml::XPath::Compiler.compile_with_cache(ast)
        result = proc.call(attr_doc)

        # 2 items × 3 attributes each = 6
        expect(result.size).to eq(6)
      end

      it "powers the @ operator" do
        ast = Moxml::XPath::Parser.parse("/root/item/@name")
        proc = Moxml::XPath::Compiler.compile_with_cache(ast)
        result = proc.call(attr_doc)

        expect(result.size).to eq(2)
        expect(result.map(&:value)).to contain_exactly("first", "second")
      end
    end

    describe "attribute axis with namespaces" do
      let(:ns_doc) do
        xml = <<~XML
          <root xmlns:p="http://x.org" xmlns:q="http://x.org">
            <item q:type="namespaced" type="bare" other="o"/>
          </root>
        XML
        context.parse(xml)
      end

      def select(expression, namespaces = nil)
        ast = Moxml::XPath::Parser.parse(expression)
        proc = Moxml::XPath::Compiler.compile_with_cache(ast,
                                                         namespaces: namespaces)
        proc.call(ns_doc).map(&:value)
      end

      it "matches bare names against no-namespace attributes only" do
        expect(select("/root/item/@type")).to eq(["bare"])
      end

      it "matches prefixed names by namespace URI, not by prefix spelling" do
        expect(select("/root/item/@p:type")).to eq(["namespaced"])
        expect(select("/root/item/@q:type")).to eq(["namespaced"])
      end

      it "matches any local name within a prefix's namespace" do
        expect(select("/root/item/@q:*")).to eq(["namespaced"])
      end

      it "matches nothing for an undeclared prefix" do
        expect(select("/root/item/@z:type")).to be_empty
      end

      it "prefers context prefix mappings over document declarations" do
        expect(select("/root/item/@p:type", "p" => "http://other.org"))
          .to be_empty
        expect(select("/root/item/@zzz:type", "zzz" => "http://x.org"))
          .to eq(["namespaced"])
      end
    end

    describe "ancestor and sibling axes" do
      let(:family) do
        context.parse("<root><parent id='p1'><b id='1'/><b id='2'/><c/><d/></parent></root>")
      end

      def select(expression, node = family)
        ast = Moxml::XPath::Parser.parse(expression)
        proc = Moxml::XPath::Compiler.compile_with_cache(ast)
        proc.call(node).map(&:name)
      end

      it "selects ancestors with ancestor::" do
        expect(select("//c/ancestor::*")).to eq(%w[root parent])
      end

      it "includes the context node with ancestor-or-self::" do
        expect(select("//c/ancestor-or-self::*")).to eq(%w[root parent c])
      end

      it "selects following siblings" do
        expect(select("//c/following-sibling::*")).to eq(%w[d])
        expect(select("//b[@id='1']/following-sibling::b")).to eq(%w[b])
        expect(select("//b[@id='1']/following-sibling::*").size).to eq(3)
      end

      it "selects preceding siblings" do
        expect(select("//c/preceding-sibling::*")).to eq(%w[b b])
      end

      it "resolves the bare parent step and steps after it" do
        expect(select("//c/..")).to eq(%w[parent])
        expect(select("//c/../*").size).to eq(4)
      end

      it "raises a clear error for unimplemented axes" do
        expect { select("//c/following::*") }
          .to raise_error(Moxml::XPath::Error, /not supported/)
      end
    end

    describe "descendant-or-self shorthand from an element" do
      it "selects descendants with .//step" do
        ast = Moxml::XPath::Parser.parse(".//grandchild")
        proc = Moxml::XPath::Compiler.compile_with_cache(ast)
        result = proc.call(doc.root.children.find(&:element?))

        expect(result.map { |n| n.attribute("id").value })
          .to contain_exactly("g1", "g2")
      end
    end

    describe "node type tests as steps" do
      it "selects text nodes with text()" do
        ast = Moxml::XPath::Parser.parse("//grandchild/text()")
        proc = Moxml::XPath::Compiler.compile_with_cache(ast)
        result = proc.call(doc)

        expect(result.map(&:content)).to contain_exactly("text1", "text2")
      end

      it "selects comments with comment()" do
        commented = context.parse("<root><!-- c1 --><a/><!-- c2 --></root>")
        ast = Moxml::XPath::Parser.parse("//comment()")
        proc = Moxml::XPath::Compiler.compile_with_cache(ast)
        result = proc.call(commented)

        expect(result.map(&:content)).to contain_exactly(" c1 ", " c2 ")
      end
    end

    describe "descendant axis" do
      it "finds descendants without self" do
        ast = Moxml::XPath::Parser.parse("/root/descendant::child")
        proc = Moxml::XPath::Compiler.compile_with_cache(ast)
        result = proc.call(doc)

        expect(result.size).to eq(2)
        expect(result.map do |n|
          n.attribute("id").value
        end).to contain_exactly("c1", "c2")
      end

      it "does not include context node" do
        ast = Moxml::XPath::Parser.parse("/root/parent/descendant::parent")
        proc = Moxml::XPath::Compiler.compile_with_cache(ast)
        result = proc.call(doc)

        # Should not find parent itself, only descendants named parent
        expect(result).to be_empty
      end

      it "finds all descendants at any depth" do
        ast = Moxml::XPath::Parser.parse("/root/descendant::*")
        proc = Moxml::XPath::Compiler.compile_with_cache(ast)
        result = proc.call(doc)

        # parent + 2 children + 2 grandchildren = 5
        expect(result.size).to eq(5)
      end
    end
  end

  describe "Axis + Predicate Combinations" do
    let(:book_doc) do
      xml = <<~XML
        <library>
          <book price="10" category="fiction">
            <title>Book A</title>
          </book>
          <book price="20" category="tech">
            <title>Book B</title>
          </book>
          <book price="15" category="fiction">
            <title>Book C</title>
          </book>
        </library>
      XML
      context.parse(xml)
    end

    it "combines descendant-or-self with element test" do
      ast = Moxml::XPath::Parser.parse("//book")
      proc = Moxml::XPath::Compiler.compile_with_cache(ast)
      result = proc.call(book_doc)

      expect(result.size).to eq(3)
    end

    it "combines attribute axis with wildcards" do
      ast = Moxml::XPath::Parser.parse("//book/@*")
      proc = Moxml::XPath::Compiler.compile_with_cache(ast)
      result = proc.call(book_doc)

      # 3 books × 2 attributes each = 6
      expect(result.size).to eq(6)
    end
  end

  describe "Real-world XPath Patterns" do
    let(:complex_doc) do
      xml = <<~XML
        <catalog>
          <section name="Programming">
            <book id="b1" price="29.99">
              <title lang="en">Ruby Programming</title>
              <author>Matz</author>
            </book>
            <book id="b2" price="39.99">
              <title lang="en">Python Programming</title>
              <author>Guido</author>
            </book>
          </section>
          <section name="Databases">
            <book id="b3" price="49.99">
              <title lang="en">PostgreSQL Essentials</title>
              <author>Expert</author>
            </book>
          </section>
        </catalog>
      XML
      context.parse(xml)
    end

    it "finds all books anywhere //book" do
      ast = Moxml::XPath::Parser.parse("//book")
      proc = Moxml::XPath::Compiler.compile_with_cache(ast)
      result = proc.call(complex_doc)

      expect(result.size).to eq(3)
    end

    it "finds all titles anywhere //title" do
      ast = Moxml::XPath::Parser.parse("//title")
      proc = Moxml::XPath::Compiler.compile_with_cache(ast)
      result = proc.call(complex_doc)

      expect(result.size).to eq(3)
      expect(result.map(&:text)).to include("Ruby Programming",
                                            "Python Programming", "PostgreSQL Essentials")
    end

    it "finds all price attributes //book/@price" do
      ast = Moxml::XPath::Parser.parse("//book/@price")
      proc = Moxml::XPath::Compiler.compile_with_cache(ast)
      result = proc.call(complex_doc)

      expect(result.size).to eq(3)
      expect(result.map(&:value)).to contain_exactly("29.99", "39.99", "49.99")
    end

    it "combines // with specific paths //section/book" do
      ast = Moxml::XPath::Parser.parse("//section/book")
      proc = Moxml::XPath::Compiler.compile_with_cache(ast)
      result = proc.call(complex_doc)

      expect(result.size).to eq(3)
    end
  end
end
