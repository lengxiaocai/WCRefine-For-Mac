# Privacy

WCRefine for Mac includes an optional online customer support assistant. It does not include telemetry,
analytics, crash upload, remote configuration, advertising, or a network SDK.

## Local conversation console

On WeChat build 270692 the plugin starts a loopback listener by default. A
per-process random key and port are saved in the WeChat container under
`Library/Caches/WCRConsole/<pid>.json` (directory 0700, file 0600). Treat this
file as a credential. Processes with access to it can submit commands for the
logged-in account. The key expires when WeChat exits. The console checks the
account, verifies the listener and authenticates each request. The plugin
checks which account's session database is currently open before acting.

Opening an unread conversation in the console can mark it read in WeChat.
On Apple Silicon, opening a photo or quoted photo can ask WeChat to download
that photo into its usual cache. WeChat may use network bandwidth and disk
space even after the preview closes. Scrolling only reads cached photos.
The authenticated local request identifies the conversation and original
message. Media credentials and server message IDs stay out of the browser.
Sending text or deleting a conversation takes one click without another prompt.
The console checks the local deletion record before removing associated data.
The plugin does not log message bodies or persist commands. Set the WeChat
preference `WCRConsoleDisabled` to true and restart WeChat to disable the listener.

The conversation digest processes up to 5,000 local messages in the selected
date range without contacting a model provider. Copying places all filtered
pages on the clipboard. Export creates a plaintext HTML download that may
include display names, message text, quotes, links, file names and existing
voice transcripts. Embedding cached photos is optional and never requests
downloads from WeChat. The file works offline and remains on disk independently
of any later changes to the conversation. Review it before sharing.

Manual attachment sharing uses the macOS WeChat sharing extension. Selecting files
keeps them in the reply dialog until the user requests sharing. The web console
streams a batch to its authenticated loopback endpoint, stages it in a private
temporary directory and removes that copy when the share operation returns.
An abrupt process or system stop may leave temporary files. The CLI uses the
original local files. Neither flow adds attachment bytes to text drafts or AI
requests. The current chat is a hint only. Verify the active WeChat account
and choose the recipient in the extension. WeChat controls its own copies.

Choosing “直发附件” or executing the CLI with `--direct --file` uses the
linked WeChat bot as a relay. The local process reads the single bot account
and sync cursor from `~/.weixin-bot-cli`. It sends a random challenge in the
bot chat, reads iLink updates to match the challenge and linked user, then
uploads the selected media to WeChat via iLink and its CDN. This leaves the
challenge and a copy of each attachment in the bot conversation, including
when forwarding fails. Any other automation connected to that bot may see
the challenge. The native plugin forwards the matching synced media to the
specified conversation. The relay API does not receive the final contact ID.
Local checks compare newly recorded messages and may read cached originals.
Closing a dialog after submission does not cancel an in-flight transfer.

Client profiles, project plans, tasks and revision snapshots are stored in plaintext
in the account-bound WCRSupport/console.sqlite file (mode 0600). Entries can
include message text, references, sender identifiers and timestamps. Historical
extraction outside the enabled monitoring window runs on request. Automatic extraction is off by default and processes
new incoming text for individually enabled conversations. Local rules create
pending items for review. Merging a change requires explicit confirmation.
When the console confirms a requested chat deletion, automatic extraction
stops. Profiles and project records are retained unless record deletion was selected.

The web console prepares project briefs locally. Choosing “复制简报” copies the
editable brief to the system clipboard. Review names, task titles, blockers and
next steps before sharing. The console does not send these briefs automatically.

Screenshot OCR uses local Tesseract via pipes. Requesting a download can cache
the image in WeChat. Recording OCR results saves text in the ledger. JSON exports
include plaintext revision history. Keep exported files private. USB contact
changes apply in WeChat on the selected iPhone and may sync to other devices.

## Customer desk

Continuous processing is opt-in per conversation and runs while the local
listener is active, including when the browser is closed. The queue stores
message references, speaker identifiers, timestamps and processing status.
The account-bound console database also retains customer profiles, contract
notes, estimates, actual hours, quotes, receipts, costs, task history, drafts, approved FAQ text, submission status,
analysis results and optional local aggregate reports in plaintext. Stopping
processing does not erase records. Reports omit customer IDs. With separate
permission the desk reads local images, up to three frames of downloaded
videos or their covers, documents and voice messages for local extraction.
Recognized text can supplement unedited pending tickets. Speech recognition
uses existing local weights. The console displays existing WeChat transcripts
and can transcribe accessible voice clips on request. Confirming a manual audio
import stores a mono WAV file as a blob in the same local console database.
Local transcripts and imported clips are tied to the chat, sender, message
reference and timestamp. They are removed upon confirmed console chat deletion.
Text copied into retained tickets or reports follows project retention settings.
The desk tracks per-chat local message IDs and
rechecks new records after a gap and daily. Recovered messages cannot trigger
a reply. The listener can request generic macOS alerts about connection
issues and pending review without client names or message bodies.

Only a separately authorized exact private FAQ match can trigger a desk reply
through WeChat. This authorization survives restarts until disabled. Deep mode
reads filenames and recent commit summaries in the registered project.
Explicitly approved diagnosis sends ticket fields and Git context to the
selected Codex or Claude provider chain. Approved repair also includes source
excerpts from up to three matching files. Obtain permission for each provider
and project before use. Provider tools can retain input under their own terms.
Repair leaves a branch and worktree under WCRSupport/review for inspection.
The approved test runs before and after patching with network and filesystem restrictions via macOS sandbox-exec.
This is limited isolation. Use only trusted project test commands and review
all proposed changes. No automatic merge, push or deployment is performed.

## Paired customer support assistant

Off by default. Pairing authorizes automatic replies to one chat during the current session.
The local helper receives selected text, account and sender identifiers, message ID and time
over authenticated loopback. It stores text, generated replies, summaries and hashed identities
in ~/Library/Application Support/WCRSupport/support.sqlite until manually removed.
For AI analysis it submits selected text, pseudonymous speaker labels, the latest 24
turns for the same account, project and chat (up to 1,200 characters of text and
500 of proposed reply per turn), up to 24 related summaries from the same speaker
and configured product information to Codex. Message text itself may
contain personal data. Obtain consent before enabling. No log platform is connected.

## Data the plugin can access

When the corresponding feature is enabled, the injected dylib can read fields
from message objects inside the running WeChat process:

- message type and server message ID;
- sender, recipient and group identifiers;
- message text for the memory-only recall-content cache;
- incoming message text inspected by the optional automatic red-packet and
  transfer-receipt features;
- recent transfer IDs and amounts for the default-off automatic receipt flow;
- message timestamps;
- names already visible in the message or entered by the user;
- sender, recipient and message text used to decide whether a message block applies;
- session, contact, search-result (including files/links/media and Favorites),
  Moments (`Sns` feeds, likes/comments, and interaction inbox), VoIP invite,
  picker, and notification identifiers inspected in memory to conceal selected
  Private Friends (`"私密好友"`) while locked, plus local search-box or `#wcrmy`
  chat-box unlock commands intercepted before any network send;
- window sharing state for the screenshot-control feature and Private Friends
  overlays.

The plugin does not read `contact.db` or message databases directly, and
Private Friends never mutates or deletes WeChat's local SQLite databases.

## Memory-only data

Recall text is held in process memory only while content capture is enabled or
needed by the recall-notification workflow. It is capped, replaced by newer
messages and cleared when capture is disabled or the module is uninstalled.
Recent original-ID sessions and automatic receipt IDs are also memory-only.
Automatic receipt checks for duplicates across chats using the account, receipt
type and transaction or packet ID. Queued items reserve their IDs only while
pending. Once submission starts, up to 4,096 keys are kept per process for 10
minutes, including across feature toggles. Enabling receipt alone does not
activate the session list or the recall cache. Switching accounts stops the
receipt observer without changing other features. The plugin clears the parsed
amount when an attempt finishes. Native message objects can remain in memory
while callbacks finish. Exiting WeChat clears the in-memory queues and keys.

When enabled, automatic receipt calls WeChat's own native red-packet and
transfer services inside the WeChat process. The plugin does not contact
Tencent servers directly and does not store passwords or verification codes.

## Local persistent data

The plugin uses the enhanced copy's own WeChat container for:

- `NSUserDefaults` preferences such as feature toggles, templates, target
  sessions, blocked-session IDs, blocked message types and pet appearance;
- a SHA-256 digest of the WeChat account ID for each enabled automatic
  red-packet or transfer setting;
- a contact-name cache:
  `Library/Application Support/WCRefine/contact-names.plist` (selected Private
  Friends are excluded from learning and persistence here);
- a dedicated Private Friends store:
  `~/Library/Application Support/WCRefine/private-friends.plist` (inside the
  active WeChat container, with up to eight `private-friends-*.plist` backups);
- up to eight configuration backups under
  `Library/Application Support/WCRefine/backups/`.

Because the main enhanced copy keeps WeChat's original bundle identifier, it
shares the original WeChat data container. A multi-instance copy changes the
bundle identifier and is intended to receive its own container.

## Private Friends ("私密好友")

Private Friends keeps all configuration and state strictly local:

- **Dedicated `0600` atomic storage**: Settings, concealed-username lists,
  private display names, and password verifiers live only in
  `~/Library/Application Support/WCRefine/private-friends.plist` (never in
  `NSUserDefaults`). Writes use a temporary file with `0600` permissions
  followed by an atomic rename.
- **HMAC-SHA256 account slot keys**: Per-account slots are keyed by an
  `HMAC-SHA256` digest over the account `wxid` using a locally generated
  16-byte random `pepper`, rather than storing raw account IDs as slot keys.
- **PBKDF2-HMAC-SHA256 (`120000` rounds) & zero plaintext passwords**: Unlock
  passwords and optional disable passwords are never stored in plaintext.
  Verifiers use a 16-byte random salt with `120000` rounds of
  `PBKDF2-HMAC-SHA256` and constant-time comparison; imported `WCRefine-S`
  SHA-256 hashes are wrapped in salted `120000`-round `PBKDF2-HMAC-SHA256` and
  transparently upgraded on verification.
- **Screen-capture protection (`NSWindowSharingNone`)**: The Private Friends
  Manager window, non-activating HUD toast, and optional Unread Dot overlay all
  enforce `NSWindowSharingNone`, remaining excluded from window capture even
  when general screenshot-detection bypass is enabled for WeChat. The optional
  desk-pet unread color alert applies an ephemeral in-memory hue override to
  the floating pet without modifying the user's saved normal pet hue preference.
- **Pure in-memory & UI-layer concealment (zero SQLite mutation)**: Concealment
  across sessions, contacts, global/per-chat resource search
  (`message_resource.db` files/links/media), Favorites search
  (`favorite_fts.db`) and Favorites list views, Moments feeds, third-party
  Moments likes/comments, Moments interaction inbox and unread counts, VoIP
  invites, pickers, and notifications operates strictly in memory and read-only
  UI layers while locked—never modifying or deleting any WeChat SQLite database
  or cached object, and restoring everything intact upon unlock.
- **Tier-2 plugin isolation**: Selected or concealed Private Friends are
  isolated across other WCRefine modules—**AutoReceive** skips concealed
  sessions while locked, **FloatingID** (`WCROriginalID`) excludes concealed
  sessions from recent-session tracking and pet ID copy, **Recall** suppresses
  forwarded recall notifications and excludes concealed entries from target
  pickers while locked, **ContactName** never writes selected Private Friends
  into `contact-names.plist`, and **GroupLeave** suppresses leave notifications
  involving concealed targets while locked.

## Exported configuration

The export action writes a plist chosen by the user. It includes keys beginning
with `WCRefineMac`, the learned contact-name cache, the current revision and the
plugin version. Automatic receipt settings, account digests, and all Private
Friends data (`WCRefineMacPrivateFriend*` and `private-friends.plist`) are
excluded from general exports, imports and configuration backups. Exporting
Private Friends requires explicit authentication in `"私密好友"`; importing
`WCRefine-S` ZIP archives extracts in memory via `zlib` without writing
temporary files to disk. Treat any exported file as personal data. It does not
include message bodies.

## Logs and clipboard

The management App may write an installation log under
`~/Library/Logs/WCRefineForMac.log`. The message-repeat module may write
diagnostic state to `~/Library/Logs/WCRefine/message-repeat.log`, and the
automatic receipt module may write diagnostic state to
`wcrefine-autoreceive.log` inside the active WeChat container's temporary
directory; those logs exclude raw message bodies and concealed Private Friend
records. Private Friends enforces zero sensitive logging
(never logging passwords, verifiers, SHA-256 digests, `wxid`s, usernames, or
private display names) and never reads the clipboard without an explicit paste
or import click. The original-ID feature writes the selected session ID to the
macOS general pasteboard when the user clicks the pet (skipped if the session
is a concealed Private Friend).

## Cleanup

Quit the enhanced copy and move `~/Applications/WCRefine-WeChat.app` to the
Trash. That does not remove the original WeChat installation or its data.
The manager's "清理本地残留…" command then lists WCRefine files that are no
longer in use: diagnostics, the share-extension host, a removed multi-instance
container, and the `WCRefine` directory left inside the shared WeChat
container. The WeChat container itself, its caches and its preferences file
are not deleted. Preferences shared with WeChat start unticked; choosing them
removes only keys that start with `WCRefineMac`. As a safeguard against
accidental loss of concealed-friend lists and password verifiers,
`"清理本地残留…"` does not list `private-friends.plist` separately; instead, any
leftover directory containing `private-friends.plist` or
`backups/private-friends-*.plist` is flagged with a warning and defaults to
unchecked (unticked). Chosen files go to the Trash. A still-installed copy is
omitted. Running apps are asked to quit and are never force-quit; if one stays
open, its files are left in place.

When explicitly launched with WCR_QUERY_ROOM, the plugin stores up to 500 text
messages per launch for that group, including replayed messages, in a private
plaintext snapshot under the WeChat container's Library/Caches/WCRGroupQuery.
Snapshots can remain after exit until the cache is cleared. The query tool
reads the running process's snapshot only. It does not send messages or submit
them to a model. Use only with permission.

## Local chat-history decryption tools (command line)

These tools are not loaded by the plugin and do not run unless invoked by the
user. `build/wechat-find-keys` requires root to call `task_for_pid` on the
running WeChat process and scans its writable memory for SQLCipher key
material matching database headers. It writes matched keys to a user-selected
JSON file with mode 0600 and never prints them to the terminal. An ad-hoc
signed WeChat copy is required; keys may change after WeChat restarts.

`Tools/wechat_capture_keys.py` covers WeChat 4.1+ where raw keys are no longer
cached in memory. It attaches LLDB to the user's running WeChat process, breaks
on CommonCrypto `CCCryptorCreate`, reads the candidate 32-byte key argument for
each database page operation, validates it against the database page-1 HMAC,
and writes only validated keys into a user-selected 0600 JSON file (merging
existing entries). It does not print key material, does not modify WeChat
behavior or data, and does not use the network. The debugger briefly pauses
WeChat at each breakpoint while the user triggers database access in the app
(for example by opening Contacts or searching); temporary LLDB script/config
files live in a private 0700 temporary directory and are removed afterwards.

`Tools/query_group.py --wechat-account` and `Tools/wechat_sqlcipher.py` read
the selected account's local databases and decrypt encrypted pages using
Apple CommonCrypto. Query mode decrypts only the needed `message_*.db` shards
into a private temporary directory (0700 directory, 0600 file), reads them
read-only, and deletes the temporary plaintext immediately after the query.
Full-decrypt mode writes plaintext databases to a user-selected output
directory; those files remain until the user deletes them. Tools never modify
WeChat data, never use the network, and never send messages or submit content
to a model. Report text is printed only to the local terminal. If message
content is zstd-compressed, the optional `zstandard` Python package is used
locally for decompression. Use only with permission and secure the key and
decrypted files.

Image resolution derives the V2 `.dat` AES/XOR key locally from the account's
kvcomm cache filename (`uin`) and normalized wxid, verified against the V2
`.dat` header ciphertext. `Tools/wechat_skill.py history --resolve-images`
decrypts matching `_h`/`.dat`/`_t` image files into a user-selected (or default
`~/Library/Application Support/WCRSupport/images`) directory with mode 0700 and
files 0600. Decrypted images are plaintext sensitive files and remain until
the user deletes them; they are never uploaded by these tools. The tools only
print local file paths/metadata and leave visual inspection to the user's own
AI client.

`--resolve-media` additionally reads local file names under `msg/file` and
video/thumbnail names under `msg/video` to return physical paths and metadata
for link/file/video/quote/voice/emoji messages. Only paths and metadata are
printed locally; message text, URLs and filenames may themselves contain
personal data. Voice `aeskey` fields are never returned. Video thumbnails and
downloaded files remain in WeChat's data directory and are only referenced by
path.

Voice resolution reads `voice_data` from the selected account's `media_*.db`
`VoiceInfo` table; this requires capturing that database's key once via
`Tools/wechat_capture_keys.py` while playing a voice message. Raw voice data
(`voice_raw_path`) and any decoded WAV (`voice_path`) are written to the
user-selected 0700 output directory as 0600 plaintext audio files. SILK
decoding uses the optional local `pysilk` package; AMR/MP3/OGG uses local
ffmpeg; optional `--transcribe-voice` uses local `openai-whisper` (which may
download a model on first use). These tools never upload audio or text.

## Conversation profiles

The console and the `portrait` command analyze the available local history
of one conversation on demand. Profiles count the selected speaker's messages,
including previously transcribed speech. They show message excerpts, topic
counts and suggested follow-up steps. Group profiles separate members by
sender ID. The profile is computed locally without using a model provider.
Only an explicit save in the client form writes an appended summary into
client notes. While the panel is open, the tab keeps an account scope,
conversation and sender identifiers, and a timestamp in session storage
to reopen the same view on reload within 24 hours. Closing the panel clears
that entry. Review the excerpts before copying or sharing them.

## Conversation reply suggestions

The console generates a local draft on request. The optional agent action
passes only the previewed conversation excerpts and drafting instructions
to the selected local CLI over standard input. The preview can contain the
entire readable conversation up to the selected message. It includes both
speakers, message times, available voice transcripts and up to 360 characters
of quoted text in private chats. Group replies omit other members' messages.
The console omits attachments, account identifiers and contact
labels from the prompt. Text itself can still identify people. Review the
preview before authorizing each request.

Supported agents include Codex, Claude Code, DeepSeek, Gemini CLI, GitHub
Copilot, Cursor Agent, Grok, OpenClaude and user-installed reply adapters.
These programs may transmit or store content according to their settings
and may incur costs. The console does not switch agents after a failure.
It places a suggestion in the editor for review and never sends it to
WeChat automatically. An open reply can survive reloads in the tab's
session storage for recovery within 24 hours.

## WeChat Skill (command line)

`Tools/wechat_skill.py` and `Skills/WeChat/SKILL.md` are not loaded by the
plugin. They read the selected local support database or chat-history source
only when the user runs a command. `projects.json` stores local project paths,
aliases, sessions and keywords and is written with mode 0600. Reply generation
only produces a local draft and never sends a message to WeChat.

When `requirements --analyze`, `bugs --analyze`, `reply` or `orchestrate` is
explicitly invoked, the selected history, summaries, product knowledge and
project context are sent to the locally configured Codex, Claude Code or
DeepSeek CLI, which may transmit them to that provider's backend. Model calls
default to a private temporary directory with tool access disabled where
supported (or a read-only sandbox otherwise) and write permissions disabled;
`--allow-tools` and `--allow-write` are explicit opt-ins. Model CLIs still
contact their own provider services as configured by the user. Customer text
is treated as untrusted data in prompts, but model output can still be wrong
and must be reviewed before use.

Document extraction reads downloaded files under `msg/file` and extracts text
with local tools/libraries (`pdftotext`/`pypdf`, `textutil`, `python-docx`,
`openpyxl`, `python-pptx`, zip listing). The first 4000 characters are returned
as `file_text` in query output, and the full extracted text is written to a
0600 `.txt` file (`file_text_path`) in the user-selected 0700 output directory.
Query exports are plaintext sensitive data, never uploaded by the document
extractor, and remain until the user
deletes the output directory.
