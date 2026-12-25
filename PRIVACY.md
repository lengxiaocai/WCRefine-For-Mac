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

## Customer support assistant

Off by default. Pairing authorizes automatic replies to one chat during the current session.
The local helper receives selected text, account and sender identifiers, message ID and time
over authenticated loopback. It stores text, generated replies, summaries and hashed identities
in ~/Library/Application Support/WCRSupport/support.sqlite until manually removed.
For AI analysis it submits selected text, pseudonymous speaker labels, all stored text and proposed replies for the same account, project and chat,
related summaries and configured product information to Codex. Message text itself may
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
- window sharing state for the screenshot-control feature.

The plugin does not read `contact.db` or message databases directly.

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
  `Library/Application Support/WCRefine/contact-names.plist`;
- up to eight configuration backups under
  `Library/Application Support/WCRefine/backups/`.

Because the main enhanced copy keeps WeChat's original bundle identifier, it
shares the original WeChat data container. A multi-instance copy changes the
bundle identifier and is intended to receive its own container.

## Exported configuration

The export action writes a plist chosen by the user. It includes keys beginning
with `WCRefineMac`, the learned contact-name cache, the current revision and the
plugin version. Automatic receipt settings and account digests are excluded
from exports, imports and configuration backups. Treat the exported file as
personal data. It does not include message bodies.

## Logs and clipboard

The management App may write an installation log under
`~/Library/Logs/WCRefineForMac.log`. The message-repeat module may write
diagnostic state to `~/Library/Logs/WCRefine/message-repeat.log`; those logs do
not contain message bodies. The original-ID feature writes the selected session
ID to the macOS general pasteboard when the user clicks the pet.

## Cleanup

Quit the enhanced copy and move `~/Applications/WCRefine-WeChat.app` to the
Trash. That does not remove the original WeChat installation or its data.
The manager's "清理本地残留…" command then lists WCRefine files that are no
longer in use: diagnostics, the share-extension host, a removed multi-instance
container, and the `WCRefine` directory left inside the shared WeChat
container. The WeChat container itself, its caches and its preferences file
are not deleted. Preferences shared with WeChat start unticked; choosing them
removes only keys that start with `WCRefineMac`. Chosen files go to the Trash.
A still-installed copy is omitted. Running apps are asked to quit and are
never force-quit; if one stays open, its files are left in place.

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
Extracted document text is plaintext sensitive data, only produced when the
user runs a query, never uploaded by these tools, and remains until the user
deletes the output directory.
