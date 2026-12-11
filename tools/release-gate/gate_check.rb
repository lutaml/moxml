# frozen_string_literal: true

# The release gate (docs/release-gate.adoc): positive content assertions
# against the PUBLISHED moxml gem, run from a Gemfile that resolves it.
#
#   bundle exec ruby tools/release-gate/gate_check.rb 0.6.47
#
# Version-agnostic by design: the leptris floor is read from the loaded
# adapter's own MINIMUM_BINDING_VERSION, so a floor bump needs no edit
# here. Baseline the script against the PREVIOUS published gem first —
# a post-release PASS only means something if the old gem is known to
# miss the new assertions.
#
# Every assertion is positive: the artifact must be SHOWN to carry the
# behaviour, not merely fail to reject it.

require "moxml"

version = ARGV[0] or abort "usage: gate_check.rb VERSION"
fails = []
check = lambda do |label, ok, detail = nil|
  puts "#{ok ? 'ok  ' : 'FAIL'} #{label}#{" — #{detail.inspect}" if !ok && detail}"
  fails << label unless ok
end
rescue_of = lambda do |klass, &blk|
  blk.call
  nil
rescue klass => e
  e
end
attempt = lambda do |klass, &blk|
  [:ok, blk.call]
rescue klass => e
  [:raised, e]
end

spec = Gem.loaded_specs["moxml"]
check.("gem version #{version}", spec.version.to_s == version, spec.version.to_s)
loaded_from = Moxml.method(:new).source_location[0]
check.("loaded from the installed gem, not a repo path",
       loaded_from.start_with?(spec.full_gem_path), loaded_from)
check.("Moxml::VERSION", version == Moxml::VERSION, Moxml::VERSION)

# #669 — the gemspec declares rexml (the XSD layer lazily requires it;
# Ruby 4 no longer bundles it).
runtime_deps = spec.runtime_dependencies.map(&:name)
check.("gemspec declares rexml as a runtime dependency (#669)",
       runtime_deps.include?("rexml"), runtime_deps)

lept = Moxml.new(:leptris)
floor = lept.config.adapter::MINIMUM_BINDING_VERSION
check.("leptris floor read from the adapter", floor.to_s.match?(/\A1\.\d+\.\d+\.\d+\z/), floor)
check.("leptris gem resolved at or above the adapter's floor",
       Gem::Version.new(Gem.loaded_specs["leptris"].version) >= Gem::Version.new(floor),
       Gem.loaded_specs["leptris"]&.version&.to_s)

DOC_URI = "https://example.org/dir/doc.xml"
UD = "http://ud.org/"
UD_PAIR = [UD, UD].freeze

# 0.6.37 — document base URI (model §Parsing).
ldoc = lept.parse('<r xml:base="sub/"><a/></r>', base_uri: DOC_URI)
check.("leptris Document#base_uri / #url", ldoc.base_uri == DOC_URI && ldoc.url == DOC_URI, ldoc.base_uri)
check.("leptris base-uri() is xml:base-aware",
       ldoc.at_xpath("base-uri(//a)").to_s == "https://example.org/dir/sub/",
       ldoc.at_xpath("base-uri(//a)").to_s)
check.("leptris document-uri(/)", ldoc.at_xpath("document-uri(/)").to_s == DOC_URI,
       ldoc.at_xpath("document-uri(/)").to_s)
noko = Moxml.new(:nokogiri)
ndoc = noko.parse("<r><a/></r>", base_uri: DOC_URI)
check.("nokogiri Document#base_uri / #url", ndoc.base_uri == DOC_URI && ndoc.url == DOC_URI, ndoc.base_uri)
err = rescue_of.(Moxml::XPathError) { ndoc.root.xpath("base-uri(.)") }
check.("nokogiri base-uri() names the unsupported function (never an empty answer)",
       err.is_a?(Moxml::XPathError) && err.message.include?("base-uri"), err)

# 0.6.39 — Context#release / Context#for_document (#648).
child = noko.for_document
check.("Context#for_document mints a distinct context sharing the adapter",
       child.is_a?(Moxml::Context) && !child.equal?(noko) && child.config.adapter == noko.config.adapter,
       child.class)
check.("Context#release answers self", noko.release.equal?(noko), noko.release.class)
d1 = noko.parse("<r><a/></r>")
w1 = d1.root
noko.release
check.("Context#release keeps live wrappers working",
       w1.name == "r" && noko.parse("<r><a/></r>").root.name == "r", w1.name)

# 0.6.43 — with_config restores the class-level default (#663).
stored_before = Moxml::Config.stored_default_adapter
effective_before = Moxml::Config.default_adapter
Moxml.with_config do
  Moxml.configure { |config| config.default_adapter = :oga }
end
check.("Moxml.with_config restores the class-level default adapter (#663)",
       Moxml::Config.default_adapter == effective_before &&
       Moxml::Config.stored_default_adapter == stored_before,
       [Moxml::Config.default_adapter, effective_before, stored_before])

# serialization, builder, loud XSLT.
check.("serialization keeps the document shape",
       noko.parse("<r><a x='1'/></r>").to_xml.include?('<a x="1"></a>'),
       noko.parse("<r><a x='1'/></r>").to_xml)
built = lept.build { root { a(b: "1") { text "t" } } }
check.("builder produces the tree", built.root.children.first.name == "a" &&
       built.root.children.first["b"] == "1" && built.root.children.first.text.strip == "t",
       built.to_xml)
err = rescue_of.(Moxml::NotImplementedError) do
  Moxml.new(:rexml).xslt('<xsl:stylesheet xmlns:xsl="http://www.w3.org/1999/XSL/Transform" version="1.0"/>')
end
check.("XSLT on rexml is a named NotImplementedError", err.is_a?(Moxml::NotImplementedError), err)

# 0.6.40 — the declaration rule (#653/#654), runtime removal (#657),
# default-declaration reach (#655).
ADAPTERS = %i[leptris nokogiri oga rexml ox libxml].freeze
NO_REMOVAL_FACE = %i[nokogiri libxml].freeze
EMPTY_DEFAULT_UNDECLARES = %i[oga ox].freeze
available = lambda do |name|
  Moxml.new(name)
  true
rescue Moxml::Error
  puts "SKIP #{name}: adapter not loadable in this bundle"
  false
end
LOADABLE = ADAPTERS.select { |name| available.(name) }.freeze
LOADABLE.each do |name|
  c = Moxml.new(name)
  root = c.parse("<r><a/></r>").root
  root["xmlns:p"] = "http://p.org/"
  decls = root.namespace_definitions.map { |ns| [ns.prefix, ns.uri] }
  check.("#{name}: xmlns:p through the attribute face is a declaration",
         decls.include?(["p", "http://p.org/"]) && root["xmlns:p"].nil? &&
         root.to_xml.include?('xmlns:p="http://p.org/"') && !root.attribute_pairs.map(&:first).include?("xmlns:p"),
         [decls, root.to_xml])
  e = rescue_of.(Moxml::NamespaceError) { root["xmlns:p"] = "http://other.org/" }
  check.("#{name}: a different URI over a declared prefix raises NamespaceError",
         e.is_a?(Moxml::NamespaceError) && e.prefix == "p" && e.uri == "http://other.org/" &&
         e.element.equal?(root), e)
  e2 = rescue_of.(Moxml::NamespaceError) { root.add_namespace("p", "http://p.org/") }
  check.("#{name}: re-declaring the same URI is a no-op",
         e2.nil? && root.to_xml.scan("xmlns:p=").size == 1, root.to_xml)
  kind, outcome = attempt.(StandardError) { root.remove_namespace("p") }
  if NO_REMOVAL_FACE.include?(name)
    check.("#{name}: removing a declaration names the missing face",
           kind == :raised && outcome.is_a?(Moxml::NotImplementedError) && outcome.feature == "remove_namespace_definition", outcome)
  else
    check.("#{name}: remove_namespace takes the declaration away",
           kind == :ok && outcome.equal?(root) && root.namespace_definitions.empty? && !root.to_xml.include?("xmlns:p"), [kind, outcome, root.to_xml])
  end
  e3 = rescue_of.(Moxml::NamespaceError) { root["xmlns"] = "http://d.org/" }
  check.("#{name}: a fresh default declaration through the attribute face",
         e3.nil? && root.namespace_definitions.any? { |ns| ns.prefix.nil? && ns.uri == "http://d.org/" },
         e3 || root.to_xml)
  unless NO_REMOVAL_FACE.include?(name)
    kind2, outcome2 = attempt.(StandardError) { root.remove_namespace(nil) }
    check.("#{name}: a runtime default declaration is removed out of the listings AND the serialized form",
           kind2 == :ok && outcome2.equal?(root) && root.namespace_definitions.empty? && !root.to_xml.include?("xmlns="),
           [kind2, outcome2.class, root.namespace_definitions.map(&:prefix), root.to_xml])
  end
end

(LOADABLE & NO_REMOVAL_FACE).each do |name|
  c = Moxml.new(name)
  root = c.parse('<r><a><b/></a><i xmlns="http://other.org/"><c/></i></r>').root
  root.add_namespace(nil, "http://ud.org/")
  local = ->(path) { path.gsub(/[a-z]+/) { |n| "*[local-name()='#{n}']" } }
  a = root.at_xpath(local.call("a"))
  b = root.at_xpath(local.call("a/b"))
  island = root.at_xpath(local.call("i/c"))
  reads = [a.namespace&.uri, b.namespace&.uri]
  native_uris = [a.xpath("namespace-uri(.)").to_s, b.xpath("namespace-uri(.)").to_s]
  check.("#{name}: the default declaration reaches existing unprefixed descendants (read + native XPath)",
         reads == UD_PAIR && native_uris == UD_PAIR, [reads, native_uris])
  check.("#{name}: a descendant's own default declaration wins",
         island.namespace&.uri == "http://other.org/" && island.xpath("namespace-uri(.)").to_s == "http://other.org/",
         [island.namespace&.uri, island.xpath("namespace-uri(.)").to_s])
  check.("#{name}: the serialized root carries the declaration",
         root.to_xml[/^<r[^>]*>/] == '<r xmlns="http://ud.org/">', root.to_xml)
end
(LOADABLE & EMPTY_DEFAULT_UNDECLARES).each do |name|
  c = Moxml.new(name)
  d = c.parse('<r xmlns="http://d.org/"><u xmlns=""><d/></u></r>').root
    .at_xpath("*[local-name()='u']/*[local-name()='d']")
  check.("#{name}: an empty default declaration leaves no namespace", d.namespace.nil?, d.namespace&.uri)
end

# 0.6.46 — #669 end to end: a finding-bearing validation reaches the XSD
# layer's REXML composition walk and reports its findings (no LoadError).
require "tmpdir"
Dir.mktmpdir do |dir|
  File.write(File.join(dir, "schema.xsd"), <<~XSD)
    <?xml version="1.0" encoding="UTF-8"?>
    <xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema" elementFormDefault="qualified">
      <xs:element name="note">
        <xs:complexType><xs:sequence>
          <xs:element name="to" type="xs:string"/>
          <xs:element name="from" type="xs:string"/>
        </xs:sequence></xs:complexType>
      </xs:element>
    </xs:schema>
  XSD
  File.write(File.join(dir, "doc.xml"), <<~XML)
    <?xml version="1.0" encoding="UTF-8"?>
    <note><to>Ada</to><unexpected>not in the schema</unexpected></note>
  XML
  c = Moxml.new(:nokogiri)
  kind, result = attempt.(LoadError) do
    schema = c.xsd_file(File.join(dir, "schema.xsd"))
    schema.validate(c.parse(File.read(File.join(dir, "doc.xml")))).map(&:message)
  end
  check.("#669: a finding-bearing XSD validation reports findings (REXML reached, no LoadError)",
         kind == :ok && result.any? { |m| m.include?("unexpected") },
         [kind, result])
end

puts
if fails.empty?
  puts "GATE PASS — moxml #{version}"
else
  puts "GATE FAIL (#{fails.size}): #{fails.join(' | ')}"
  exit 1
end
