# frozen_string_literal: true
require 'rails_helper'

describe "Draft works are omitted from Discovery", type: :system, js: true do
  before do
    Blacklight.default_index.connection.delete_by_query('*:*')
    Blacklight.default_index.connection.commit
    Rails.configuration.pdc_discovery.index_pdc_describe = true
    pdc_files = Rails.root.join("spec", "fixtures", "files", "pdc_describe_data", "").entries
                     .reject { |name| [".", "..", "works.rss"].include?(name.to_s) }
    pdc_files.each do |name|
      stub_request(:get, "https://datacommons.princeton.edu/describe/works/#{name}")
        .to_return(status: 200, body: File.open(Rails.root.join("spec/fixtures/files/pdc_describe_data/#{name}")).read, headers: {})
    end
    stub_request(:get, "http://pdc_test_data/works.rss")
      .to_return(status: 200, body: File.open(Rails.root.join("spec", "fixtures", "files", "pdc_describe_data", "works.rss")).read, headers: {})
    indexer = WorksIndexer.new(rss_url: "http://pdc_test_data/works.rss")
    indexer.index
  end

  before do
    load_describe_dataset
  end

  it "does not publish a landing page for draft works" do
    # This DOI (10.80021/t4ef-kr07) is of a Work that is in the draft state
    visit "/catalog/doi-10-80021-t4ef-kr07"
    expect(page).to have_content "We're unable to find the page you're looking for"
    expect(page).not_to have_content "Publication Pending"
    visit "/catalog/doi-10-80021-t4ef-k000"
    expect(page).to have_content "Unknown State"
  end
end
