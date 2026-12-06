# frozen_string_literal: true

# The model-coverage matrix (TODO.sota/01, TODO.sota/07): every face
# family of the processing model mapped to the normative section it
# cites, the pin that enforces it, and per-adapter dispositions
# (registered divergence or named loud error). One source of truth for
# the audit, the model-document pin lists, and the published coverage
# page.
module ModelCoverage
  MODEL_COVERAGE_MATRIX = {
    "document order and children listing" => {
      section: "Document order and traversal",
      pin: "spec/consistency/adapter_parity_spec.rb",
    },
    "document order of mixed node-sets" => {
      section: "Document order and traversal",
      pin: "spec/consistency/xpath_idioms_spec.rb",
    },
    "name resolution" => {
      section: "Names and namespaces",
      pin: "spec/consistency/xpath_idioms_spec.rb",
    },
    "namespace resolution and bindings normalization" => {
      section: "Names and namespaces",
      pin: "spec/consistency/xpath_idioms_spec.rb",
    },
    "namespace declaration writes" => {
      section: "Names and namespaces",
      pin: "spec/consistency/namespace_declarations_spec.rb",
    },
    "namespace declaration removal" => {
      section: "Names and namespaces",
      pin: "spec/consistency/namespace_declarations_spec.rb",
      loud: { nokogiri: "Moxml::NotImplementedError",
              libxml: "Moxml::NotImplementedError" },
    },
    "default declaration reach" => {
      section: "Names and namespaces",
      pin: "spec/consistency/namespace_declarations_spec.rb",
      exempt: { oga: "D-26" },
    },
    "attribute access" => {
      section: "Access semantics",
      pin: "spec/moxml/attribute_resolver_spec.rb",
    },
    "text/content/raw_content" => {
      section: "Access semantics",
      pin: "spec/moxml/text_spec.rb",
    },
    "parsing modes and diagnostics" => {
      section: "Parsing",
      pin: "spec/moxml/document_parse_diagnostics_spec.rb",
    },
    "EOL normalization" => {
      section: "Parsing",
      pin: "spec/consistency/eol_normalization_spec.rb",
      exempt: { oga: "D-02", ox: "D-03" },
    },
    "entity modes" => {
      section: "Parsing",
      pin: "spec/moxml/entity_spec.rb",
    },
    "document base URI" => {
      section: "Parsing",
      pin: "spec/consistency/base_uri_spec.rb",
    },
    "XPath evaluation and declared idioms" => {
      section: "XPath evaluation",
      pin: "spec/consistency/xpath_idioms_spec.rb",
    },
    "serialization shapes (xml/html/xhtml)" => {
      section: "Serialization",
      pin: "spec/moxml/xhtml_output_spec.rb",
    },
    "indentation knobs" => {
      section: "Serialization",
      pin: "spec/moxml/to_html_spec.rb",
      exempt: { oga: "D-09", ox: "D-09", headed_ox: "D-09",
                libxml: "D-09", leptris: "D-09" },
    },
    "canonicalization" => {
      section: "Canonicalization",
      pin: "spec/moxml/c14n/adapter_delegation_spec.rb",
      exempt: { ox: "D-05", headed_ox: "D-05" },
    },
    "XSLT" => {
      section: "XSLT",
      pin: "spec/consistency/xslt_spec.rb",
      loud: { oga: "Moxml::NotImplementedError",
              ox: "Moxml::NotImplementedError",
              headed_ox: "Moxml::NotImplementedError",
              rexml: "Moxml::NotImplementedError",
              libxml: "Moxml::NotImplementedError" },
    },
    "SAX" => {
      section: "SAX",
      pin: "spec/moxml/sax_spec.rb",
    },
    "materialization" => {
      section: "Materialization",
      pin: "spec/moxml/plan_conformance_spec.rb",
    },
    "validation" => {
      section: "Validation",
      pin: "spec/moxml/xsd_spec.rb",
    },
    "validation under-detections" => {
      section: "Validation",
      pin: "spec/moxml/xsd_underdetection_spec.rb",
    },
    "validation version reporting" => {
      section: "Validation",
      pin: "spec/moxml/xsd_version_spec.rb",
    },
    "validation engine metadata" => {
      section: "Validation",
      pin: "spec/moxml/xsd_engine_meta_spec.rb",
    },
    "validation regex dismissal" => {
      section: "Validation",
      pin: "spec/moxml/xsd_regex_spec.rb",
    },
    "validation builtin lexical table" => {
      section: "Validation",
      pin: "spec/moxml/xsd_builtin_lexical_spec.rb",
    },
    "validation schema sets" => {
      section: "Validation",
      pin: "spec/moxml/xsd_set_spec.rb",
    },
    "validation substitution dismissal" => {
      section: "Validation",
      pin: "spec/moxml/xsd_substitution_spec.rb",
    },
    "loud capability contracts" => {
      section: "Errors and loud degradation",
      pin: "spec/consistency/loud_degradation_spec.rb",
    },
    "engine capability report" => {
      section: "Errors and loud degradation",
      pin: "spec/moxml/adapter_capabilities_spec.rb",
    },
  }.freeze

  # Normative sections that are not face families (meta/apparatus).
  MODEL_COVERAGE_NON_FACE = [
    "Status and precedence",
    "Mission and invariant",
    "Object model",
    "The data plane (row contracts)",
    "Performance: a declared, non-semantic channel",
  ].freeze

  MODEL_COVERAGE_ADAPTERS = %i[nokogiri oga rexml ox headed_ox libxml leptris].freeze

  module_function

  def families
    MODEL_COVERAGE_MATRIX.keys
  end

  def sections
    MODEL_COVERAGE_MATRIX.values.map { |cell| cell[:section] }.uniq
  end

  def pins_for(section)
    MODEL_COVERAGE_MATRIX.values.select { |cell| cell[:section] == section }
      .filter_map { |cell| cell[:pin] }.uniq.sort
  end

  def disposition(family, adapter)
    cell = MODEL_COVERAGE_MATRIX.fetch(family)
    if (id = (cell[:exempt] || {})[adapter])
      [:specd, id]
    elsif (error = (cell[:loud] || {})[adapter])
      [:loud, error]
    else
      [:equivalent, nil]
    end
  end

  def cell_text(family, adapter)
    kind, detail = disposition(family, adapter)
    case kind
    when :specd then detail
    when :loud then "loud (#{detail.split('::').last})"
    else "equivalent"
    end
  end

  # The published page block, deterministic (no clock, no engine
  # versions): the page is a view of the committed matrix and register,
  # so a data change without regeneration fails CI.
  def render_page_block
    lines = []
    lines << "Generated by `bundle exec rake docs:coverage` from the " \
             "coverage matrix and the divergence register. Do not edit " \
             "by hand: `spec/consistency/published_docs_spec.rb` fails " \
             "when this block is stale."
    lines << ""
    lines << %([cols="4#{',1' * MODEL_COVERAGE_ADAPTERS.size}",options="header"])
    lines << "|==="
    lines << "| Face family | " \
             "#{MODEL_COVERAGE_ADAPTERS.map { |adapter| adapter.to_s.tr('_', ' ') }.join(' | ')}"
    families.each do |family|
      lines << "| #{family} | " \
               "#{MODEL_COVERAGE_ADAPTERS.map { |adapter| cell_text(family, adapter) }.join(' | ')}"
    end
    lines << "|==="
    lines << ""
    lines << "*equivalent* — all adapters answer the same observable " \
             "result. *loud (...)* — the adapter raises the named error " \
             "for that face. *D-NN* — a registered divergence in " \
             "link:divergences.html[the register], with its rationale. " \
             "Every cell cites a pin; see the processing model's " \
             "`Pins::` line for the enforcing specs."
    lines.join("\n")
  end
end
