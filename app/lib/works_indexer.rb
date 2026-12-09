# frozen_string_literal: true

require 'faraday_middleware'
require 'traject'
require 'open-uri'

##
# Fetch an RSS feed of works from PDC Describe and index each JSON resource to Solr.
# Approved, withdrawn, and deletion-marker works are indexed.
# none, draft, and awaiting_approval are skipped so incomplete datasets stay out of Discovery.
class WorksIndexer
  # awaiting_approval is harvested as "draft". The raw value is listed in case a feed sends it.
  INCOMPLETE_STATES = %w[none draft awaiting_approval].freeze
  ##
  # See config/pdc_discovery.yml for configuration of the RSS feed that
  # this indexer uses to harvest data from PDC Describe.
  # @param [String] rss_url
  def initialize(rss_url: Rails.configuration.pdc_discovery.pdc_describe_rss)
    @rss_url = rss_url
  end

  ##
  # Load the traject indexing config for PDC Describe JSON resources
  def traject_indexer
    Traject::Indexer::NokogiriIndexer.new.tap do |i|
      i.load_config_file(datacite_indexing_config_path)
    end
  end

  def datacite_indexing_config_path
    pathname = ::Rails.root.join('config', 'traject', "pdc_describe_indexing_config.rb")
    pathname.to_s
  end

  ##
  # Only index if Rails.configuration.pdc_discovery.index_pdc_describe == true
  # See config/pdc_discovery.yml to change this setting for a given environment.
  def index
    if Rails.configuration.pdc_discovery.index_pdc_describe == true
      perform_indexing
    else
      Rails.logger.warn "PDC Describe indexing is not turned on for this environment. See config/pdc_discovery.yml"
    end
  end

  # Converts the JSON payload to XML which is what Traject expects
  # @param [String] json
  # @return [String]
  def prep_for_indexing(json)
    parsed = JSON.parse(json)
    parsed.to_xml
  end

  def index_one(json)
    return if skip_incomplete?(json)

    resource_xml = prep_for_indexing(json)
    traject_indexer.process(resource_xml)
    traject_indexer.complete
  end

  def client
    @client ||= Blacklight.default_index.connection
  end

  def delete!(query:)
    client.delete_by_query(query)
    client.commit
    client.optimize
    client
  end

private

  def rss_http_response
    URI.open(@rss_url)
  end

  def rss_xml_doc
    Nokogiri::XML(rss_http_response)
  end

  def rss_url_nodes
    rss_xml_doc.xpath("//item/url/text()")
  end

  def rss_url_list
    rss_url_nodes.map(&:to_s)
  end

  ##
  # Parse the rss_url, get a JSON resource url for each item, convert it to XML, and pass it to traject
  def perform_indexing
    urls_to_retry = []
    rss_url_list.each do |url|
      process_url(url)
    rescue => ex
      Rails.logger.warn "Indexing: Error importing record from #{url}. Will retry. Exception: #{ex.message}"
      urls_to_retry << url
    end

    # retry an errored urls a second time and send error only if they don't work a second time
    urls_to_retry.each do |url|
      Rails.logger.info "Indexing: Retrying record #{url}."
      process_url(url)
    rescue => ex
      Rails.logger.error "Indexing: Error importing record from #{url}. Retry failed. Exception: #{ex.message}"
      Honeybadger.notify "Error importing record from #{url}. Exception: #{ex.message}"
    end
  end

  def incomplete?(json)
    state = JSON.parse(json)["state"].to_s
    INCOMPLETE_STATES.include?(state)
  end

  def skip_incomplete?(json, url: nil)
    return false unless incomplete?(json)

    source = url ? " from #{url}" : ""
    Rails.logger.info "Indexing: Skipping incomplete work#{source}."
    true
  end

  def process_url(url)
    # Bumping the timeout to 60 seconds because datasets with lots of files (e.g. more than 30K files)
    # can take a while to be read (for example https://pdc-describe-prod.princeton.edu/describe/works/470.json)
    start_read = Time.zone.now
    uri = URI.open(url, open_timeout: 60, read_timeout: 60)
    resource_json = uri.read
    elapsed_read = Time.zone.now - start_read
    return if skip_incomplete?(resource_json, url: url)

    start_index = Time.zone.now
    resource_xml = prep_for_indexing(resource_json)
    traject_indexer.process(resource_xml)
    elapsed_index = Time.zone.now - start_index

    timing_info = "(read: #{format('%.2f', elapsed_read)} s, index: #{format('%.2f', elapsed_index)} s)"
    Rails.logger.info "Indexing: Successfully imported record from #{url}. #{timing_info} "
  end
end
