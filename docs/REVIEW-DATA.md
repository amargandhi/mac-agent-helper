# What `MacAgentHelper review` and `MacAgentHelper export` give

For somebody, or an agent, who wants to see how the agents on these Macs were used and what stopped them. It is a record, not a judgement: the app counts and says what is missing. Advice is for the reader to give, with evidence.

`MacAgentHelper review --range 30d --json` is one answer under 8 KB for all Macs. `MacAgentHelper export all --range 30d` gives every record behind it.

## How to read it

- Read `coverage` first. It says how far each Mac's record goes. A Mac that sent nothing has an older version or was never reached.
- Empty is never 0. In JSON Lines an empty field is `null`, in SQLite it is `NULL`. A field that can be empty says below what that means.
- Tokens and requests of a `run` are for the whole run, also when only part of it was in the period. In `review`, `period_tokens` and the API estimate are only what was used inside it, and are the same as `MacAgentHelper usage` for that time.
- A sub-agent is a run of its own, with `parent` set. Its tokens are not in its parent's.
- A limit belongs to an account, not to one run. Other work changes it too. Compare what was left unused only for periods with `complete` 1.
- What the Mac was doing includes all other work. A slow Mac at the same time does not prove a cause.
- Money is an estimate at API prices. A subscription is billed separately.
- Titles are included only if you pass `--with titles`, and only for chats on the Mac you query. A title is the tool's own or the first words someone typed, so it can name a file or command. Any title with a path, login or address is left out. No other chat text is in the export.
- Commits come from git itself, for the projects that chats on this Mac ran in, from 30 days before the oldest chat there (`export git`, or `all`). Authors' names, subjects, file paths and where origin is are included only if you pass `--with git`. An e-mail address is never there, only a short hash of it. A diff or what a file holds is never there. `gone` means no branch had the commit any more: after a squash or a rebase the same work can be in another commit.

## What `review` adds up

- `waste`: chats stopped by a limit or an error, reported failed, with 5 or more failed tools that are a quarter or more of all, and followed by another try. Another try is a chat in the same project that began within 2 hours of the end of one that stopped or failed. It can be other work.
- `by`: whole chats that worked in the period, by account with model and effort, app, project and Mac. A chat with several models is under the one that used most tokens.
- `limits`: `whole` is how many of the `periods` were read all the way through. `reached` counts only those that got to 100%, also when the rest of the period was not read. `known` is how many are one or the other, and is what `reached` is out of.
- `macs`: `no_room_h` is how long a Mac had no room for another agent, of `measured_h`. It is from readings kept on the Mac you ask.
- `advice_limits` are made by fixed rules from the same figures:
  - An account reached a weekly limit in more than half of the periods that are known, or a shorter one in a quarter and at least 3: do not advise more agents on it.
  - An account has used 90% or more of a limit now: no more work on it before the reset.
  - A Mac had no room for at least 1 hour and a tenth of the time measured: no more agents on it at those times.
  - The account or the end is not known for more than a fifth of chats, past limits are not known, or a Mac is behind: do not draw the conclusion that needs it.
- `earlier_answers`: what the person said of findings in reviews saved on this Mac.
- `left_out`: how many rows were cut to keep it short. `MacAgentHelper export` has them all.

## What `MacAgentHelper review done`, `tokens`, `circles` and `model` add up

Chats count whole when they worked in the period, with their sub-agents, also those from before it. So tokens differ from `MacAgentHelper usage`, which counts only the period.

- `parts`: each chat is in exactly one, the first that fits: `done` (the agent reported it done), `failed` (the agent reported it, or an error stopped it), `limit`, `waiting` (the agent needs the person), `ended` (it finished and nothing says what came of it), `open` (at work, interrupted or not known). `ended` is not done.
- A sub-agent whose chat did not work in the period counts by its own record: its tokens are in a part and a project, and it is no chat.
- `filesChanged`: the most files that one run of the project changed, so at least that many. Which files is not kept, and adding up runs would count the same file again.
- `runs` and `largest` of a part: its chats, the newest and the largest first, 40 at most.
- `notCounted`: runs whose tokens are not known, and sub-agents that are known of and were not found. They are in no sum.
- `days`: days on which a run of the project began or made its last request. A day in the middle of a long chat is not seen, so it is the least it can be. `activeSeconds` adds up agents that worked beside each other.
- `circles`: chats with two or more signs, where `again` never counts as one: it only follows a bad end. `tools`: 5 or more failed, a quarter of all (`count` of `of`). `prompts`: 6 or more by the person, and twice the middle of the period (`of`). `again`: chats in the same project that began within 2 hours of a bad end; it can be other work. `failed` indicates a failure. A limit or an interruption is no sign, and a chat at work in the last hour is left out.
- `smooth`: done, no sign, two prompts at most. One whose prompts were not counted is not there.
- `models`: main chats that used only that one model, in projects where both worked. The old one in the 30 days before the first use of the new one, the new one from then on, 30 days at most. On both sides a chat began in that time, is at least a day old and was over within a day, so that neither model had longer to run. `overADay` counts the others. Without this rule two equal models would look different as soon as some chats go on for days.
  - `cost`: the whole chat at API prices, an estimate in US dollars. Not known where any of its tokens has no known price.
  - `tokens` are of the whole chat, and not known when it had a sub-agent with another model. `active`, `prompts` and `toolsFailed` (the share of its tools that failed) are the chat's own. `value` is the middle chat, `low` and `high` hold the middle half.
  - `stoppedByError`, `triedAgain`, `reportedDone` (of chats with a report) are shares, 0 to 1. Another try counts with whichever model it was.
  - Chats stopped by a limit, and those at work, are in none of these. `limitStops` counts the first.
  - `sure`: `few` under 10 chats on a side for a middle value, under 20 for a share, or under 5 expected cases. `lower` and `higher` say where the new one stands, only when a rank test (Mann-Whitney, with ties) or a two-share test gives 2.58 or more and the difference is a tenth or more. Otherwise `unclear`. Nine figures are looked at, so now and then one is clear by chance.
  - They were not the same jobs. With `alsoChanged` or other `efforts`, the cause cannot be known. Never call one model better from this.

## Weekly tokens by model and settings

Runs count in the week they started; weeks start on Monday, UTC. New input, cache reads and cache writes stay separate. The 5-minute and 1-hour write columns are already in cache writes, and thinking is in output. Do not add them again.

```sql
SELECT date(r.started, '-6 days', 'weekday 1') AS week, u.model, u.effort, u.speed, u.tier,
       sum(u.tokens_input) AS new_input, sum(u.tokens_cache_read) AS cached,
       sum(u.tokens_cache_write) AS writes, sum(u.tokens_output) AS output
FROM run_use u JOIN run r USING (run_id)
GROUP BY 1, 2, 3, 4, 5 ORDER BY 1, 2, 3, 4, 5
```

## The form of an export

JSON Lines: one record on each line, and `record` says which kind. The kinds come in the order below, but `run_account`, `run_model`, `run_use`, `run_tool` and `run_limit` follow their own run. SQLite: one table for each kind, and a table `field` with all that is written here. Times are UTC, as `2026-12-27T18:30:00Z`. The names and meanings below come from the program itself: `MacAgentHelper export --schema`.

## export

One row: what this file is.

| Field | Type | Unit or values | Source | Empty means |
| --- | --- | --- | --- | --- |
| schema | text | agentbar-export/1 | this version of the format | never empty |
| what | text | runs, limits, macs, git or all | what was asked for | never empty |
| made_at | text | UTC time | clock of the Mac that made it | never empty |
| from | text | UTC time | start of the period | never empty |
| to | text | UTC time | end of the period | never empty |
| zone | text | time zone name | whose days the range uses | never empty |
| account_known | number | share, 0 to 1 | runs whose account is known | not known |
| stop_known | number | share, 0 to 1 | runs whose end is known | not known |
| limits_since | text | UTC time | first limit reading kept | no limit readings are kept |
| mac_state_since | text | UTC time | first reading of a Mac kept | no readings of a Mac are kept |

## coverage

One row for each Mac: how far its record goes. Read this first.

| Field | Type | Unit or values | Source | Empty means |
| --- | --- | --- | --- | --- |
| mac | text | Mac ID | the app's list of Macs | never empty |
| title | text | name | the person's name for the Mac | never empty |
| to | text | UTC time | last time its runs were read | it sent nothing: an older version, or never reached |
| complete | flag | 0 or 1 | all its older chats have been read | never empty |

## account

One row for each account that is signed in somewhere.

| Field | Type | Unit or values | Source | Empty means |
| --- | --- | --- | --- | --- |
| account | text | account ID | a short hash, never an address | never empty |
| provider | text | claude, codex, antigravity, grok, gemini, opencode, copilot or muse | the tool that signed in | never empty |
| name | text | name | the person's name for it, or the provider and the end of the ID | never empty |

## run

One row for each run of an agent, sub-agents too.

| Field | Type | Unit or values | Source | Empty means |
| --- | --- | --- | --- | --- |
| run_id | text | MAC/RUN | made from mac and run; as evidence, run:MAC/RUN | never empty |
| mac | text | Mac ID | the Mac that did the work | two Macs have an equal claim to a copied chat |
| run | text | ID | the tool's own ID | never empty |
| chat | text | ID | the chat the run belongs to | the same as run, or not known |
| parent | text | ID | the run that started this sub-agent | not a sub-agent |
| started_by | text | MAC/RUN | the chat that started this one through T3 Code, on any Mac and with any AI agent | none known |
| started_how | text | task, thread or unknown | task means it works for that chat; thread means that chat only opened it | none known |
| started_others | integer | count | chats it started through T3 Code | none known |
| provider | text | claude, codex, antigravity, grok, gemini, opencode, copilot or muse | whose record it is | never empty |
| title | text | words of the chat | the tool's title. Included only with --with titles, and only for chats on this Mac | not requested, on another Mac, or contains a path, login or address |
| app | text | name | program used at the run's last request | not known |
| app_word | text | the tool's word | the tool's own record | not known |
| app_version | text | version | that program's version then | not known |
| app_how | text | said, inherited | how the program is known: from the tool's own record | not known |
| engine | text | claude-code, codex, antigravity | coding tool that did the work, from its own record | not known |
| route | text | plan, key, cloud, router, local, other | how requests reached the provider, from the tool's own record | not known |
| tool_version | text | version | version of Claude Code or Codex then | not known |
| model | text | model ID | the model that used most of its tokens | not known |
| chosen_model | text | model ID | the model that was asked for | not known |
| effort | text | the tool's word | the last effort that was set | not known |
| account | text | account ID | the account all of it used | more than one, or not known for all of it: see run_account |
| account_proof | text | session, folder, stated, mixed or unknown | how the account is known | never empty |
| account_from | text | chat, app-record, app-record+org, mixed | where the account was read; empty when something else gave it | not known |
| project | text | name | last part of the folder's name, never the path | not known |
| started | text | UTC time | first line of its record | not known |
| last_request | text | UTC time | last request to the model | not known |
| ended | text | UTC time | last line of its record | still open, or not known |
| turns | integer | count | turns in its record | not known |
| owner_prompts | integer | count | prompts that a person typed | not known |
| active_s | number | seconds | time at work. A gap of over 10 minutes is left out | not known |
| requests | integer | count | requests to the model | not known |
| tokens_input | integer | tokens | new input, whole run | not known |
| tokens_cache_read | integer | tokens | input read from the cache | not known |
| tokens_cache_write | integer | tokens | input written to the cache | not known |
| tokens_output | integer | tokens | output, thinking included | not known |
| tokens_thinking | integer | tokens | the part of output that was thinking | not known |
| tokens_total | integer | tokens | input, cache read, cache write and output. A sub-agent's are not in its parent's | not known |
| api_estimate_usd | number | US dollars | the whole run at API prices. An estimate: a subscription is billed separately | no price is known |
| api_estimate_partial | flag | 0 or 1 | some of its tokens have no known price, so the estimate is the least it can be | no |
| tools_used | integer | count | tool calls | not known |
| tools_failed | integer | count | tool calls that failed | not known |
| files_changed | integer | count | files changed by its tools | not known |
| lines_added | integer | lines | the tool's own count | not known |
| lines_removed | integer | lines | the tool's own count | not known |
| stop | text | finished, limit, error, interrupted, open or unknown | the tool's own record. Not a judgement of the work | never empty |
| stop_at | text | UTC time | when it stopped | not known |
| claim | text | done, failed or needs-owner | what the agent reported | nothing was reported |
| waits | integer | count | how many times it waited for the person in T3 Code | none known |
| wait_s | number | seconds | seconds it waited for the person. A wait with no answer yet is left out | none known |
| saved | flag | 0 or 1 | a checked copy of the chat exists | saving is off, or not known |
| mac_covered | number | share, 0 to 1 | how much of the run has readings of its Mac | not known |
| cpu_average_pct | number | percent | the whole Mac, other work included | not known |
| cpu_most_pct | number | percent | highest reading | not known |
| memory_pressure_most | number | 1 normal, 2 warning, 3 critical | macOS, highest reading | not known |
| heat_most | number | 0 normal to 3 critical | macOS, highest reading | not known |
| swap_most_bytes | number | bytes | highest reading | not known |
| agents_most | integer | count | agents at work at once on that Mac | not known |
| no_room_s | number | seconds | time the Mac had no room for another agent | not known |
| power | text | mains, battery or both | macOS | not known |
| network | text | Wi-Fi, Ethernet or another kind | macOS | not known |

## run_halt

One row for each time a run waited for the person, or was ended or started again. Only T3 Code runs have these rows, and only the latest 60 per run.

| Field | Type | Unit or values | Source | Empty means |
| --- | --- | --- | --- | --- |
| run_id | text | MAC/RUN | the run this row belongs to; as evidence, run:MAC/RUN | never empty |
| kind | text | question, command, file-change, file-read, other, failed, interrupted, cancelled, restarted or unknown | T3 Code. The first five are waits | never empty |
| at | text | UTC time | when it started waiting, or when it happened | never empty |
| until | text | UTC time | when the answer came | no answer yet, or not a wait |
| answer | text | answered, accepted, accepted-for-session, declined or withdrawn | what the person chose. Never what was asked or typed | no answer yet, or not a wait |

## run_account

One row for each account a run used, as in the usage figures.

| Field | Type | Unit or values | Source | Empty means |
| --- | --- | --- | --- | --- |
| run_id | text | MAC/RUN | the run this row belongs to; as evidence, run:MAC/RUN | never empty |
| account | text | account ID | the account those requests used | not known |
| requests | integer | count | requests with it | never empty |
| tokens | integer | tokens | all kinds together | never empty |

## run_model

One row for each model a run used.

| Field | Type | Unit or values | Source | Empty means |
| --- | --- | --- | --- | --- |
| run_id | text | MAC/RUN | the run this row belongs to; as evidence, run:MAC/RUN | never empty |
| model | text | model ID | the provider's answer | never empty |
| requests | integer | count | requests to it | never empty |
| tokens | integer | tokens | all kinds together | never empty |

## run_use

One row per model, effort, speed and tier combination used in one run (one chat).

| Field | Type | Unit or values | Source | Empty means |
| --- | --- | --- | --- | --- |
| run_id | text | MAC/RUN | the run this row belongs to; as evidence, run:MAC/RUN | never empty |
| model | text | model ID | model that answered, or the model asked for when model_told is 0 | empty when the model is unknown |
| model_told | flag | 0 or 1 | whether the reply itself named the model | not known |
| effort | text | the tool's word | effort at request time, or for the whole run when unknown for the request | not known |
| effort_how | text | said, setting, name, ends | how effort is known; ends means only the start and end of an old chat were read | not known |
| speed | text | the tool's word | speed at request time | not known |
| tier | text | the tool's word | service tier at request time | not known |
| fast | flag | 0 or 1 | faster, more expensive kind | Antigravity does not report this |
| requests | integer | count | request count in this group | never empty |
| tokens_input | integer | tokens | new input, not from cache | never empty |
| tokens_cache_read | integer | tokens | input read from cache | never empty |
| tokens_cache_write | integer | tokens | all input written to cache | Antigravity does not report this |
| tokens_cache_write_5m | integer | tokens | input written to cache for 5 minutes | only Claude reports this |
| tokens_cache_write_1h | integer | tokens | input written to cache for 1 hour | only Claude reports this |
| tokens_output | integer | tokens | output, including thinking | never empty |
| tokens_thinking | integer | tokens | thinking part of output | Antigravity does not report this |
| cache_misses | integer | count | requests where the provider gave a cache miss reason | only Claude reports this |

## run_tool

One row for each tool a run used.

| Field | Type | Unit or values | Source | Empty means |
| --- | --- | --- | --- | --- |
| run_id | text | MAC/RUN | the run this row belongs to; as evidence, run:MAC/RUN | never empty |
| tool | text | name | the tool's own name. Never what was passed to it | never empty |
| used | integer | count | calls | never empty |

## run_limit

One row for each limit around a run. The change belongs to the account, not to the run alone.

| Field | Type | Unit or values | Source | Empty means |
| --- | --- | --- | --- | --- |
| run_id | text | MAC/RUN | the run this row belongs to; as evidence, run:MAC/RUN | never empty |
| account | text | account ID | whose limit it is | never empty |
| window | text | limit ID | the provider's limit | never empty |
| before_pct | number | percent used | last reading before it began | not known |
| before_at | text | UTC time | when that was read | not known |
| after_pct | number | percent used | first reading after it ended | not known |
| after_at | text | UTC time | when that was read | not known |
| resets_at | text | UTC time | the provider | not known |
| reset | flag | 0 or 1 | it was reset during the run, so before and after cannot be compared | not known |
| others | integer | count | other runs on the account at the same time | not known |

## limit

One row for each period of each limit.

| Field | Type | Unit or values | Source | Empty means |
| --- | --- | --- | --- | --- |
| limit_id | text | ID | as evidence, limit:ID | never empty |
| account | text | account ID | whose limit it is | never empty |
| window | text | limit ID | the provider's limit | never empty |
| from | text | UTC time | start of the period | never empty |
| resets_at | text | UTC time | end of the period | not known |
| most_pct | number | percent used | highest reading | not known |
| last_pct | number | percent used | last reading | not known |
| last_at | text | UTC time | when that was read | not known |
| first_80 | text | UTC time | first reading of 80% or more | it was not seen that high |
| first_95 | text | UTC time | first reading of 95% or more | it was not seen that high |
| first_100 | text | UTC time | first reading of 100% | it was not seen that high |
| hours_full | number | hours | time at the limit | not known |
| complete | flag | 0 or 1 | read from near its start until near its reset. With 0, what was left unused is not known | never empty |

## limit_reset

One row for each time a limit was seen to start again.

| Field | Type | Unit or values | Source | Empty means |
| --- | --- | --- | --- | --- |
| account | text | account ID | whose limit it is | never empty |
| window | text | limit ID | the provider's limit | never empty |
| expected_at | text | UTC time | when the provider had said it would reset | never empty |
| seen_at | text | UTC time | first reading of the new period | never empty |
| early | flag | 0 or 1 | it was reset before that time | never empty |
| before_pct | number | percent used | last reading of the old period | never empty |
| before_at | text | UTC time | when that was read | never empty |
| after_pct | number | percent used | first reading of the new period | never empty |
| resets_at | text | UTC time | when the new period ends | nothing was used of it yet |

## outage

One row for each incident on a provider's status page. A run that failed then did not always fail because of it.

| Field | Type | Unit or values | Source | Empty means |
| --- | --- | --- | --- | --- |
| provider | text | claude or codex | whose page it is | never empty |
| incident | text | ID | the page's own ID | never empty |
| title | text | words of the page | the page | not known |
| impact | text | none, minor, major, critical, maintenance or unknown | the page | never empty |
| state | text | investigating, identified, monitoring, resolved, postmortem or unknown | the page, when it was last read | never empty |
| parts | text | names with commas between them | what the page says was affected | the page does not say |
| from | text | UTC time | the page | never empty |
| until | text | UTC time | the page | not over when it was last read |

## mac

One row for what a Mac was, until something changed.

| Field | Type | Unit or values | Source | Empty means |
| --- | --- | --- | --- | --- |
| mac | text | Mac ID | as evidence, mac:ID | never empty |
| title | text | name | the person's name for the Mac | not known |
| from | text | UTC time | when this was first seen | only what it is now is known |
| until | text | UTC time | when something changed | still so |
| model_code | text | Apple's code | macOS | not known |
| chip | text | name | macOS | not known |
| cores | integer | count | macOS | not known |
| memory_bytes | integer | bytes | macOS | not known |
| os | text | version | macOS | not known |

## git_project

One row for each git repository that chats on this Mac ran in, with its worktrees. Only with git or all, and only for this Mac.

| Field | Type | Unit or values | Source | Empty means |
| --- | --- | --- | --- | --- |
| project | text | MAC/ID | this Mac's number for it | never empty |
| name | text | name | last part of its folder's name, never the path | not known |
| remote | text | host/owner/name | where origin fetches from, without any login. Included only with --with git | not requested, or it has no origin |
| main | text | branch | origin's own branch, else main or master | none was found |
| since | text | UTC time | commits from then on are kept: 30 days before its oldest chat | not read yet |
| first | text | UTC time | when git was first asked about it | never empty |
| last | text | UTC time | when git was last asked about it | never empty |
| folders | integer | count | folders that chats ran in | never empty |

## git_commit

One row for each commit of those projects that was committed in the period, from git itself. Never a diff or what a file holds.

| Field | Type | Unit or values | Source | Empty means |
| --- | --- | --- | --- | --- |
| project | text | MAC/ID | its git_project | never empty |
| sha | text | commit ID | git | never empty |
| parents | text | commit IDs with commas between them | git; two or more is a merge | the first commit |
| authored | text | UTC time | git | not known |
| committed | text | UTC time | git | never empty |
| author | text | name | git. Included only with --with git | not requested |
| email | text | short hash | of the author's e-mail address in git, never the address | not known |
| subject | text | words of the commit | its first line, with recognised keys masked. Included only with --with git | not requested, or it holds a login |
| coauthors | integer | count | its Co-authored-by lines | never empty |
| coauthor_names | text | names with commas between them | those lines. Included only with --with git | not requested, or none |
| reverts | text | commit ID | git's own line: This reverts commit | it says it reverts none |
| files | integer | count | files it changed | a merge, or too many to read |
| added | integer | lines | lines added | a merge, too many to read, or a file git does not count in lines |
| removed | integer | lines | lines removed | a merge, too many to read, or a file git does not count in lines |
| seen | text | UTC time | when it was first read here | never empty |
| on_main | text | UTC time | when it was first seen on the main branch | not seen there |
| gone | text | UTC time | when no branch here or at origin had it any more, as after a rebase or a deleted branch | still there |

## git_file

One row for each file a commit changed. Only with --with git.

| Field | Type | Unit or values | Source | Empty means |
| --- | --- | --- | --- | --- |
| project | text | MAC/ID | its git_project | never empty |
| sha | text | commit ID | its git_commit | never empty |
| path | text | path in the repository | git. One that looks like it holds a key is (hidden N) | never empty |
| added | integer | lines | git | git does not count this file in lines |
| removed | integer | lines | git | git does not count this file in lines |

## end

The last line of JSON Lines. Without it the export was cut off. A database is only there when it is complete.

| Field | Type | Unit or values | Source | Empty means |
| --- | --- | --- | --- | --- |
| complete | flag | 0 or 1 | every page was read | never empty |
| records | integer | count | lines before this one | never empty |
