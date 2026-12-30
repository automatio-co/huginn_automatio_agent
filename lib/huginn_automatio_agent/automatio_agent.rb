module Agents
  class AutomatioAgent < Agent
    include WebRequestConcern

    API_URL = 'https://automatio.ai/api/v1'.freeze
    OPERATIONS = %w[run_task search_web read_page take_screenshot].freeze
    ENDED = %w[completed failed cancelled awaiting_input].freeze
    MAX_ATTEMPTS = 5

    # A request that is worth sending again: no answer, a busy service, too many requests.
    class TryAgain < StandardError; end
    # A request that would be refused again: a wrong key, no credits, a wrong value.
    class Refused < StandardError; end

    can_dry_run!
    default_schedule 'every_1m'

    description <<~MD
      The Automatio Agent gives work to [Automatio](https://automatio.ai), one AI agent for automation, coding and research. You describe a job in plain words; the agent opens a real browser, does research, writes and runs code, and brings back the finished result. This Agent can also search the web, read a page or take a screenshot.

      ### Set up

      1. Create an API key at [automatio.ai](https://automatio.ai/integrations?tab=api-keys). An account is free to start, with 1,000 credits and no card.
      2. Save the key in Huginn under Credentials with the name `automatio_api_key`. The option `api_key` reads it with `{% credential automatio_api_key %}`.

      ### Options

      All options take [Liquid](https://github.com/huginn/huginn/wiki/Formatting-Events-using-Liquid), so they can use the values of the incoming Event.

      - `operation`: `run_task`, `search_web`, `read_page` or `take_screenshot`.
      - `goal`: for `run_task`, what the agent should do and what it should bring back.
      - `model`: optional, for `run_task`: the ID of an AI model. Empty means the default model of your account.
      - `query`: for `search_web`, what to search for. `country` and `language` are optional two-letter codes.
      - `url`: for `read_page` and `take_screenshot`, the address of the page. `device` (`desktop`, `tablet` or `mobile`) and `full_page` (`true` or `false`) are optional, for the screenshot.
      - `start_every_hours`: optional. Start the operation on its own, once in this many hours. Empty means that only incoming Events start it.
      - `merge`: set it to `true` to add the result to the payload of the incoming Event.
      - `expected_update_period_in_days`: the Agent counts as working when it made an Event in this time.

      ### How a task runs

      A task takes from ten seconds to many minutes. The Agent starts it at once and looks at it again on every scheduled run, so keep the schedule on, for example every minute. It makes one Event when the task has ended or when the agent asks a question. The API has no call to cancel a task: do that in Automatio.

      When Automatio gives no answer or is busy, the request is sent again on the next scheduled runs, up to #{MAX_ATTEMPTS} times. It has the same idempotency key, so a task starts only once.
    MD

    event_description <<~MD
      For `run_task`:

          {
            "operation": "run_task",
            "job_id": "95ec2b5c-96ec-5576-8cc8-386ee6c1bb88",
            "status": "completed",
            "result": "The museum is open from 9 to 18.",
            "question": null,
            "credits_spent": 10
          }

      `status` is `completed`, `failed`, `cancelled` or `awaiting_input`. With `awaiting_input`, `question` holds what the agent asks; answer it in Automatio.

      For `search_web`: `query` and `results`, a list with `title`, `url` and `description`.

      For `read_page`: `url`, `title` and `content` (Markdown).

      For `take_screenshot`: `url`, `title`, `screenshot_url` and `expires_at`.
    MD

    def default_options
      {
        'api_key' => '{% credential automatio_api_key %}',
        'operation' => 'run_task',
        'goal' => 'Summarize this page in three sentences: {{ url }}',
        'model' => '',
        'start_every_hours' => '',
        'merge' => 'false',
        'expected_update_period_in_days' => '7',
      }
    end

    def validate_options
      errors.add(:base, 'api_key is required') if options['api_key'].blank?

      operation = options['operation'].to_s
      unless OPERATIONS.include?(operation) || operation.include?('{')
        errors.add(:base, "operation must be one of #{OPERATIONS.join(', ')}")
      end
      errors.add(:base, 'goal is required for run_task') if operation == 'run_task' && options['goal'].blank?
      errors.add(:base, 'query is required for search_web') if operation == 'search_web' && options['query'].blank?
      if %w[read_page take_screenshot].include?(operation) && options['url'].blank?
        errors.add(:base, "url is required for #{operation}")
      end

      hours = options['start_every_hours']
      errors.add(:base, 'start_every_hours must be a number above 0') if hours.present? && hours.to_f <= 0
      if options['merge'].present? && boolify(options['merge']).nil?
        errors.add(:base, 'merge must be true or false')
      end
      unless options['expected_update_period_in_days'].to_i.positive?
        errors.add(:base, 'expected_update_period_in_days must be a number above 0')
      end
    end

    def working?
      event_created_within?(interpolated['expected_update_period_in_days']) && !recent_error_logs?
    end

    def receive(incoming_events)
      incoming_events.each do |event|
        interpolate_with(event) { add_request("huginn-#{id}-event-#{event.id}", event) }
      end
      work
    end

    def check
      add_scheduled_request
      work
      look_at_tasks
    end

    private

    def add_scheduled_request
      hours = interpolated['start_every_hours'].to_f
      return unless hours.positive?

      now = Time.now.to_i
      return if memory['next_start_at'].to_i > now

      memory['next_start_at'] = now + (hours * 3600).to_i
      add_request("huginn-#{id}-start-#{now}")
    end

    def add_request(key, event = nil)
      operation = interpolated['operation']
      body = request_body(operation, key)
      requests << {
        'key' => key, 'operation' => operation, 'body' => body, 'attempts' => 0,
        'event_id' => event&.id, 'payload' => boolify(interpolated['merge']) && event ? event.payload : nil
      }
    rescue Refused => e
      report("#{operation}: #{e.message}", event)
    end

    def request_body(operation, key)
      case operation
      when 'run_task'
        { 'goal' => required('goal'), 'model' => interpolated['model'].presence, 'idempotencyKey' => key }.compact
      when 'search_web'
        { 'query' => required('query'), 'country' => interpolated['country'].presence,
          'language' => interpolated['language'].presence }.compact
      when 'read_page'
        { 'url' => required('url') }
      when 'take_screenshot'
        { 'url' => required('url'), 'device' => interpolated['device'].presence,
          'fullPage' => boolify(interpolated['full_page']) }.compact
      else
        raise Refused, "operation must be one of #{OPERATIONS.join(', ')}"
      end
    end

    def required(name)
      interpolated[name].presence || raise(Refused, "#{name} is empty")
    end

    def requests
      memory['requests'] ||= []
    end

    def tasks
      memory['tasks'] ||= []
    end

    # Sends every waiting request once. What gets no answer stays for the next run.
    def work
      memory['requests'] = requests.select do |request|
        send_request(request)
        false
      rescue TryAgain => e
        keep_for_later?(request, e)
      rescue Refused => e
        report("#{request['operation']}: #{e.message}", source_event(request))
        false
      end
    end

    def keep_for_later?(request, reason)
      request['attempts'] += 1
      if request['attempts'] < MAX_ATTEMPTS
        log("#{request['operation']}: #{reason.message}. It is sent again on the next run.")
        true
      else
        report("#{request['operation']}: #{reason.message}. Given up after #{MAX_ATTEMPTS} attempts.",
               source_event(request))
        false
      end
    end

    def send_request(request)
      case request['operation']
      when 'run_task'
        answer = api(:post, '/agent', request['body'])
        tasks << request.slice('event_id', 'payload').merge('job_id' => answer['jobId'])
      when 'search_web'
        data = api(:post, '/tools/web_search', request['body'])['data'] || {}
        results = Array(data['results']).map { |result| result.slice('title', 'url', 'description') }
        emit(request, 'operation' => 'search_web', 'query' => request['body']['query'], 'results' => results)
      when 'read_page'
        data = api(:post, '/tools/web_read_url', request['body'])['data'] || {}
        emit(request, { 'operation' => 'read_page' }.merge(data.slice('url', 'title', 'content')))
      when 'take_screenshot'
        data = api(:post, '/tools/web_screenshot', request['body'])['data'] || {}
        emit(request, { 'operation' => 'take_screenshot' }.merge(data.slice('url', 'title')).merge(
                        'screenshot_url' => data['screenshotUrl'], 'expires_at' => data['expiresAt']
                      ))
      end
    end

    # One look at every task that runs. A task that has ended makes one Event and leaves the list.
    def look_at_tasks
      memory['tasks'] = tasks.reject do |task|
        answer = api(:get, "/agent/#{task['job_id']}")
        next false unless ENDED.include?(answer['status'])

        emit(task, 'operation' => 'run_task', 'job_id' => task['job_id'], 'status' => answer['status'],
                   'result' => answer['result'], 'question' => answer.dig('awaitingInput', 'input'),
                   'credits_spent' => answer['creditsSpent'])
        true
      rescue TryAgain => e
        log("Task #{task['job_id']}: #{e.message}. The next run looks again.")
        false
      rescue Refused => e
        report("Task #{task['job_id']}: #{e.message}", source_event(task))
        true
      end
    end

    def emit(item, payload)
      create_event payload: (item['payload'] || {}).merge(payload)
    end

    def source_event(item)
      item['event_id'] && Event.find_by(id: item['event_id'])
    end

    # Huginn links a log line to the event that is current.
    def report(message, event)
      before = current_event
      self.current_event = event
      error(message)
    ensure
      self.current_event = before
    end

    def api(method, path, body = nil)
      response = faraday.run_request(
        method, "#{API_URL}#{path}", body && body.to_json,
        'Authorization' => "Bearer #{interpolated['api_key']}", 'Content-Type' => 'application/json'
      )
      answer = begin
        JSON.parse(response.body)
      rescue JSON::ParserError
        {}
      end
      answer = {} unless answer.is_a?(Hash)
      message = answer['error'].is_a?(String) ? answer['error'] : "Automatio answered with HTTP #{response.status}"

      raise TryAgain, message if response.status == 429 || response.status >= 500
      raise Refused, message if response.status >= 400 || answer['success'] == false

      answer
    rescue Faraday::Error => e
      raise TryAgain, "no answer from Automatio (#{e.class.name.demodulize})"
    end
  end
end
