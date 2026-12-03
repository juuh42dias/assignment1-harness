# CS329Z Assignment 1: Building an Agent Harness (Ruby edition)

> **Personal educational version.** This repository is a personal Ruby
> reimplementation of the CS329Z Assignment 1 starter, kept for learning and
> experimentation. It is **not** the official course repository, is not
> affiliated with or endorsed by Stanford or the CS329Z staff, and is not
> intended for submitting coursework. If you are taking the course, use the
> official starter and follow the handout. The original assignment and this
> port are released under the MIT license; see [Acknowledgements](#acknowledgements)
> and [`LICENSE`](LICENSE).

This is a Ruby port of the Python agent-harness starter for the assignment.
It keeps the same problems and public concepts—BM25 search, document reading,
email question answering, a tool-calling agent loop, memory, guardrails,
terminal use, and simulated users—while replacing the Python implementation
and tooling with Ruby.

The original handout is not included in this personal fork. Read the official
handout if you are studying the assignment.

## Setup

1. Install Ruby 3.2 or newer. This version was developed and tested with
   Ruby 4.0.6 on macOS. The implementation uses only the Ruby standard
   library, plus Minitest for the deterministic test suite.

   ```sh
   ruby -v
   ```

2. Create your `.env` file and add your OpenRouter API key:

   ```sh
   cp .env.example .env
   ```

   Open `.env` and fill in `OPENROUTER_API_KEY`. The file is gitignored. Do
   not commit it. The deterministic tests do not need an API key.

3. Unpack the email archive. It ships as `data/emails.jsonl.gz`. This
   verifies its checksum and unpacks it to `data/emails/emails.jsonl`:

   ```sh
   ruby data/download.rb
   ```

4. Run the deterministic tests:

   ```sh
   ruby -Ilib -Itest test/run_all.rb
   ```

   Each test file can also be run on its own:

   ```sh
   ruby -Ilib -Itest test/test_tool_protocol.rb
   ```

## Tests

The Ruby test suite under `test/` is deterministic and makes no model calls.
Where the implementation needs a model, the tests pass a `ScriptedLM`, which
replays fixed replies. The current suite covers the tool protocol, tool
registry, agent loop, compaction, terminal sandbox, guardrails, interactive
behavior, memory, the Cardinal toolset, the provided fixture tools, BM25,
document search and reading, priority, daily digest, email QA, and the
scripted simulated-user evaluation.

This personal port does **not** include the official Python live-test suite
or grading harness. Live model behavior can be explored with `chat.rb`,
`show.rb`, and the simulated-user runner described below.

## Seeing what the pipelines produce

The `show.rb` command runs a pipeline on the real data and prints the result:

```sh
ruby show.rb priority em-12167
ruby show.rb digest 2001-06-22 --labels --limit 30
ruby show.rb bm25 "larchfield audit"
ruby show.rb email_qa "Who leads the Basin Analytics move?"
ruby show.rb search_docs "parental leave"
ruby show.rb memory .lm_cache/chat_memory
ruby show.rb memory
```

The commands print the result and, where applicable, the cost and time of the
model calls. Repeated calls with unchanged inputs are served from the cache.

## Model calls and spending

All model calls go through `Cs329zHw1::LLM::LM`: a list of
`{"role" => ..., "content" => ...}` hashes in, a string out.

```ruby
$LOAD_PATH.unshift("lib")
require "cs329z_hw1"

lm = Cs329zHw1::LLM::LM.new              # the grading model
judge = Cs329zHw1::LLM::LM.new("judge")  # the judge model
text = lm.call([{ "role" => "user", "content" => "Say hello." }])
```

The wrapper provides:

- **Cache.** Each reply is stored under `.lm_cache/`, keyed on the model,
  sampling settings, and exact messages. Repeating an identical call returns
  the stored reply and costs nothing.
- **Ledger.** Each provider call is appended to `.lm_cache/ledger.jsonl`
  with token counts and cost. Print the totals by model and tag with:

  ```sh
  ruby -Ilib -e 'require "cs329z_hw1"; puts Cs329zHw1::LLM.spending_report'
  ```

- **Budget.** `CS329Z_BUDGET_USD` (in `.env` or the environment) is a local
  spending limit. Once the ledger total reaches it, the wrapper raises
  `Cs329zHw1::LLM::BudgetExceeded` instead of making a new call. Cached
  replies are still returned.

Deleting `.lm_cache/` deletes both the cache and the ledger. This is a
personal educational project; any API usage and charges are your
responsibility.

## How the code is organized

Your implementation lives in `lib/cs329z_hw1/`. The tests reach it through
`Cs329zHw1::Adapters`, a Ruby module with the same role as the Python
`adapters.py` file.

```text
README.md  .env.example  .gitignore
chat.rb                     terminal chat with the agent
show.rb                     run a pipeline on real data and print the result
simulation.rb               simulated-user evaluation entrypoint
lib/cs329z_hw1.rb           main require file
lib/cs329z_hw1/
  adapters.rb               the public API the tests call
  types.rb                  shared value types
  tokens.rb                 count_tokens and count_message_tokens
  tokenizer.rb              tokenize(), used by BM25 and snippets
  data.rb                   load_emails, emails_on, email_text, load_docs
  llm.rb                    LM, ScriptedLM, cache, ledger, budget
  sandbox.rb                restricted terminal runner and workspace setup
  cardinal.rb               names and argument schemas for Cardinal tools
  user.rb                   UserIO, ScriptedUser, ConsoleUser
  agent/                    protocol parser, registry, tools, session loop
  pipelines/                BM25, document index, email QA
  simulation/               personas, checks, judge, evaluation runner
data/
  docs/                     Cardinal Energy documents
  emails.jsonl.gz           compressed email archive
  download.rb               verifies and unpacks the archive
  source.json               archive checksum
  priority_rubric.md        label rubric for the priority problem
  emails/                   unpacked archive, gitignored
test/
  fixture_tools.rb          deterministic fixture tools
  test_*.rb                 deterministic Minitest files
  fixtures/                 gold data, personas, and scripted fixtures
```

The implementation is intentionally small and dependency-light. To adapt a
pipeline or agent behavior, start with `lib/cs329z_hw1/adapters.rb`, then
follow the call into `agent/` or `pipelines/`.

## The terminal sandbox

`Cs329zHw1::Sandbox.run_terminal(cmd)` runs one shell command for the agent.
It checks an allowlist of programs, scrubs the environment, applies a
timeout, and, on macOS, uses `sandbox-exec` when available. The sandbox is a
teaching aid, not a complete security boundary.

To see which operating-system jail is active:

```sh
ruby -Ilib -e 'require "cs329z_hw1"; puts Cs329zHw1::Sandbox.jail'
```

It prints `sandbox-exec` on macOS or `none` when no jail is available. On
platforms without a jail, the allowlist, scrubbed environment, and timeout are
the only limits. Only run commands you understand.

The workspace contains `emails.jsonl` and `docs/`. Here-documents are
rejected; use `python3 -c '...'` for multi-line Python.

## The simulated-user evaluation

```sh
ruby simulation.rb --slice 3   # the first 3 personas
ruby simulation.rb             # all public personas
```

This plays each persona in `test/fixtures/personas/` against the agent behind
`Cs329zHw1::Adapters.run_agent_session` and saves conversations under
`runs/`. Pass a directory as the first argument to use other personas. See
`ruby simulation.rb --help` for the options, including `--only`, `--out`,
`--concurrency`, `--model`, and `--rescore`.

## Chatting with the agent

Once the agent loop is configured, you can talk to it in the terminal:

```sh
ruby chat.rb --mode confirm --memory-dir .lm_cache/chat_memory
```

Use `--mode auto` to run non-read-only tools without confirmation. Use
`--out DIR` to choose where the conversation JSON is saved.

## Acknowledgements

The assignment was designed and built by Michael Ryan for Stanford's CS329Z
Engineering AI Agents course, with help from Claude Fable 5.1 and feedback
from Houjun (Jack) Liu, Owen Queen, Shreyas Sharma, and Anantharaman Iyer.
The original starter and handout are theirs; this repository is only a
personal Ruby study port.

If you would like to use the original assignment for your course, do so with
brief attribution. It is released under the MIT license (see `LICENSE`).
This personal Ruby port is shared under the same license for educational
purposes, without warranty.
