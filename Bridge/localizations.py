"""Bundle ZapFast's pinned gettext catalogs as binary property lists.

Only the selected language loads at runtime. There is no pip, gettext or
network dependency. Unsupported translations fall back to the source string.
"""
from pathlib import Path
import ast
import hashlib
import json
import plistlib
import re
import sys
import zipfile

ROOT = Path(__file__).resolve().parent.parent
ZIP = ROOT / 'Vendor' / 'zapfast-5898fb8.zip'
HASH = 'e00b272fcd61298a67112ab52b4c247341dee261f8b726601b9d0d0726c66c2d'
PREFIX = 'zapfast-main/assets/i18n/'
CODES = 'pt-BR pt-PT de es it fr ru uk zh-Hans zh-Hant tr id jv su nl pl cs ar he'.split()

# Map native action names to their equivalent upstream controls. Keep English
# source strings unchanged. These mappings never apply to protocol values.
ALIASES = {
    'Settings…':'Settings', 'New Chat…':'New chat', 'Search chats':'Search',
    'Lock':'Lock macWhatsApp', 'Lock window':'Lock macWhatsApp',
    'Window theme':'Theme', 'Next Account':'Switch account',
    'Start chat':'Open chat', 'New conversation':'New chat',
    'Search chats and messages':'Search chats', 'Search Chats':'Search chats',
    'Search calls':'Search', 'Find chats':'Search chats',
    'Find in Chat':'Search messages', 'Find in chat':'Search messages',
    'Find in this conversation':'Search messages', 'Find in conversation':'Search messages',
    'Search the selected category':'Search', 'Search shared content':'Search',
    'Chat details and actions':'Info', 'More options':'More', 'Archived chats':'Archived',
    'Your messages':'Messages', 'This chat is read-only':'This conversation is read-only',
    'Attach or share':'Attach', 'Attachments…':'Attach', 'Emoji and symbols':'Emoji',
    'Open macWhatsApp':'Show ZapFast', 'Show Chats':'Chats',
    'Show chats':'Chats', 'Unread across accounts':'Unread in every account',
    'Link another account':'Add account', 'Unlink this account…':'Unlink this computer',
    'Unlink this Mac?':'Unlink this computer?', 'Link this Mac':'Link this computer',
    'Link with phone number':'Link with a phone number', 'Get code':'Get a code',
    'Requesting a pairing code…':'Requesting a new code…', 'Can’t connect':'Could not connect',
    'Keep WhatsApp open on your phone.':'Open WhatsApp on your phone',
    'This Mac was unlinked':'This device was unlinked from your phone',
    'Waiting for a QR code from WhatsApp. You can also link with your phone number.':'Waiting for a code from WhatsApp…',
    'Link a device':'Link this computer', 'Link again':'Link this computer',
    'Use a valid number with country code':'Enter a valid international phone number',
    'Use a phone number with country code':'Enter a valid international phone number',
    'Include the country code.':'Enter the whole number, starting with the country code',
    'Starting':'Connecting', 'Disconnected':'not connected', 'Online':'online',
    'Unknown contact':'Unknown', 'You: ':'You', 'Draft: ':'Draft:',
    'Typing…':'typing…', 'Recording…':'recording audio…', 'Recording a voice message…':'recording audio…',
    'Message actions':'More', 'Edited  ':'edited', 'This message was deleted.':'This message was deleted',
    'Open this message on your phone.':'This message can only be seen on your phone.',
    'Message Info':'Message info', 'Message information':'Message info',
    'Copy This Message':'Copy this message', 'Copy Selected Messages':'Copy the selected messages',
    'Show in Finder':'Show in folder', 'Reveal document in Finder':'Show in folder',
    'Other Emoji…':'React with any emoji', 'React with an emoji':'React with any emoji',
    'Remove Reaction':'Remove reaction', 'Delete for Me…':'Delete for me',
    'Delete for Everyone…':'Delete for everyone', 'Save As…':'Save as…',
    'Load earlier messages':'Load older messages from your phone',
    'Reload Earlier History':'Reload earlier messages', 'Play audio':'Play',
    'Play sticker sound':"Play the sticker's sound", 'This message could not be sent.':'Not sent',
    'Mark read':'Mark as read', 'Mark unread':'Mark as unread', 'Pin message for':'Pin message',
    'Photos, files and links…':'Media, links and docs', 'Photos, files and links':'Media, links and docs',
    'Go to Message':'Show in the chat', 'No matches in this category.':'No results',
    'No shared photos or videos.':'No media', 'No shared files.':'No documents', 'No shared links.':'No links',
    'Silent':'No sound',
    'New group…':'New group', 'Create group':'Create', 'Join group?':'Join group',
    'Change group name…':'Edit group name', 'Change group photo…':'Change group photo',
    'Edit description…':'Edit group description', 'Group invitation':'Group invite',
    'Group details':'Group info', 'Group invitations':'Groups', 'Invite link…':'Invite via link',
    'Edit group info':'Edit group settings', 'Send messages':'Send new messages',
    'Add members…':'Add members', 'Permissions':'Group permissions',
    'Promote':'Make group admin', 'Demote':'Dismiss as admin', 'Leave group…':'Leave group',
    'Create a label':'New label', 'New label…':'New label', 'Rename…':'Rename', 'Rename label':'Rename',
    'Also save to my phone’s address book':"Also save to your phone's contacts", 'Save contact…':'Save contact',
    'Take Photo…':'Take photo', 'Send as documents':'Send as document',
    'Photos, videos or files…':'Send files', 'Documents in original quality…':'Send as document',
    'Preview recording':'Play recording', 'Add link preview…':'Link preview',
    'Create a poll':'Create poll', 'Poll…':'Poll', 'Send Poll':'Send',
    'Contact…':'Contact', 'Location…':'Location', 'Send Location':'Send location',
    'Send a location':'Send location', 'Share a contact':'Send contact', 'Loading preview':'Loading preview…',
    'Make sticker from photo…':'Make a sticker from a picture…', 'Remove from Recent?':'Remove from recents',
    'Create sticker pack':'Create pack', 'Create sticker pack…':'Create pack', 'Import sticker pack':'Import a pack',
    'Delete this sticker pack?':'Remove sticker pack?', 'Choose Image':'Choose image…',
    'Search GIFs…':'Search GIFs via GIPHY', 'Search GIFs':'Search GIFs via GIPHY',
    'Search GIPHY':'Search GIFs via GIPHY', 'Searching GIPHY…':'Searching…',
    'Loading sticker pack…':'Downloading the pack…', 'New status…':'New status', 'Post status':'Post',
    'Answer':'Accept', 'End call':'Hang up', 'Camera off':'Turn the camera off', 'Camera on':'Turn the camera on',
    'End':'Hang up', 'No calls to show':'No calls yet', 'Clear log…':'Clear call history',
    'Clear call history on this Mac?':'Clear call history?', 'Find a chat':'Search chats',
    'Clear history':'Clear call history', 'Join call':'Join', 'Retry download':'Retry',
    'Add photo…':'Add a picture', 'Select a person to view their status.':'Click a person to see their status. Updates disappear after 24 hours.',
    'Join this group?':'Join group', 'No available destinations for these messages':'No writable chats found',
    'Chat background':'Wallpaper', 'Automatic':'Auto', 'Accent':'Colour',
    'Open macWhatsApp at login':'Start at login', 'Show notifications for this account':'Desktop notifications',
    'Send read receipts from this account':'Send read receipts', 'WhatsApp account':'Account',
    'Account privacy…':'Privacy', 'Blocked contacts…':'Blocked contacts', 'Your WhatsApp profile':'Account',
    'Save profile':'Save', 'Change photo…':'Change profile picture', 'History and media':'Media',
    'Load older history in the background':'Fetch older history',
    'Automatically download visible media up to 64 MiB':'Download files automatically',
    'Check storage':'Storage used', 'Clear media cache…':'Clear the media cache?',
    'Keep chats archived when new messages arrive':'Keep chats archived',
    'New attachments':'Downloads', 'App cache':'Media cache', 'Use app cache':'Use default',
    'Session proxy':'Proxy', 'Reset proxy':'Reset', 'Save changes':'Save',
    'Clear downloaded media?':'Clear the media cache?', 'Clear media':'Clear',
    'Fetching privacy settings…':'Loading your account privacy…',
    'Thin':'Thin line', 'Medium':'Medium line', 'Thick':'Thick line', 'Emojis':'Emoji',
    'Preserve transparency':'Keep the transparent background',
    'Block this contact?':'Block contact?', 'Unblock this contact?':'Unblock contact?',
    'Add members?':'Add members', 'Choose a group member':'Add group members',
    'Change name':'Rename', 'Choose a contact…':'Contacts',
    'Set group photo':'Add group photo', 'Text only…':'Text file', 'ZIP with downloaded media…':'Include downloaded attachments (ZIP)',
    'Apply proxy':'Save', 'Apply':'Save', 'Name':'Your name',
    'Accounts':'Switch account', 'Accounts…':'Switch account',
    'No matches':'No results', 'No chats available':'No chats yet', 'No communities loaded':'No communities yet',
    'View locked chats':'Open locked chats', 'Request sent to group admins':'Request sent. An admin must approve it before you join.',
    'Couldn’t check this phone number.':'Could not check the number. Please try again.',
    'Couldn’t clear call history.':"Couldn't clear call history.",
    'Join this voice call?':'Join the call?', 'Join this video call?':'Join the call?',
    'Connect without the proxy?':'Call without the proxy?', 'Refresh devices':'Refresh',
    'Add Pack':'Add to my stickers', 'Import pack from file…':'Import a pack', 'No stickers in this pack.':'This pack has no stickers',
    'Remove from Favorites?':'Remove from favorites', 'Delete pack…':'Remove this pack',
    'No blocked contacts.':'No blocked contacts', 'No recipient details available.':'Participant details are not available yet',
    'Start a conversation':'New chat', 'Loading shared content…':'Loading…',
    'Search captions or senders':'Search', 'Search file names, captions or senders':'Search', 'Search web addresses or titles':'Search',
    'Unable to load shared content. Close and try again.':'Could not list the media.',
    'Stop preview':'Stop', 'Save edit':'Save', 'Sending':'sending',
    'Silence':'Turn the speaker off', 'Sound on':'Turn the speaker on',
    'Click for a larger preview':'Open in the viewer', 'Save Sticker':'Add to my stickers',
    'Waiting for recipient details…':'Loading…', 'Refreshing blocked contacts. Open the list again shortly.':'Refreshing…',
    'New messages disappear after':'Disappearing messages', 'View once · Open on your phone':'View once message. For your privacy, it opens only on your phone.',
    'Add from favorites…':'Favorites', 'Remove…':'Remove',
    'More…':'More', 'Incoming calls':'Calls', 'Violet':'Purple', 'Turn off…':'Turn off',
    'Refresh poll results':'Poll results', 'Refresh Poll Results':'Poll results', 'Updating votes…':'Refreshing…',
    'Choose sound…':'Choose a file…', 'Download Again':'Retry download',
    'Set app password':'Set an app lock password', 'Remove password':'Turn off the app lock',
    'Try again.':'Try again', 'Confirm password':'Type the new password again', 'Restart':'Restart to update',
    'Incorrect password':'Wrong password. Try again.', 'Enter the same password twice.':'The two new passwords are different.',
    'No stickers found':'No stickers match your search.', 'Search by emoji, keyword or pack name.':'Search by emoji, word, or pack',
    'Search stickers':'Search by emoji, word, or pack', 'Remove from recent':'Remove from recents',
    'Check for Updates…':'Check for updates', 'Check for updates automatically':'Check for updates',
    'Enter your password to unlock macWhatsApp.':'Enter your password to unlock.',
    'Remove password…':'Turn off…', 'Lock when inactive':'Lock after',
    'Doodles':'Add doodles', 'Solid color':'Colour', 'Mentions and replies':'Mention sound',
    'Couldn’t import sound':'Could not use this sound', 'Couldn’t read image':'Could not use this image',
    'Alert':'Pidgin alert', 'Couldn’t send':'Not sent',
    'WhatsApp account privacy':'Privacy', 'My contacts except… (edit on phone)':'My contacts except…',
    'Only admins':'admins', 'All members':'Members', 'Sent':'sent',
    'stickers':'Stickers', 'documents':'Docs',
    'Pending':'sending', 'Failed':'Not sent', 'Ended':'Call ended', 'Placing':'Calling…',
    'Ringing':'Ringing…', 'No Answer':'No answer',
    'Try again later':'Try again', 'Keep changes':'Save',
    'Forward…':'Forward', 'Delete…':'Delete', 'All caught up':'No unread chats',
    'Add another':'Add', 'Read':'read', 'Delivered':'delivered', 'Played':'played',
    'No recent updates. Statuses disappear after 24 hours.':'No updates',
    'Status updates':'Updates', 'Contacts':'All contacts', 'Import':'Import a pack',
    'Join a WhatsApp call':'Join the call?',
}

def entries(text):
    for block in re.split(r'\n\s*\n', text):
        if re.search(r'^#,.*\bfuzzy\b', block, re.M):
            continue
        fields = {}
        key = None
        for line in block.splitlines():
            if not line or line.startswith('#'):
                continue
            if line.startswith('"'):
                fields[key] += ast.literal_eval(line)
            else:
                key, raw = line.split(' ',1)
                fields[key] = ast.literal_eval(raw)
        if 'msgid' in fields:
            yield fields

def messages(code, raw, native_strings):
    result = {}
    for entry in entries(raw):
        source = entry['msgid']
        if not source:
            header = entry['msgstr']
            expected = {'ar':6, 'pl':3, 'ru':3, 'uk':3, 'cs':3, 'zh-Hans':1, 'zh-Hant':1}.get(code, 2)
            if f'Plural-Forms: nplurals={expected};' not in header:
                raise ValueError('Check plural rules for ' + code)
            continue
        key = entry.get('msgctxt','')
        key = (key + '\x04' if key else '') + source
        if 'msgid_plural' in entry:
            value = [entry.get(f'msgstr[{idx}]','') for idx in range(expected)]
            if any(value):
                result[key] = value
        elif entry.get('msgstr'):
            result[key] = entry['msgstr']
    for key, value in list(result.items()):
        if 'ZapFast' in key and isinstance(value,str):
            result[key.replace('ZapFast','macWhatsApp')] = value.replace('ZapFast','macWhatsApp')
    # Explicitly opt in to contexts with no unqualified label.
    for context, sources in {
        'privacy': ['Last seen','Profile photo','Read receipts','Everyone','My contacts','My contacts except…','Nobody','Same as last seen','Silence unknown callers'],
        'info tab': ['Media','Links','Docs'],
        'label colour': ['Teal','Grey','Pink','Sky blue','Colour','Red','Yellow','Green','Blue','Purple'],
        'notification': ['New message'],
    }.items():
        for source in sources:
            contextual=result.get(context+'\x04'+source)
            if contextual:
                result.setdefault(source,contextual)
    # Add native strings before matching equivalent controls, so they can
    # also supply localized menu variants when the PO has an empty msgstr.
    for source, translation in native_strings.items():
        # Never let a translation omit, inject or duplicate dynamic data.
        tokens = r'\{[a-z_]+\}'
        if sorted(re.findall(tokens,source)) != sorted(re.findall(tokens,translation)):
            raise ValueError(f'{code} has mismatched placeholders for {source!r}')
    result.update(native_strings)
    for native, upstream in ALIASES.items():
        value = result.get(upstream)
        if not isinstance(value,str):
            continue
        value = value.replace('ZapFast','macWhatsApp')
        if native == 'You: ':
            value += ': '
        elif native.endswith(' '):
            value += ' '
        elif native.endswith('…') and not value.endswith(('…','...','?')):
            value += '…'
        result.setdefault(native, value)
    # Some native shortcut rows combine several actions. Retain the same
    # order as the key combinations, including in a right-to-left locale.
    comma = '、' if code.startswith('zh-') else '، ' if code=='ar' else ', '
    for sources in (('Chats','Calls','Updates','Communities'), ('Reply','React','Copy','Forward')):
        if all(source in result for source in sources):
            result.setdefault(', '.join(sources).capitalize(),comma.join(result[source] for source in sources))
    if 'Previous Chat' in result and 'Next Chat' in result:
        result.setdefault('Previous / next chat',result['Previous Chat']+' / '+result['Next Chat'])
    if 'Replying to {who}' in result:
        result.setdefault('Reply to {name}',result['Replying to {who}'].replace('{who}','{name}'))
    if 'Not sent' in result:
        result.setdefault('Couldn’t send · {reason}', result['Not sent']+' · {reason}')
    if 'Draft:' in result:
        result.setdefault('Draft for {name}', result['Draft:']+' {name}')
    if "Send {contact}'s contact to {chat}?" in result:
        result.setdefault('Share {contact} with {name}?',result["Send {contact}'s contact to {chat}?"].replace('{chat}','{name}'))
    if 'The password needs at least {count} characters.' in result:
        result.setdefault('Use at least six characters.', result['The password needs at least {count} characters.'].replace('{count}','6'))
    for source in ('Block','Unblock','Disappearing messages','Delete chat','Clear chat'):
        if source in result:
            result.setdefault(source+'…',result[source]+'…')
    for key in ['Sticker pack','Group invitation','Contact']:
        if key in result:
            result[key+' · ']=result[key]+' · '
    result['On your phone, open WhatsApp → Settings → Linked Devices → Link a Device.'] = ' · '.join(
        result.get(key,key) for key in ('Open WhatsApp on your phone','Tap Menu or Settings, then Linked devices',
                                         'Tap Link a device and point the phone at this code'))
    return result

def main(destination):
    if hashlib.sha256(ZIP.read_bytes()).hexdigest()!=HASH:
        raise ValueError('Unexpected upstream archive')
    target = Path(destination) / 'MWLanguages'
    target.mkdir(parents=True,exist_ok=True)
    supplement = json.loads((ROOT/'Resources'/'NativeStrings.json').read_text(encoding='utf-8'))
    with zipfile.ZipFile(ZIP) as archive:
        for code in CODES:
            catalog = messages(code,archive.read(PREFIX+code+'.po').decode('utf-8'),supplement[code])
            if not catalog.get('Language'):
                raise ValueError('Language picker unavailable for ' + code)
            with (target/(code+'.plist')).open('wb') as stream:
                plistlib.dump(catalog,stream,fmt=plistlib.FMT_BINARY)
    print('Built',len(CODES),'ZapFast catalogs plus English fallback')

if __name__ == '__main__':
    main(sys.argv[1])
