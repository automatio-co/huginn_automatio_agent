# Automatio Agent for Huginn

Give work to [Automatio](https://automatio.ai) from your [Huginn](https://github.com/huginn/huginn) Agents, and use the result as an Event.

Automatio is one AI agent for automation, coding and research, in one chat. You describe a job in plain words; the agent opens a real browser, does research, writes and runs code, and brings back the finished result.

| Operation | You give | The Event holds |
|---|---|---|
| `run_task` | a goal, optional a model | `status`, `result`, `question`, `credits_spent`, `job_id` |
| `search_web` | what to search for, optional country and language | `results` with title, address and description |
| `read_page` | an address | `title`, `content` (Markdown) |
| `take_screenshot` | an address, optional device and full page | `screenshot_url`, `expires_at` |

## Install

Add the gem to `ADDITIONAL_GEMS` in the `.env` of your Huginn, then run `bundle` and restart Huginn:

```
ADDITIONAL_GEMS=huginn_automatio_agent
```

With Docker, set the environment variable `ADDITIONAL_GEMS` of the container.

## Set up

1. Create an API key at https://automatio.ai/integrations?tab=api-keys. An account is free to start, with 1,000 credits and no card.
2. In Huginn, open Credentials and save the key with the name `automatio_api_key`.
3. Create an Agent of the type **Automatio Agent**.

An example that summarizes every new entry of an RSS Agent:

```json
{
  "api_key": "{% credential automatio_api_key %}",
  "operation": "run_task",
  "goal": "Read {{ url }} and write three short sentences about it.",
  "merge": "true",
  "expected_update_period_in_days": "7"
}
```

Leave the schedule on, for example every minute: the Agent starts a task at once and looks at it again on every scheduled run, until it has ended. With `start_every_hours` it also starts on its own.

## What happens when something goes wrong

- **No answer, or a busy service:** the request is sent again on the next scheduled runs, up to 5 times. A task has an idempotency key, so it starts only once.
- **A wrong key, no credits or a wrong value:** the Agent logs Automatio's own message and does not repeat the request.
- **The agent asks a question:** you get an Event with the status `awaiting_input` and the question. Answer it in Automatio.

## Develop

`bundle exec rake` gets Huginn's source, sets up its database and runs the specs inside it. CI does that with PostgreSQL and MySQL.

Support: support@automatio.ai. License: MIT.
