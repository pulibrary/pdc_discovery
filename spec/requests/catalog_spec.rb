# frozen_string_literal: true
require 'rails_helper'

RSpec.describe "Catalog", type: :request do
  context "when indexing from PDC Describe" do
    context "when two DOI values are present" do
      let(:resource1) { file_fixture("sowing_the_seeds.json").read }
      let(:bitklavier_binaural_json) { file_fixture("bitklavier_binaural.json").read }
      let(:bitklavier_binaural) do
        response_body = bitklavier_binaural_json
        json_response = JSON.parse(response_body)
        json_resource = json_response["resource"]
        json_titles = json_resource["titles"]
        json_title = json_titles.first
        json_title["title"] = "test title"
        json_response.to_json
      end
      let(:doi) { "10.34770/r75s-9j74" }
      let(:ark) { "ark:/88435/dsp015999n653h" }
      let(:document_id) { "doi-10-34770-r75s-9j74" }
      let(:rss_feed) { file_fixture("pdc_describe_feeds/works.rss").read }
      let(:rss_url_string) { "https://pdc-describe-prod.princeton.edu/describe/works.rss" }
      let(:indexer) { WorksIndexer.new(rss_url: rss_url_string) }

      before do
        indexer.delete!(query: "*:*")
        stub_request(:get, "https://pdc-describe-prod.princeton.edu/describe/works.rss")
          .to_return(status: 200, body: rss_feed)
        stub_request(:get, "https://pdc-describe-prod.princeton.edu/describe/works/6.json")
          .to_return(status: 200, body: resource1, headers: {})
        stub_request(:get, "https://pdc-describe-prod.princeton.edu/describe/works/20.json")
          .to_return(status: 200, body: bitklavier_binaural, headers: {})

        indexer.index
      end

      it "defaults to the Solr Documents with 'pdc_describe' within the 'data_source' field" do
        get "/doi/#{doi}"
        expect(response).to redirect_to(solr_document_path(id: document_id))
        follow_redirect!
        expect(response.body).to include("test title")
      end

      it "retrieves Solr Documents using a given ARK" do
        get "/ark/#{ark}"
        expect(response).to redirect_to(solr_document_path(id: document_id))
      end

      describe "#show" do
        it "shows the catalog as JSON" do
          document = SolrDocument.new(id: "doi-10-34770-r75s-9j74")
          get "/catalog/#{document.id}", params: { format: "json" }
          expect(response.status).to eq(200)
        end

        it "shows the catalog as JSON via HTTP ACCEPT header" do
          document = SolrDocument.new(id: "doi-10-34770-r75s-9j74")
          get "/catalog/#{document.id}", headers: { "ACCEPT" => "application/json" }
          expect(response.status).to eq(200)
        end

        it "shows the catalog as XML without raising a DoubleRenderError" do
          document = SolrDocument.new(id: "doi-10-34770-r75s-9j74")
          get "/catalog/#{document.id}", params: { format: "xml" }
          expect(response.status).to eq(200)
        end

        it "shows the catalog as HTML" do
          document = SolrDocument.new(id: "doi-10-34770-r75s-9j74")
          get "/catalog/#{document.id}"
          expect(response.status).to eq(200)
        end
      end

      describe "#bibtex" do
        it "returns citations" do
          document = SolrDocument.new(id: "doi-10-34770-r75s-9j74")
          get "/catalog/#{document.id}/bibtex", params: { id: document.id }
          expect(response.status).to eq(200)
        end
      end
    end
  end

  context "when a connection error is encountered while trying to access the Solr endpoint" do
    let(:document_id) { "84912" }
    let(:repository) { instance_double(Blacklight::Solr::Repository) }
    let(:repository2) { instance_double(Blacklight::Solr::Repository) }
    let(:search_service) { instance_double(Blacklight::SearchService) }
    let(:search_service2) { instance_double(Blacklight::SearchService) }
    let(:ping) { true }

    before do
      allow(search_service2).to receive(:fetch).and_return(nil)
      allow(repository2).to receive(:ping).and_return(ping)
      allow(repository2).to receive(:search).and_return(nil)
      allow(search_service2).to receive(:repository).and_return(repository2)

      allow(repository).to receive(:ping).and_return(ping)
      allow(search_service).to receive(:repository).and_return(repository)

      allow(Blacklight::SearchService).to receive(:new).and_return(search_service, search_service2)
    end

    context "when Solr is not at all accessible for the Blacklight client" do
      let(:ping) { false }

      before do
        allow(search_service).to receive(:fetch).and_raise(Blacklight::Exceptions::ECONNREFUSED)
        get "/catalog/#{document_id}"
      end

      it "responds with an error view" do
        expect(response).to redirect_to("/errors/network_error")
      end
    end

    context "when Solr is not at all accessible for the RSolr client" do
      let(:ping) { false }
      let(:uri) { instance_double(URI::HTTP) }
      let(:request) { double(Net::HTTPRequest) }

      before do
        allow(uri).to receive(:user)
        allow(uri).to receive(:password)
        allow(uri).to receive(:dup).and_return(uri)
        allow(request).to receive(:[]).with(:uri).and_return(uri)
        allow(request).to receive(:[]=)
        allow(request).to receive(:get?)
        allow(search_service).to receive(:fetch).and_raise(RSolr::Error::ConnectionRefused, request)
        get "/catalog/#{document_id}"
      end

      it "responds with an error view" do
        expect(response).to redirect_to("/errors/network_error")
      end
    end

    context "when Solr is accessible" do
      let(:document) { SolrDocument.new(id: document_id) }

      before do
        allow(search_service).to receive(:fetch).and_raise(Blacklight::Exceptions::ECONNREFUSED)
        allow(search_service).to receive(:fetch).and_return(document)
        get "/catalog/#{document_id}"
      end

      it "retrieves Solr Documents using a given DOI" do
        expect(response.status).to eq(200)
      end
    end
  end

  context "with datasets in different states" do
    before do
      load_describe_dataset
    end

    it "renders approved works normally as HTML" do
      get "/catalog/doi-10-34770-r75s-9j74" # sowing the seeds (approved)
      expect(response.status).to eq(200)
    end

    it "does not render an incomplete draft work" do
      get "/catalog/doi-10-80021-t4ef-kr07" # draft work
      expect(response).to redirect_to("/errors/not_found")
    end

    it "does not resolve a DOI for an incomplete draft work" do
      get "/doi/10.80021/t4ef-kr07"
      expect(response).to redirect_to("/errors/not_found")
    end

    it "hides incomplete works that are still in Solr" do
      %w[draft none awaiting_approval].each do |state|
        document_id = "doi-10-80021-stale-#{state}"
        Blacklight.default_index.connection.add({ id: document_id, state_ssi: state })
        Blacklight.default_index.connection.commit
        get "/catalog/#{document_id}"
        expect(response).to redirect_to("/errors/not_found")
      end
    end

    it "renders withdrawn works as HTML without double render" do
      get "/catalog/doi-10-80021-bsdz-he25" # withdrawn work
      expect(response.status).to eq(200)
    end

    it "renders blank/unknown state works as HTML without double render" do
      get "/catalog/doi-10-80021-t4ef-k000" # blank work
      expect(response.status).to eq(200)
    end

    it "filters catalog results by year published range" do
      get "/catalog", params: { range: { year_available_itsi: { begin: "2022", end: "2022" } } }
      expect(response).to have_http_status(:ok)
      body = response.body.to_s
      expect(body).to include("Year Published")
      expect(body).to include('data-blrl-single="2022"')
    end
  end
end
