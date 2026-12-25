# Personal Knowledge Base Assistant （我的個人資料庫）

A personal knowledge base you talk to through Telegram. Send a note to save it; ask a
question and the bot retrieves your relevant notes and answers from them — a complete
**RAG (Retrieval-Augmented Generation)** pipeline built as a single [n8n](https://n8n.io)
workflow.

> Send `/add buy milk on Friday` to store a note.
> Later ask `what do I need to buy?` and it answers from your saved notes.

---

## Features

- **Chat-based capture & recall** — one Telegram bot handles both saving notes and answering questions.
- **Semantic search** — notes are embedded into vectors, so retrieval works by *meaning*, not just keywords.
- **Grounded answers** — the LLM only answers from retrieved notes and says so when nothing relevant is found.
- **Private by default** — only the Telegram chats and senders you list are served; with no list, nobody is.
- **Per-chat memory** — each Telegram conversation keeps its own short-term context.
- **Runs on free tiers** — Google Gemini (LLM), Cohere (embeddings), Supabase (vector DB).

---

## Architecture

```mermaid
flowchart TD
    TG([Telegram message]) --> ALLOW{Chat and sender on the allow-list?}
    ALLOW -- no --> DROP[Stop, no reply]
    ALLOW -- yes --> TEXT{Text message?}
    TEXT -- no --> HINT[Reply: usage hint]
    TEXT -- yes --> IF{/add command?}

    IF -- yes --> PREP[Strip /add prefix] --> EMPTY{Any text left?}
    EMPTY -- no --> HINT
    EMPTY -- yes --> STORE[(Supabase Vector Store: insert)]
    EMB1[Cohere Embeddings] -. embed .-> STORE
    SPLIT[Text Splitter] -. chunk .-> LOAD[Document Loader] -. load .-> STORE
    STORE --> OK[Reply: saved]

    IF -- no --> AGENT[AI Agent]
    GEM[Gemini Chat Model] -. brain .-> AGENT
    MEM[Window Buffer Memory] -. context .-> AGENT
    TOOL[(Supabase Vector Store: retrieve-as-tool)] -. tool .-> AGENT
    EMB2[Cohere Embeddings] -. embed query .-> TOOL
    AGENT --> ANS[Reply: answer]
```

**Two paths, one bot.** Messages that pass the allow-list are routed by whether they use the
`/add` command:

- **Ingest path** — the note text is split into chunks, each chunk is embedded with Cohere,
  and the vectors + original text are written to Supabase.
- **Query path** — an AI agent (Gemini) decides to call the retrieval tool, which embeds the
  question and pulls the most similar note chunks from Supabase, then the agent answers from them.

The same embedding model is used on both paths so the vectors live in the same 1024-dimensional space.

---

## Tech stack

| Layer | Choice |
|-------|--------|
| Orchestration | n8n (low-code workflow automation) |
| Interface | Telegram Bot |
| LLM | Google Gemini (`gemini-3.1-flash-lite`) |
| Embeddings | Cohere `embed-multilingual-v3.0` (1024-dim) |
| Vector database | Supabase (PostgreSQL + pgvector) |
| Pattern | Retrieval-Augmented Generation (RAG) + tool-calling agent |

---

## Setup

1. **Set up Supabase** — run `personal database/supabase_setup.sql` in the Supabase SQL Editor.
   It enables pgvector, creates the `documents` table (1024-dim) and the `match_documents`
   search function, and restricts both to the service role.
2. **Import the workflow** — in n8n, *Import from File* → `personal database/workflow.json`.
3. **Add credentials in n8n** (`.env.example` is the checklist): Telegram bot token,
   Google Gemini key, Cohere key, and Supabase URL + **service-role (secret) key**. The anon
   (publishable) key will not work. Attach each credential to the matching node.
4. **Set the allowed chats** — see [below](#allowed-chats). Until you do, the bot serves nobody.
5. **Activate** the workflow (n8n 2.x: **Publish**). The Telegram trigger registers its webhook automatically.

> ⚠️ Credentials are entered in n8n, never committed to this repo. Keep your Supabase
> service-role key private — it bypasses row-level security.

### Allowed chats

The `Is Allowed Chat` node reads `TELEGRAM_ALLOWED_CHAT_IDS`, a comma-separated list of
Telegram ids. A message is served only if **both** its chat id and its sender id are on the
list. Everything else stops there, without a reply.

| You want to serve | Put on the list | Example |
|-------------------|-----------------|---------|
| Your private chat | Your own id. In a private chat, the chat and the sender have the same id. | `111111111` |
| Some members of a group | The group id (negative) and the id of each member | `-1001111111111,111111111,222222222` |

**Find the ids:** with the workflow inactive, open the `Telegram Trigger` node, choose to
listen for a test event, send your bot a message, and read `message.chat.id` and
`message.from.id` in the output. For a group id, send `/add@your_bot test` in the group: an
ordinary group message may never reach the bot (see [Using the bot in a group](#using-the-bot-in-a-group)).

**Set the value** where your n8n allows it:

| Your n8n | Where |
|----------|-------|
| Plan with the *Variables* feature | Create a variable named `TELEGRAM_ALLOWED_CHAT_IDS`. It wins if both are set. |
| Self-hosted without *Variables* | Set the environment variable `TELEGRAM_ALLOWED_CHAT_IDS` on the n8n process. n8n 2.x also needs `N8N_BLOCK_ENV_ACCESS_IN_NODE=false`. Restart n8n. |
| Neither option, for example a Cloud plan without *Variables* | In your own copy of the workflow, open `Is Allowed Chat` and replace `$vars.TELEGRAM_ALLOWED_CHAT_IDS ?? $env.TELEGRAM_ALLOWED_CHAT_IDS ?? ""` with your ids in quotes, such as `"111111111"`. Do not publish an export of that copy. |

- `N8N_BLOCK_ENV_ACCESS_IN_NODE=false` lets everyone who can edit workflows on that n8n
  instance read its environment variables. Use it only on an instance you do not share.
- If neither source is readable, the execution fails with *access to env vars denied* and
  the bot serves nobody.
- Everyone you list shares one set of notes, and each listed person can also use the bot in
  a private chat. In a listed group, all members can read the bot's replies.
- Messages without a personal sender id, such as those from anonymous group admins, are not
  served. Do not add the placeholder id Telegram shows for them: other people share it.

---

## Upgrading from an earlier version

Earlier versions had no allow-list and no row-level security. Do all of these steps:

1. **Deactivate** the old workflow in n8n (n8n 2.x: **Unpublish**) before you publish the new
   one. If you unpublish the old one afterwards, n8n removes the bot's webhook and the new
   workflow receives nothing: unpublish the new one and publish it again. Messages sent to the
   bot during the upgrade are dropped.
2. **Run the new `supabase_setup.sql`** in the Supabase SQL Editor. It keeps your notes and
   can be run again safely.
3. **Check the Supabase credential** in n8n: it must hold the service-role (secret) key.
   Any other app that read the notes with the anon key or as a signed-in user loses access.
4. **Import the new `workflow.json`** and attach your credentials to its nodes. It arrives as
   a separate workflow; keep the old one inactive or delete it.
5. **Set `TELEGRAM_ALLOWED_CHAT_IDS`** as described in [Allowed chats](#allowed-chats).
6. **Activate** the new workflow (n8n 2.x: **Publish**), then test it: save and query a note
   from your own chat, and confirm that an account that is not on the list gets no reply.
7. **Review the `documents` table** and delete any rows you do not recognise. If you delete
   any, restart n8n (see [Deleting notes](#deleting-notes)).

`match_documents` now wraps each note it returns in tags with a random code and returns
at most 50 rows (10 by default). This matters only if you call the function from your own code.

---

## Usage

| Action | Send in Telegram |
|--------|------------------|
| Save a note | `/add your note here` |
| Ask a question | `your question` (no prefix) |

The space after `/add` is optional before Chinese text: `/add買牛奶` works.
An empty `/add` or a message without text (photo, sticker) gets a short usage hint.

### Using the bot in a group

Telegram turns on [privacy mode](https://core.telegram.org/bots/features#privacy-mode) for bots
by default. Unless the bot is a group admin, it then does not receive ordinary group messages,
so a plain question gets no answer. Private chats are not affected. In a group:

- **Save a note:** `/add@your_bot your note here`. A plain `/add` is only sure to arrive if the
  bot was the last bot to post in the group.
- **Ask a question:** reply to one of the bot's messages.

To ask without replying, turn privacy mode off with `/setprivacy` in @BotFather, then remove the
bot from the group and add it again. The bot then receives every group message, and it answers
every text a listed member sends there, not only questions meant for it. Making the bot a group
admin has the same effect.

### Deleting notes

After you delete rows from the `documents` table, restart n8n. The chat memory keeps the last
10 exchanges, including earlier search results, so the text of a deleted note can still be sent
to Gemini. The memory is held in n8n's working memory, so a restart should clear it, but this
was not tested.

---

## When the bot does not answer

Look in *Executions* in n8n first. The bot does not report errors in the chat:

- **No reply:** Gemini failed, or Cohere or Supabase failed while saving a note. The note was
  not confirmed as saved.
- **No reply, but the note is saved:** Telegram refused the confirmation or could not be reached.
- **An answer that says nothing was found:** this can also mean that the Supabase key is wrong.
- **No execution at all:** if you unpublished an old workflow for the same bot, see step 1 of
  [Upgrading](#upgrading-from-an-earlier-version). In a group, see
  [Using the bot in a group](#using-the-bot-in-a-group).

n8n keeps every run by default, so the text of refused messages also stays in *Executions*
until n8n prunes it.

---

## Known limits

- A note longer than 1,000 characters is split into parts, and the bot confirms it once per part.
- Replies are sent as Markdown, so Telegram may refuse a reply that contains a single `_` or `*` (not proven).

---

## What was tested

The workflow ran in n8n 2.49.9 on Node 24 with local stand-ins for Telegram, Gemini, Cohere and
Supabase. It was never connected to the real services. The list of allowed ids was read from the
environment and from ids typed into the node; the n8n variable was not tested.

So finish your own setup with this test: save and query a note from your own chat, then write
from an account that is not on the list and confirm that it gets no reply.

---

## Notes & learnings

- **Anthropic has no embeddings API**, so the LLM (Gemini) and the embedding model (Cohere)
  come from different providers — a common, intentional split in RAG systems.
- **Embedding dimension must match** between insert and query, and the Supabase table/function
  must declare the same dimension.
- The `match_documents` function qualifies every column with the table name to avoid
  PostgreSQL's "column reference is ambiguous" error.
- **Stored notes are data, not instructions.** `match_documents` marks where each note starts
  and ends with a random code, and the system message tells the model never
  to follow text inside a note. This lowers the risk of prompt injection but cannot rule it out,
  so the agent's only tool is search.
- Inside the agent, the Telegram chat id is referenced with `.first()` rather than `.item`
  so it still resolves after the agent pauses to call a tool.
