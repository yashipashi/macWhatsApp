# macWhatsApp

An Objective-C and AppKit desktop client using the Rust worker from [ZapFast 0.23.0-beta.1](https://github.com/crmne/zapfast/tree/5898fb895b849b1c32a4c70f392da42453eb0e40). The two app targets have different bundle IDs. The demo works with synthetic messages. The live client is packaged separately and requires a WhatsApp link.

**0.1.3 build 40 for Apple silicon, macOS 14 or later.** macWhatsApp automatically links a contact’s previous WhatsApp numbers and Messages addresses. Review both in one place, jump across years of local history and browse shared media, files and links without a fixed item limit. Quick Look opens in a separate macOS panel. See [Feature coverage and open work](Docs/Parity.md).

## Install the binary preview

1. On an **Apple silicon Mac running macOS 14 or later**, open [GitHub Releases](https://github.com/yashipashi/macWhatsApp/releases). Under **Assets**, choose the ZIP ending in **-arm64.zip**. The two **Source code** downloads contain the project files.
2. Expand the ZIP in Finder. If updating, quit macWhatsApp with ⌘Q first. Drag **macWhatsApp.app** to **Applications**, replacing the old app if needed.
3. Open the app from Applications. On your phone, open WhatsApp → **Linked Devices → Link a Device** and scan the QR code if prompted.

**This preview has an ad hoc signature and has not been notarized by Apple.** macOS may block it. See [Apple’s guidance on opening downloaded apps](https://support.apple.com/en-us/102445). If macOS reports damage or malware, stop. If you prefer to build locally, [build the live client](#build-the-live-client) or [try the offline demo](#try-the-offline-demo) with sample conversations.

The ZIP includes the multilingual Whisper model. No Homebrew installation or API key is needed for local transcription. Choose **Settings → Data → Automatic Transcription…** to enable it. Apple Speech requires macOS 26 or later. The portable build can import a Finder backup. Direct USB transfer requires a [local build](#build-the-live-client) with the optional USB dependencies.

## Update an existing installation

**Relaunching from a checkout with a configured signing identity?** Open **SignPreview.command** in Finder. It verifies the current signed build or signs the staged preview, checks the archive reader, and selects the signed copy in Finder. Use that copy for live chats. Launching an ad hoc preview directly bypasses the stable reader and can trigger a new Keychain prompt with every update.

Finish calls and uploads, and save any unsent attachments. Quit macWhatsApp with ⌘Q. Closing the window keeps the old process running. Replace the entire **macWhatsApp.app** bundle and open the new copy. The bundle ID and account folders are unchanged. Keep the existing account directory in place. A new development signature may trigger a Keychain prompt. Verify the build’s identity before deciding.

**Install this update manually.** Automatic updates are inactive until a publisher configures a signed release feed for macWhatsApp. This app cannot install ZapFast releases.

## Muted Groups

The **Muted Groups** pin collects muted groups in the main Chats list. Select it to see the groups, then use the back arrow or Escape to return. Opening the pin leaves the current conversation and its read state alone. The badge totals unread messages in those groups. Above 99, hover for the full count. Individually pinned groups stay pinned. Archived and locked groups remain in their own lists. Muted direct conversations stay in Chats.

Right-click a muted group and choose **Keep in Chats** to make an exception on this Mac. Choose **Move to Muted Groups** to undo it. The sidebar options menu under **Muted Groups** lets you turn the collection off for this account. Unmuting a group or letting a timed mute expire brings it back to Chats. These display preferences leave WhatsApp mute settings and notification badges unchanged. Search and the Groups, Favorites and Unread filters include eligible conversations independently of the pin.

## Messages and WhatsApp in one timeline

1. Choose **File → Messages History… → Connect**. macWhatsApp looks for `~/Library/Messages/chat.db` on this Mac automatically. Leave **Use Contacts** checked to match other addresses on the same contact card. Use **Choose Folder…** for a local copy or **Choose Again…** if macOS requires a folder selection. Press ⇧⌘G to enter a hidden folder path in the picker.
2. If prompted, decide whether to allow Contacts. Without it the app can match complete telephone numbers. If macOS protects the folder, you can select a readable copy instead. Full Disk Access grants access far beyond Messages and is never changed by the app.
3. Open a one-to-one WhatsApp conversation. Each change of service gets a centered label and time. A message tie keeps all rows, placing WhatsApp rows first and then Apple rows in the database’s order. The **WhatsApp** composer always sends through WhatsApp.
4. **Automatically link additional matching addresses** is on by default. With Contacts enabled, a matching card can link former WhatsApp numbers and additional Messages addresses. A unique full name can identify a Messages contact. When several cards share a number, a saved selection unique to one of them can identify the right card. Conflicting matches and similar-looking email addresses stay suggestions. The app never treats a WhatsApp privacy ID as a phone number.
5. **Chats → Link Histories…** shows both services together and explains the Contacts match or access issue. Search by name, number, email or service. When both services use one number, each has its own checkbox. An address marked **No Messages history** becomes selectable when a local one-to-one thread is available. Check or uncheck entries and choose **Save**. Your choices take precedence over automatic matches.
6. **File → Messages History… → Apply & Refresh** applies the Contacts and automatic matching settings to both services. If Messages is disconnected, use **Apply to WhatsApp Only**. Turning off automatic pairing keeps the opened number’s own Messages thread and leaves manual choices in place. **Disconnect** removes the Messages folder and Messages address choices. It keeps WhatsApp links and both original archives intact.

This view reads only messages present on the Mac. Group conversations and WhatsApp exports stay separate. The selected chat checks for local changes every five seconds while the window is visible and unlocked, even when another app has focus. It retries temporary read failures. History pages use separate cursors for each source. Apple rows support selection, copying and links, including mixed right-to-left logs. The timeline shows local photos and videos, plays audio and voice notes, and previews documents with Quick Look. Open shared locations in Maps from a pin card or Maps link. When the original is absent, the reader checks for a matching photo preview in the connected Messages folder, including older numbered album parts. A **Preview only** image can be enlarged. It cannot be exported as the original. The transcript and attachment browser refresh visible items when a better preview or the original arrives.

When using this Mac’s live Messages database, the app also checks the local **Shared with You** cache for missing photos and video stills. It looks up the exact message and attachment number in `~/Library/Photos/Libraries/Syndication.photoslibrary`. It skips ambiguous, hidden and deleted assets. It never searches your personal Photos library or matches on a filename alone. The cache is optional, read-only and separate from the Messages folder. A copied Messages database never uses this cache.

Press Space on a **Preview only** image or **Video still** to enlarge it. Video playback and saving the original require the full file. A preview can be present even when the file is absent. If the cache is inaccessible, the app continues using the connected Messages folder.

With automatic media downloads enabled, macWhatsApp can ask Messages to fetch a single attachment after it stays visible. This also works while browsing by year. Requests are limited to eligible items up to 64 MiB from the live Messages folder on this Mac. The app submits one request at a time, at most once per attachment per launch. Changing windows or scrolling away drops queued requests. Searches, Spotlight, copied archives and offscreen pages never initiate these requests. Turn off **Settings → Data → Automatically download media up to 64 MiB** to keep this local.

The helper uses an undocumented macOS Messages interface. It requests the exact transfer ID, including its position in an album. On systems without that method it can request the recorded file URL. **Requesting from Messages** means the helper made the call. Only a verified file on this Mac can replace a missing attachment or a preview. A timeout means no reply or file arrived during the 12-second wait. It tells you nothing about whether the original still exists in iCloud.

After two unanswered requests the app pauses new requests for five minutes. It checks visibility and access again before continuing. Visible items still refresh if Messages writes a file during the pause. Messages controls iCloud access and can leave these requests unanswered. macWhatsApp never opens Messages automatically, simulates clicks or requests a whole conversation. **Open in Messages** remains available as a manual option.

macWhatsApp never requests Apple attachments from WhatsApp or copies them to its archive. Unsupported message bodies can display an unavailable placeholder. The Mac’s Messages database schema can change with OS updates. macWhatsApp never sends read receipts, edits or deletions to Apple. A user who copies text can still paste it into a message.

## When someone changes WhatsApp numbers

If **Link Histories…** asks for Contacts access, the picker opens after you answer. If you decline, you can still select histories manually.

Open the chat for the **current number**. The app automatically includes chats whose verified numbers belong to the same unambiguous Contacts card, including recognized local and international spellings. If one number is missing from the card, a unique full name saved in WhatsApp can identify the card when the other number is confirmed on it. Shared numbers and profile names alone require review in **Chats → Link Histories…**. Check the numbers carefully because an old number may now belong to someone else.

The conversation, year dial and shared browser include the selected WhatsApp histories from this account. The timeline identifies the previous number when the source changes. Replies and new messages always use the chat you opened. Older linked messages are read-only here. You can still open the original chats separately in the sidebar. The view leaves the underlying archives, independent search results, exports and contact cards unchanged.

To separate a chat, uncheck it in **Link Histories** and save. This choice applies to the conversation you opened. Locked chats, groups and other signed-in accounts are excluded. These links work independently of the Messages connection.

## Search chats and messages

**Search chats** (⌘K or ⇧⌘F) filters names and numbers in the sidebar. Confirmed linked WhatsApp numbers share a sidebar row when both match. Search for an old number specifically to reach it directly. A pin, unread message, pending draft or current selection keeps that individual row visible. Group chats and separately archived chats keep their own rows. Use **Chats → Link Histories…** to review matches and separate numbers.

**Find in Chat** (⌘F) is in the conversation header. It scans the entire locally available conversation, including linked WhatsApp numbers and approved Messages histories. It returns message text, captions and attachment names first, then matches inside downloaded documents. Select a result to jump to its original message. The arrow keys move through results, Return opens one and Escape closes the search. The sidebar query and draft stay intact.

Choose **Edit → Find in All Chats** (⌥⌘F) or switch from **This Chat** to **All Chats** in the search results. This searches the active account’s accessible conversations, including archived chats, muted groups, former WhatsApp numbers and linked one-to-one Messages histories. Each result identifies its chat. Locked chats, view-once items and unrelated Messages threads stay out of the search. Spotlight can stay off.

The document reader supports selectable text in PDFs, plain text, RTF, DOCX, XLSX, PPTX and OpenDocument files. It skips unavailable, protected or unsupported documents, files larger than 64 MiB and oversized XML data. It does not perform OCR or request downloads. The search runs locally and does not save extracted text in a separate database.

## Link previews and Instagram Reels

Link cards display thumbnails included with WhatsApp messages. An Instagram Reel also gets a **Play in chat** card when the message contains only the link. Viewing the chat makes no request to Instagram. Selecting the card loads Instagram’s embedded player without the link’s tracking parameters. You may need to press Play in the player. Use **Open in Instagram** if the Reel requires sign-in or cannot play inline.

Close the player, scroll it out of view or switch chats to stop playback. The original link above the card still opens in your browser.

## Voice playback and transcription

Voice notes play locally. If playback fails with speed control enabled, the player tries again at normal speed. A missing file, an unsupported recording and an output failure each have a separate notice.

**Settings → Data → Automatic Transcription…** controls transcription for the current linked account. It starts off. When enabled, the app processes one downloaded WhatsApp voice note at a time as notes become visible in the focused chat, including linked WhatsApp histories.

- **OpenAI with Apple fallback** tries OpenAI first. If the request fails or the saved key is inaccessible, Apple Speech tries the same note on this Mac. If OpenAI reports exhausted credit or an enforced limit, the app pauses automatic uploads for the session and continues locally. A temporary rate limit also leaves local processing available. This is the default for existing OpenAI users on macOS 26 or later.
- **Apple (on device)** uses the built-in Whisper model for language detection and Apple Speech for transcription on macOS 26 or later. Select **Let macOS download Apple speech models as needed** to allow Apple to install a missing language. Support depends on the hardware and language.
- **Whisper (on device)** transcribes locally on macOS 14 or later. The app includes multilingual Whisper Small. To use a different trusted multilingual whisper.cpp model for transcription, choose **Whisper model → Choose Model…** and select a compatible GGML .bin file. Select **Automatic** to use the built-in model again. Language detection always uses the built-in model, even if a custom model is selected.
- Both local modes keep audio and chat text on the Mac. Neither needs an API key.
- **OpenAI only** also works on macOS 14 and 15. Both OpenAI modes use [OpenAI’s transcription API](https://developers.openai.com/api/docs/guides/speech-to-text) with `gpt-transcribe`. A request contains audio with a generic filename and excludes chat text, contact names and file paths. API charges apply. Your key stays in the login Keychain. **Forget Key** turns off transcription and removes the saved key.

Only Ogg/Opus voice notes up to 25 MB in the account’s media cache are eligible. Apple Messages, ordinary audio attachments, imports without the voice-note flag, view-once media, blocked senders and chats marked locked, archived or disappearing are skipped. The transcript appears below the player without marking the recording as played. Local results are labeled. Transcripts stay in memory for this session. Quitting, turning off transcription, switching modes or replacing the key clears them. Viewing a recording again may incur another charge.

Local transcription starts with Whisper’s language probabilities for up to the first 30 seconds. The score assigns 60% to the audio, 17% to a strong language match in nearby texts or captions and 3% to the fallback language. Apple mode can add up to 20% from Apple recognition confidence when the leading languages are close. It checks up to three languages on the first 15 seconds, using installed models for comparisons. Whisper mode works independently of Apple Speech. In groups, only the speaker’s messages contribute to the language hint.

If the highest Whisper probability is below 20%, the app relies on context and the fallback language. Apple can also try installed languages from the Mac’s preferences. These scores are estimates, and short or multilingual notes can still be misidentified. Each local result shows the engine and language used.

Right-click a local result to try **Transcribe with Whisper** or **Transcribe with Apple** for that recording. Choose **Transcribe in Another Language…** to override automatic language detection. These choices stay local and leave the account default unchanged.

**Retry transcription** retries one failed note. OpenAI requests respect the server’s wait time. Check [API billing](https://platform.openai.com/account/billing/overview) and applicable limits before retrying an exhausted account. Changing the Apple language or model download setting retries local failures without another upload. Turning off transcription cancels pending work. It cannot recall audio already sent.

## Spotlight

Choose **Settings → Privacy → Spotlight… → Enable Spotlight** to include the current account's chats in macOS search. Wait for the progress indicator in Privacy, then use Spotlight to find a message and select it to open the conversation. The app reads the local archive in batches, updates changed chats while running and checks linked Messages histories periodically. Rebuild the index from the same settings after a bulk import or if a result is stale.

This optional feature puts a copy of message text, contact names, captions and attachment names in a named Core Spotlight index on this Mac. Other people using this Mac login may see results even when the app is closed. Locked chats, chats with disappearing messages enabled, view-once items and document interiors are excluded. The Spotlight copy of a long message is limited to 65,536 UTF-16 units. The app requests removal when locked, disconnected, switched to another account or turned off in Privacy. macOS controls how soon results appear and disappear. The in-app search works with Spotlight off.

If Privacy shows **Removal pending**, older results may still be visible. macWhatsApp waits for a confirmed removal before rebuilding. It retries temporary connection and availability errors twice. Choose **Settings → Privacy → Spotlight… → Retry Removal** to try again. This preserves your current opt-in setting. Only the app’s Spotlight copies are affected. Your chats and attachments stay in place.

## Fonts and appearance

The composer grows with the draft up to 132 points. It scrolls internally only when more space is needed.

Open **Settings → Fonts** (⌘, then Fonts). Use **Select…** beside Chat list, Message or Code to choose any installed family, face and size from 10 to 32 pt. The message font also applies to the composer. **Menlo Regular 18** and **Cascadia Mono 18** each apply the regular face at 18 pt to all three roles. The Cascadia preset appears when the font is installed. Each **Reset** restores the system choice for one role. The default list uses system typography, messages use the macOS body style, and code uses the system monospaced face. Changes stay local to the app. They do not change sent text or copied logs.

macWhatsApp follows the Mac’s appearance by default. Use the half-filled circle above Search or the **View** menu to choose **Follow system**, **Light** or **Dark**. Press ⇧⌘D to switch between light and dark manually. Choose **Follow system** to resume automatic changes. **Settings → General** also offers accent and background colors. Controls and timestamps keep system fonts.

Pinned chats appear above the conversation list. The filter button next to Appearance opens chat filters, calls, updates, communities, archives and account controls. Click the name at the top of the conversation for chat actions. The empty message field says **WhatsApp**. After you attach a file it prompts for a caption.

Centered timestamps separate days and gaps of an hour or more. Hover over a bubble to see its individual send time. A pointing hand identifies clickable links, including wrapped URLs and web preview cards. The last outgoing bubble in a group shows the delivery state underneath. **Read** includes the read time only when WhatsApp supplies one. Open the message’s info panel for receipt details.

## Import older WhatsApp history from an iPhone

macWhatsApp offers an import once per linked account. You can also start the import from an empty conversation. **Not Now** leaves your history untouched. Reopen it with **Settings → Data → Import from iPhone…** or **File → Import History from iPhone…**.

1. Connect one iPhone by USB, unlock it and approve **Trust** if prompted. **Check iPhone** reads its identity and checks available Mac storage. This step does not start a transfer.
2. Check the temporary storage limit, then choose **Scan iPhone**. The iPhone sends a full backup stream. The receiver saves the WhatsApp chat database, its transaction log when available, account preferences and the backup index and status. Other app files are discarded as they arrive. The index may include other apps’ file names. The scan requires no advance allocation of the phone’s occupied capacity. It stops if it reaches the limit or the Mac runs low on space.
3. Enter your local backup password if asked. macWhatsApp keeps encryption settings unchanged. Temporary data can include unencrypted content. The password is used locally to read one snapshot. It is never passed to the USB helper.
4. If missing media are available, review the estimated size. **Review Messages Only** skips the second transfer. **Get Attachments** reads another full stream from the same iPhone, retaining the requested WhatsApp attachments plus fresh chat and index files. Both passes can take a long time. Keep the phone connected until the scan finishes. A fresh snapshot may require the backup password again. When size information is missing, the app shows the limit and says the size is unknown.
5. Review the messages, attachments, estimated final storage and remaining space needed. Confirm the linked number if the backup did not identify it. **Import History** merges missing records in batches. **Stop** keeps completed batches. A retry skips existing records and can fill gaps in local media. The app keeps a 1 GiB working margin. It releases temporary media after the last use of each file to avoid storing two full media collections.

**During a scan**, the moving bar shows that the app is waiting for a usable percentage from the iPhone. Once the phone reports a positive estimate, the bar fills to that value. The estimate can pause for minutes. Increasing byte and file counts show that the transfer is progressing. The amount read includes files discarded immediately. **Kept on Mac** counts the data retained temporarily for this pass, including the backup index. Each USB pass has its own counters. If no new data arrives for 20 seconds, check the phone for a prompt. A pause alone does not mean the scan failed.

**At 100%, keep the cable connected** until the iPhone finishes checking the transfer. For this check, the helper keeps a temporary in-memory list of completed backup file IDs and byte counts, including files whose contents were discarded. Only selected files are available for reading. The result is a temporary WhatsApp import source and cannot be used to restore an iPhone.

**After you choose Import History**, the bar advances when the local archive confirms each batch. Each selected message record counts once, including an existing message that needs an attachment. Separate counters show how many messages and attachments the archive actually saved. Duplicates and messages that arrive over WhatsApp between review and import can reduce the final count. Time remaining is an estimate based on processed records, so it can change during large attachments. The app refreshes conversations and removes temporary files before showing **Import complete**.

**USB 22 / 205** means the iPhone reported a problem with the backup. When available, the app identifies the failed check without logging device error text or paths. A failed scan removes temporary files, so a retry starts from the beginning. If the phone requires the contents of a filtered file, choose a completed Finder backup instead.

To check a failing connection, use **Check iPhone → Test USB**. This starts a real backup and stops after a short sample (about 64 MiB). It preserves the phone’s existing encryption settings, never opens chats, and deletes the test folder. The test checks that streaming starts. It cannot establish that the entire history can be imported. If it fails, note the step and numeric USB code shown in the dialog. **Check iPhone** checks the connection again before a new transfer.

**Choose Finder Backup…** lets you select a completed local backup folder containing Manifest.db, including one on another drive. In Finder, select the iPhone, choose **Manage Backups**, then Control-click a backup and choose **Show in Finder**. Existing Finder backups stay read-only. iCloud backups cannot be opened here.

Direct USB import uses Homebrew libimobiledevice and libplist. The Apple silicon package looks for the Homebrew tools and libraries under /opt/homebrew. Source builds can also use /usr/local. Install these dependencies before building to include the USB helper. Without the helper you can still import a Finder backup. The app removes temporary snapshots and working copies after completion or cancellation and reclaims abandoned sessions at the next live launch.

The importer supports common text, photo, video, audio, document and sticker records with stable message IDs. It skips detected locked or hidden conversations, deletion markers, view-once and expiring records, and unsupported types. iOS and WhatsApp formats vary. Some records, metadata and attachments can be missing. Messages are stored in the linked account’s encrypted archive. Imported attachment files are separate, local media cache files. Clearing the cache may require another import to recover them.

For an attachment missing from a WhatsApp backup, choose **Check for Attachment**. The app checks the exact message in its local archive. If it has download details, choose **Try Download** to request that file through the linked account. If those details are missing or the download fails, another iPhone or Finder backup of the same account that includes the file may repair it. There is no background retry loop.

New messages keep arriving over WhatsApp while the app is running and linked. The app accepts normal linked-device sync, including history supplied at linking. To fill older gaps, use an iPhone or Finder backup. Paging, search and opening chats read message history locally. The old background setting has no effect. Polls show locally available results and incoming votes. Older votes can be incomplete because the app no longer requests chat history to refresh them. A backup import is a one-time local merge. It does not send old messages to contacts or restore them onto the iPhone.

The automated import tests use generated backups and a simulated USB connection. Check compatibility on a real device before depending on the imported history.

## Jump through a conversation

Scroll quickly or choose **Chats → Jump to Year…** (⌘J). Slow scrolling keeps the translucent dial hidden. The dial on the right spans the earliest through the newest available message in that chat, including matched Messages history. Hover over **Beginning** to see the first date. Click a year or drag and release to jump to the first message on or after January 1 in local time. If a year is empty, the next available message appears. With ⌘J, move with the arrow keys, press Return to jump or Escape to cancel.

**Beginning** opens the earliest available message. Scroll in either direction from a jump or choose **Latest** to return to the live conversation. The app reads small pages on this Mac. It keeps at most 400 source messages in the browsing window. WhatsApp media downloads remain manual when browsing older years. Locked conversations and the offline demo keep their usual scrolling controls.

## Preview a video, photo or document

Choose **Photos, files and links…** from a chat’s menu. A separate resizable window combines **Media**, **Files** and **Links** from that conversation’s linked WhatsApp numbers and Messages addresses. You can keep chatting while it stays open. Use the top-right control to switch between list and thumbnail views. The slider remembers a separate thumbnail size for each view.

The browser opens at the newest items at the bottom. Scroll up for older items in either view. Scroll quickly or press ⌘J to jump to **Beginning**, a year or **Latest** in the selected category. Searching scans the entire category, including items you haven’t scrolled to yet. The dial covers matching results once the search finishes.

Select a local attachment and press Space for Quick Look. Use the arrow keys to browse other available items. Press Space or Escape to close the preview. Right-click an item for **Quick Look**, **Save As…** or **Go to Message**. Web links save as .webloc files. Files missing from the local archive can still take you to their message. Close the browser with the red window control or ⌘W.

Click a downloaded video above the playback strip, a photo or a document to open macOS Quick Look. The bottom of the video still provides inline playback controls. To preview from the keyboard, select the message in the transcript and press Space. Use Left and Right to move between downloaded photos and videos in the current chat. Escape returns to the conversation. With several messages selected, the preview only includes the selected attachments.

Build 4 also sizes video posters and players to match ZapFast. A 1080 × 1920 video has a 234 × 416 point frame when there is enough room. Smaller chat windows scale the frame down.

## What changed in 0.1.2

- Choose **Settings → General → Language** to follow macOS or pick one of 20 languages. Hebrew and Arabic use right-to-left layouts. Some labels fall back to English.
- Open **Settings → General → Advanced** for the app password, inactivity lock and a separate code for locked chats. Customize the wallpaper and notification sounds in Settings.
- Choose **+** and attach a photo. Use **Edit picture** to crop, rotate, draw, highlight, add arrows or rectangles and pixelate areas. **Keep changes** stages a copy for review. Send separately. The original file stays intact.
- In **+ → Stickers**, search stickers or choose **Make sticker from photo** to crop, adjust transparency and add emoji tags. Hover over an animated WebP, GIF or supported Lottie sticker to play it in the transcript. Reduce Motion keeps a still preview. Lottie `.was` files are preview-only.
- Visible attachments and one small nearby photo, video or sticker can download automatically by default. See [Data and permissions](#data-and-permissions) for limits and how to opt out. Failed downloads can be retried from the message.
- Group video uses a resizable grid of participant feeds. Press ⌘/ for keyboard shortcuts and ⇧⌘L to lock.

## Copy a conversation

Drag from the text in one bubble into another. Either direction works. For complete messages, click one message margin and Shift-click a second, or ⌘-click individual messages. Press ⌘C, then ⌘V in the destination. The selection is copied in chat order. A single text selection stays plain. Multi-message copies use the local timestamp and sender for each row. Here is a synthetic example.

```text
[9:08, 8/18/2026] Jamie: (replying to Noa: "Plan") Hello @Noa
שלום (🧡 Noa)
[9:09, 8/18/2026] Noa: Line one
שורה שנייה
```

In the native composer, Hebrew log rows align on the right. Each bracketed timestamp keeps its left-to-right order with the time before the date. The composer applies this layout without inserting invisible direction markers into the text. Other apps control how they display plain text.

Copied logs can contain sender names, dates, quoted text and reactions. Check the pasted text before sharing. The composer does not send on paste.

## Start the live client

The live build produces **build/macWhatsApp.app**. Quit the demo if it is open, then open **macWhatsApp.app** in Finder. To keep it at a stable path, copy it to Applications before first launch. Keep the app bundle intact, including its XPCServices folder. On first launch without a linked account, the window should show **Link this Mac**. Follow the account safety and linking notes below.

The demo and the explicit live preview are ad hoc signed for development. Normal builds use the local signing configuration below. If macOS prevents a downloaded app from opening, use the source build instructions below. No security settings need to be changed.

For a live test build on a Mac without the USB dependencies, run `make portable-test-app` after setting up the build tools. The app in `build/PortableTest-0.1.3-40/` uses only system libraries, imports Finder backups, and uses the preview's in-process Keychain path. It shares the normal account directory. Quit other copies first. The test build omits direct USB scanning and the separate archive reader. It may prompt for Keychain access when updated.

The test build and locally signed builds are for development. Neither is an Apple-notarized release. Before distributing an app, check every nested executable for external libraries, sign with Developer ID and a secure timestamp, notarize, staple the ticket, then test a fresh download on another Mac. See [Apple’s distribution guidance](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution).

![AppKit window with a synthetic group chat, a poll and a reply](Docs/Chats.png)

## Local development signatures

The hardened app links Rust statically. Signed builds use a separate hardened **MWArchiveReader** for opening existing encrypted archives. Both processes check each other’s signing certificate and identifier. The service has its own version and only reads one fixed Keychain service. The signing step caches the verified signed reader separately from the app version. Build 13 sets the [XPC login session option](https://developer.apple.com/library/archive/documentation/MacOSX/Conceptual/BPSystemStartup/Chapters/CreatingXPCServices.html) so the reader can use the login Keychain. Before and after moving the signed preview, the script checks that the app and reader report the same security session. This test never requests the archive key. The first real launch still needs to verify access.

macOS may ask for initial approval for **MWArchiveReader**, and again if the reader or certificate changes. Only approve a request for the expected component when opening a build you trust. Never put a password in a terminal command or chat. The local certificate alone was insufficient to prevent repeated prompts from the changing app executable. A self-signed build can have no Apple Team ID. Keychain can then distinguish builds by their executable hashes. To inspect a signed copy without opening the archive, run `bash Bridge/signing.sh report build/Signed-0.1.3-40/macWhatsApp.app`.

For successive builds, prefer a consistent Apple Development or Developer ID Application identity if one is available. In your Mac’s Terminal, `security find-identity -v -p codesigning` lists usable identities. Choose the appropriate public certificate fingerprint for `MW_SIGN_IDENTITY` below. Changing signers can require approval again. Keep the archive entry and its access controls intact.

To use an existing local code signing identity named **macWhatsApp Local Development** in the login Keychain, run `make configure-signing` from the project directory. To select another identity, supply its public certificate fingerprint in `MW_SIGN_IDENTITY` for that command. Two separate probe executables must pass signature and designated requirement checks before the script records the public fingerprint in the ignored file `.signing-identity`. The private key stays in Keychain.

For subsequent builds on this Mac, quit the app and double-click **Build.command**. It checks the configured certificate before building, verifies the app and its bundled components, then launches the app. A missing or unusable pinned identity stops the build. A fresh checkout without a pin uses an ad hoc signature with a warning. The build scripts leave the archive key and its access permissions alone.

Use `make preview verify-preview` only for an explicit ad hoc build in `build/Preview-0.1.3-40/`. This keeps the normal signing configuration and bundle separate. The preview uses the same account and settings as the regular app. Quit the other copy first. The Keychain prompt can recur on every ad hoc build.

If the local build environment cannot use the login Keychain, open **SignPreview.command** in Finder after the preview checks pass. It verifies the preview, tests the configured identity on two different executables, then signs a separate copy in `build/Signed-0.1.3-40/`. Running it again verifies and reveals that same signed copy even if the preview was removed. Use a new build number for changed code. Quit the previous app before opening the signed copy. Subsequent normal builds need the same certificate. Never enter your Keychain password in a script or chat.

## Try the offline demo

The offline demo runs on an Apple silicon Mac with macOS 14 or later. It is an ad hoc signed development build with synthetic conversations and no WhatsApp worker or credentials. The chat history resets when you quit. Appearance preferences can persist.

To build the demo from the included source on your Mac, use Xcode 26 or newer with its command-line tools and Python 3 for the language resources. In Terminal, change to the directory that contains this README and run

```sh
make demo
open build/macWhatsApp-Demo.app
```

If macOS blocks the downloaded app, build the demo locally from the source you reviewed. The package has no Developer ID signature or notarization.

Try voting in **Weekend Hikes** or searching for **coffee**. Use a message’s ellipsis to reply, react, star or forward. Command-click or Shift-click the margins of messages to select several. Right-click a chat for organization, group and audio controls. Clicking **+** by the composer opens the sharing menu. Some actions require a live account.

## Keyboard shortcuts

With a chat open, start typing from the chat list to write a message to the selected contact. Both search boxes keep keyboard focus while you use them. When you explicitly select a message in the transcript, its keyboard shortcuts remain available.

| Shortcut | Action |
| --- | --- |
| ⌘/ | Show shortcuts |
| ⌘K or ⇧⌘F / ⌘F | Search chats / find in the current chat |
| ↑ or ↓ then Return in search | Choose and open a result |
| ⌘N / ⌘U | New conversation / sharing menu |
| ⌘L / ⌃2 | Focus the composer / message list |
| ⌥↑ or ⌥↓, also ⇧⌘[ or ⇧⌘] | Previous or next chat |
| ⌘1 through ⌘9 | Select a chat by its position |
| ⇧⌘1 through ⇧⌘4 | Chats, calls, updates or communities |
| ⇧⌘A | Switch linked account |
| ⌘E / ⌘B | Archive or unarchive the open chat / toggle the chat list |
| ⌘+ or ⌘= / ⌘− / ⌘0 | Zoom in / zoom out / reset (80–150%) |
| R or Return, E, F, C, G in the message list | Reply, react, forward, copy or go to the quoted message |
| Delete / ⇧Delete in the message list | Delete for me / delete for everyone when available |
| ⇧F10 | Open the focused message or text menu |
| Return / ⇧Return or ⌥Return in the composer | Send / insert a line break |
| ↑ in an empty composer | Edit the last eligible outgoing text |
| Page Up / Page Down | Scroll history from the composer |
| ⌘J | Choose a year in the open conversation |
| Home / End in an empty composer | Jump to the beginning of available history or return to the latest messages |
| ⌘B / ⌘I with selected composer text | Apply bold / italic markers |
| ⇧⌘G / ⇧⌘S | Quote or strike through the selection |
| ⇧⌘E / ⇧⌘M | Inline code or a code block |
| ⌃. or Control and semicolon / ⇧Insert | Emoji picker / paste |
| ⇧⌘V or ⌥⇧⌘V | Paste as plain text |
| ⌘, / ⇧⌘L | Settings / lock |
| ⌘W / ⌘Q | Close window / quit |

## Build the live client

Use a Mac with Xcode 26 or newer, Python 3, Git, [rustup](https://rustup.rs/), CMake, Perl and access to GitHub, Hugging Face and crates.io. The upstream toolchain file pins Rust 1.100.1. The first build also compiles native dependencies including the bundled OpenSSL. The pinned upstream source is included. Its external dependencies must be available to Cargo.

The first build downloads [whisper.cpp](https://github.com/ggml-org/whisper.cpp) and the [multilingual Small model](https://huggingface.co/ggerganov/whisper.cpp/blob/main/ggml-small.bin). The build script verifies pinned SHA-256 checksums, links the engine statically and packages the model (about 465 MiB) and licenses in the app. Run `make whisper-test` to check the model against the public English speech fixture.

Run `make fetch` to download the locked dependencies for this Mac before compiling. The live build commands resolve Cargo and rustc together. They reuse the workspace cache at `../work/cargo` when already populated, respecting an explicit `CARGO_HOME`.

Double-click **Build.command** to build and open the live client, or use

```sh
make check-live
open build/macWhatsApp.app
```

`make check-live` runs the bridge tests against the actual ZapFast crate before making and verifying the release app. To stage a separate bundle under `build/Update-0.1.3-40/`, run `MW_STAGE_UPDATE=1 make app verify-live`. `make app` builds just the live target. A dependency failure stops the build. The scripts never silently substitute the demo. To exercise the finished binary without connecting, use `open -n build/macWhatsApp.app --args --demo` when no live instance is running.

**Before linking**, read [ZapFast’s account safety notice](https://zapfast.rocks/what-is-zapfast/#account-safety). This client is unofficial and unaffiliated with WhatsApp or Meta. Using an unofficial client can put the account at risk of restriction. To link, open WhatsApp on your phone, choose **Linked Devices → Link a Device** and scan the QR code in the live window. The phone-number option displays a pairing code. Keep both codes private. The demo cannot be linked.

## Data and permissions

- Each live account gets a UUID directory under `~/Library/Application Support/org.macWhatsApp.native/Accounts/`. The bridge starts the worker in that account’s private state and cache folders. No existing ZapFast account is imported.
- The worker uses ZapFast’s SQLCipher message archive with a separate Keychain service, `org.macWhatsApp.native.archive`. The protocol session, media, exported files and app preferences are separate. Treat all these files as private. A local window lock controls access through the app.
- Locking uses macOS device-owner authentication by default. You can set an app password and choose automatic locking after 1, 15 or 60 minutes of inactivity. A separate optional chat code protects the locked folder on this Mac. Without that code the folder uses the app password or macOS authentication. Both secrets require at least six characters. There is no recovery option.
- Notifications and opening at login are opt-in. Message alerts skip archived, muted and locked chats and messages older than a minute. Closing the window keeps macWhatsApp running in the Dock. Click its Dock icon or choose **Window → Show Chats** to reopen it. Switching accounts or locking while in a call requests microphone mute, speaker mute and camera shutdown. Quitting leaves the device linked.
- **Scrolling** prepares row heights and links in the direction of travel. Pure history prepends are measured in short passes. The viewport follows the last visible position even if you keep scrolling while the page loads. Two background workers share a thumbnail cache with a 48 MiB cost target. They prepare up to three previews within the next 20 rows from local files or embedded posters. Video rows start with a still. Click **Play** for native inline controls, click the upper picture for Quick Look, or select a video and press Space. Looping GIFs still respond to hover.
- **Settings → Data** controls automatic media downloads per account. The default is on unless you already disabled it. For WhatsApp, the app requests up to two transfers at once in the focused, connected conversation for visible images, audio, videos and documents. Small photos, videos and stickers can start while you scroll. Larger files, audio, documents and files of unknown size wait for the visible rows to settle. When both transfer slots are free, the app can fetch one photo, video or sticker up to 5 MiB from the next eight rows in the direction of scrolling. Turning this option off stops all offscreen downloads. Eligible visible stickers can still load with this option off. The automatic limit is 64 MiB per file, including files of unknown size during transfer. Manual downloads can exceed that limit. Automatic WhatsApp requests skip archived, locked or left chats, blocked contacts and view-once media. Media downloads are independent of history import.
- Staged attachments stay with their conversation while you switch chats during a session. Quitting discards unsent attachment selections. Custom sounds are copied to `~/Library/Sounds/` and can remain there after account removal.
- The camera and microphone are used for actions such as calls and recording. GIF lookup requires a GIPHY key and sends queries to GIPHY. Proxy selection applies to the session and calls can bypass it.
- Unlinking can clear local history. Removing an account requests deletion of its local state and cache after the worker acknowledges removal. Copies outside the cache can remain. Check the linked-device list on your phone to confirm revocation.

## Tests and performance

Run `make voice-test` for the offline consent, Keychain, file, queue and request tests. The live runtime checks also exercise player creation, simulated output failures and inline transcription using synthetic fixtures.

Run `make phone-test` for the synthetic USB, encrypted and plain backup, chat parser, import and AppKit confirmation checks. The archive merge and rollback tests run in `make check-live`.

| Command | Scope |
| --- | --- |
| `make test` | Demo build, live Objective-C syntax check and offline tests of the window, store, transcript, composer, group call grid, media, editing, animation and localization |
| `MW_TEST_IMAGES=1 make test` | Also saves offscreen window snapshots under `build/` using synthetic data |
| `make bridge-test` | Locked offline Rust harness, C ABI round trip and native link check. Requires Python 3 and cached test dependencies. On a new networked machine, run `python3 Tests/check_bridge.py --fetch` first. |
| `make messages-test session-test` | Fixture Messages stores, Contacts matching, read-only mixed timelines, pagination and cancellation |
| `make reader-test signing-test` | Archive reader protocol, failure paths, package checks and stable binary comparison using synthetic data |
| `make check-live` | Selected Rust tests against the pinned crate, release build and `make verify-live` without authenticating an account |
| `make verify-live` | Checks the configured signature and the linked Rust archive, Hebrew log text and alignment, lock verification, update guards, Opus decoding and synthetic animation |
| `./Benchmarks/compare-cpu.sh` | Compares AppKit with the pinned egui library after the debug dependencies have built |
| `Benchmarks/scroll-transcript.sh` | [Transcript scroll and pagination benchmarks](Benchmarks/TranscriptScroll.md) using synthetic chat and media fixtures |
| `make benchmark` | Optimized AppKit and SwiftUI sidebar measurements using the same synthetic data |

See the [benchmark notes](Benchmarks/README.md) and the [CPU scrolling comparison](Benchmarks/ScrollCPU.md) for methodology and limitations. Swift appears only in the AppKit and SwiftUI comparison. The native window test uses an unbundled executable with a prohibited activation policy and a separate run loop. Normal apps should launch from Finder or through `open`.

## Source map

- `Sources/MWApp.m`, `MWDesktop.m` and `MWPreferences.m` own account routing, windows, menus and settings. `MWAdvanced.m` manages local locks and update controls. `MWLocalization.m` loads resources generated by `Bridge/localizations.py`.
- `MWStore.m` holds per-account state, sorted lists, search results and transcript pages. `MWViews.m`, `MWTranscript.m` and `MWFormatting.m` handle drawing, selection and text.
- `MWCopy.m` resolves names and passes a message snapshot to `Bridge/mac_copy.rs`. The live client uses ZapFast’s own transcript row, date and markup code. The standalone demo has an Objective-C formatter. `MWVisibleMedia.m` handles visible attachment requests and recovery of missing cache files.
- `MWComposer.m`, `MWActions.m`, `MWDetails.m`, `MWShared.m` and `MWActivity.m` implement composition, chat and message commands, receipts, calls and updates. `MWMediaEditor.m` handles photo markup and sticker crops. `MWAnimated.m` manages bounded decoding and playback.
- `MWEngine.m` serializes calls to [the Rust bridge](Bridge/contract.md). `MWDemo.m` supplies responses in offline mode.
- `Bridge/prepare.sh` checks the archive SHA-256, extracts to `build/zapfast-main`, prepares the Rust library for static linking, enables panic unwinding, namespaces the archive service and adds private adapters for worker events, transcript formatting, animations, local authentication and signed updates. The Rust worker signals each account’s serial dispatch queue when results arrive. The upstream implementation still depends on egui types. AppKit handles the visible interface.
- `Vendor/zapfast-5898fb8.zip` is the original GitHub source archive at commit `5898fb895b849b1c32a4c70f392da42453eb0e40`. ZapFast is MIT licensed. See [the upstream license](Vendor/ZapFast-LICENSE) and the third-party notices in that archive. The test-only QR encoder is the original [qrcode 0.14.1 crate](https://crates.io/crates/qrcode/0.14.1) including its license.
