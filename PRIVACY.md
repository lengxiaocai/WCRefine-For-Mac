# Privacy

WCRefine for Mac is local-only software. It does not include telemetry,
analytics, crash upload, remote configuration, advertising, or a network SDK.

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
