require 'rails_helper'
require 'huginn_agent/spec_helper'

describe Agents::AutomatioAgent do
  let(:api) { 'https://automatio.ai/api/v1' }
  let(:job) { '95ec2b5c-96ec-5576-8cc8-386ee6c1bb88' }
  let(:options) { { 'goal' => 'Summarize {{ url }}' } }
  let(:agent) do
    described_class.new(name: 'Automatio', options: described_class.new.default_options.merge('api_key' => 'test-key').merge(options)).tap do |agent|
      agent.user = users(:bob)
      agent.save!
    end
  end
  let(:event) do
    Event.new(payload: { 'url' => 'https://example.com', 'title' => 'Page' }).tap do |event|
      event.agent = agents(:bob_weather_agent)
      event.save!
    end
  end

  def json(status, body)
    { status:, body: body.to_json, headers: { 'Content-Type' => 'application/json' } }
  end

  def start_stub(status = 202, body = { jobId: job, status: 'running' })
    stub_request(:post, "#{api}/agent").to_return(json(status, body))
  end

  def task_stub(body)
    stub_request(:get, "#{api}/agent/#{job}").to_return(json(200, { jobId: job, creditsSpent: 10 }.merge(body)))
  end

  describe 'validation' do
    it 'accepts the default options' do
      expect(agent).to be_valid
    end

    {
      { 'api_key' => '' } => /api_key/,
      { 'operation' => 'dance' } => /operation/,
      { 'goal' => '' } => /goal/,
      { 'operation' => 'search_web' } => /query/,
      { 'operation' => 'read_page' } => /url/,
      { 'operation' => 'take_screenshot' } => /url/,
      { 'start_every_hours' => '-1' } => /start_every_hours/,
      { 'merge' => 'maybe' } => /merge/,
      { 'expected_update_period_in_days' => '' } => /expected_update_period_in_days/,
    }.each do |change, message|
      it "refuses #{change}" do
        agent.options = agent.options.merge(change)
        expect(agent).not_to be_valid
        expect(agent.errors.full_messages.join).to match(message)
      end
    end
  end

  describe 'run_task' do
    it 'starts a task with the values of the event, waits for it and makes one event' do
      start = start_stub.with(
        body: { goal: 'Summarize https://example.com', idempotencyKey: "huginn-#{agent.id}-event-#{event.id}" },
        headers: { 'Authorization' => 'Bearer test-key' }
      )
      expect { agent.receive([event]) }.not_to(change { agent.events.count })
      expect(start).to have_been_requested.once

      task_stub(status: 'running', result: nil)
      expect { agent.check }.not_to(change { agent.events.count })

      task_stub(status: 'completed', result: 'Short.')
      expect { agent.check }.to change { agent.events.count }.by(1)
      expect(agent.events.last.payload).to eq(
        'operation' => 'run_task', 'job_id' => job, 'status' => 'completed', 'result' => 'Short.',
        'question' => nil, 'credits_spent' => 10
      )
      expect { agent.check }.not_to(change { agent.events.count })
      expect(start).to have_been_requested.once
    end

    it 'passes on the question of the agent' do
      start_stub
      agent.receive([event])
      task_stub(status: 'awaiting_input', awaitingInput: { kind: 'question', input: 'Which page?' })
      agent.check
      expect(agent.events.last.payload).to include('status' => 'awaiting_input', 'question' => 'Which page?')
    end

    it 'sends a request again with the same key when the service is busy' do
      start = stub_request(:post, "#{api}/agent")
              .to_return(json(503, { error: 'Busy' })).then.to_timeout
              .then.to_return(json(202, { jobId: job, status: 'running' }))
      task_stub(status: 'running')
      agent.receive([event])
      2.times { agent.check }
      expect(start.with { |r| JSON.parse(r.body)['idempotencyKey'] == "huginn-#{agent.id}-event-#{event.id}" })
        .to have_been_requested.times(3)
      expect(agent.memory['requests']).to be_empty
      expect(agent.memory['tasks'].size).to eq(1)
    end

    it 'gives up after five attempts and says so' do
      start = start_stub(500, { error: 'Broken' })
      agent.receive([event])
      6.times { agent.check }
      expect(start).to have_been_requested.times(5)
      expect(agent.logs.where(level: 4).last.message).to match(/Broken.*Given up after 5 attempts/)
    end

    it 'does not repeat a refused request and logs the message of Automatio' do
      start = start_stub(402, { error: 'Not enough credits' })
      agent.receive([event])
      agent.check
      expect(start).to have_been_requested.once
      expect(agent.logs.where(level: 4).last.message).to eq('run_task: Not enough credits')
      expect(agent.logs.where(level: 4).last.inbound_event).to eq(event)
    end

    it 'keeps a running task when one look at it fails' do
      start_stub
      agent.receive([event])
      stub_request(:get, "#{api}/agent/#{job}").to_timeout
      agent.check
      expect(agent.memory['tasks'].size).to eq(1)
    end

    context 'with merge' do
      let(:options) { { 'goal' => 'Summarize {{ url }}', 'merge' => 'true' } }

      it 'adds the result to the incoming event' do
        start_stub
        agent.receive([event])
        task_stub(status: 'completed', result: 'Short.')
        agent.check
        expect(agent.events.last.payload).to include('title' => 'Page', 'url' => 'https://example.com', 'result' => 'Short.')
      end
    end

    context 'with an empty goal after Liquid' do
      let(:options) { { 'goal' => '{{ missing }}' } }

      it 'sends nothing and logs an error' do
        agent.receive([event])
        expect(agent.logs.where(level: 4).last.message).to eq('run_task: goal is empty')
      end
    end

    context 'with start_every_hours' do
      let(:options) { { 'goal' => 'Look at the news', 'start_every_hours' => '24' } }

      it 'starts one task a day' do
        start = start_stub
        task_stub(status: 'completed', result: 'News.')
        agent.check
        agent.check
        expect(start).to have_been_requested.once
        travel_to(25.hours.from_now) { agent.check }
        expect(start).to have_been_requested.twice
      end
    end
  end

  describe 'search_web' do
    let(:options) { { 'operation' => 'search_web', 'query' => '{{ title }}', 'country' => 'at' } }

    it 'makes an event with the results' do
      stub_request(:post, "#{api}/tools/web_search").with(body: { query: 'Page', country: 'at' }).to_return(
        json(200, { success: true, data: { results: [{ title: 'A', url: 'https://a.example', description: 'B', content: '' }] } })
      )
      agent.receive([event])
      expect(agent.events.last.payload).to eq(
        'operation' => 'search_web', 'query' => 'Page',
        'results' => [{ 'title' => 'A', 'url' => 'https://a.example', 'description' => 'B' }]
      )
    end
  end

  describe 'read_page' do
    let(:options) { { 'operation' => 'read_page', 'url' => '{{ url }}' } }

    it 'makes an event with the text' do
      stub_request(:post, "#{api}/tools/web_read_url").with(body: { url: 'https://example.com' }).to_return(
        json(200, { success: true, data: { url: 'https://example.com/', title: 'Example', content: 'Text' } })
      )
      agent.receive([event])
      expect(agent.events.last.payload).to eq(
        'operation' => 'read_page', 'url' => 'https://example.com/', 'title' => 'Example', 'content' => 'Text'
      )
    end
  end

  describe 'take_screenshot' do
    let(:options) { { 'operation' => 'take_screenshot', 'url' => '{{ url }}', 'device' => 'mobile', 'full_page' => 'true' } }

    it 'makes an event with the address of the picture' do
      stub_request(:post, "#{api}/tools/web_screenshot")
        .with(body: { url: 'https://example.com', device: 'mobile', fullPage: true }).to_return(
          json(200, { success: true, data: { url: 'https://example.com/', title: 'Example',
                                             screenshotUrl: 'https://files.example/a.png', expiresAt: '2027-01-29T00:00:00Z' } })
        )
      agent.receive([event])
      expect(agent.events.last.payload).to include(
        'screenshot_url' => 'https://files.example/a.png', 'expires_at' => '2027-01-29T00:00:00Z'
      )
    end
  end
end
