#import "MWApp.h"
#import "MWTimeline.h"
#import "MWYearHistory.h"
#import "MWLocalization.h"

@implementation MWApp (HistoryNavigation)
- (void)resetYearHistory {
    if (!_yearHistory) return;
    [_yearHistory returnToLive];
    _yearHistory=nil;
    [_store installHistoryRows:nil];
    _transcript.browsingHistory=NO;
    _transcript.linkedHistory=NO;
    [_transcript setHistoryFirst:0 last:0];
}
- (BOOL)currentYearHistory:(MWYearHistory *)history {
    return history && history==_yearHistory && !_locked && _cover.hidden &&
        [history.account isEqual:_store.me[@"id"]] && [history.chat isEqual:_store.selection] &&
        [_store visible:history.chat] && ![_store.chats[history.chat][@"locked"] boolValue] &&
        history.apple==[self appleHistory] && [history.linkedChats isEqual:[self linkedWhatsAppChats:history.chat]];
}
- (MWYearHistory *)historyForChat:(NSString *)chat {
    MWEngine *engine=_active.engine;
    MWYearHistory *history=[[MWYearHistory alloc] initWithChat:chat account:_store.me[@"id"]
        linkedChats:[self linkedWhatsAppChats:chat] apple:[self appleHistory] archive:^NSDictionary *(NSDictionary *request){
            return MWClean([engine phoneArchive:request]);
        }];
    __weak MWYearHistory *weakHistory=history;
    __weak MWApp *weak=self;
    history.rangeChanged=^{
        MWApp *app=weak;
        MWYearHistory *h=weakHistory;
        if (![app currentYearHistory:h]) return;
        [app->_transcript setHistoryFirst:h.first last:h.last];
        if (h.linkedChats.count) [app render];
    };
    history.changed=^(NSString *anchor){
        MWApp *app=weak;
        MWYearHistory *h=weakHistory;
        if (![app currentYearHistory:h]) return;
        [app->_store installHistoryRows:h.rows];
        app->_transcript.browsingHistory=h.browsing;
        [app render];
        if (anchor && [app currentYearHistory:h]) {
            if (h.highlight) [app->_transcript jumpToMessage:h.highlight];
            else [app->_transcript positionHistoryAt:anchor];
        }
    };
    history.failed=^{
        MWApp *app=weak;
        if ([app currentYearHistory:weakHistory])
            [app toast:MWL(@"Couldn’t read this part of the local history. Try again.")];
    };
    return history;
}
- (NSArray *)timelineWithHistory:(NSArray *)live {
    NSString *chat=_store.selection;
    if (_demo || !chat || ![_store.me[@"id"] length] || !_active.engine ||
        [_store.chats[chat][@"locked"] boolValue] || ![_store visible:chat]) {
        [self resetYearHistory];
        return live;
    }
    if (![self currentYearHistory:_yearHistory]) {
        [self resetYearHistory];
        _yearHistory=[self historyForChat:chat];
    }
    MWYearHistory *h=_yearHistory;
    if (!h.first) [h readRange];
    else {
        long long end=MAX(h.last,[live.lastObject[@"timestamp"] longLongValue]);
        [_transcript setHistoryFirst:h.first last:end];
    }
    if (_active.pendingMessage) return live;
    [h refreshLatest:live];
    _transcript.linkedHistory=h.linkedChats.count && h.rows.count;
    if (!h.rows) return live;
    if (!h.display || h.displayRevision!=_store.historyRevision) {
        NSArray *rows=[_store displayHistoryRows:h.rows];
        h.display=(h.apple || h.linkedChats.count) ? MWExpandTimeline(rows) : rows;
        h.displayRevision=_store.historyRevision;
    }
    return h.display;
}
- (void)showSharedMessage:(NSString *)mid source:(NSString *)source primary:(NSString *)primary timestamp:(long long)timestamp {
    if (!mid.length || ![_store.selection isEqual:primary] || _locked || !_cover.hidden || ![_store visible:primary]) return;
    if (![self currentYearHistory:_yearHistory]) [self render];
    // Messages row and album IDs are local to the selected Apple history.
    // Never pass them through showChat:message: and its WhatsApp LoadUntil.
    BOOL apple=[mid hasPrefix:@"apple:"];
    if (apple && (![_yearHistory apple] || ![source isEqual:primary])) return;
    if ([self currentYearHistory:_yearHistory] && timestamp>0 &&
        ([source isEqual:primary] || [_yearHistory.linkedChats containsObject:source])) {
        _active.pendingMessage=nil;
        [_yearHistory jumpToMessage:mid source:source time:timestamp];
    } else if (!apple && [source isEqual:primary]) [self showChat:primary message:mid];
}
- (void)refreshYearAttachments {
    if (_yearHistory.apple && _yearHistory.rows.count && [self currentYearHistory:_yearHistory])
        [_yearHistory refreshVisibleAttachments:_transcript.visibleMessages];
}

// Missing backup items are text placeholders. Re-read the verified archive
// row after a download instead of attaching a path to that text bubble.
- (void)refreshBackupMedia:(MWRow *)event {
    NSString *source=event[@"chat"], *mid=event[@"message"];
    if (!source.length || !mid.length || !_yearHistory) return;
    MWRow *row=[source isEqual:_store.selection] ? [_store message:mid] : nil;
    if (![row[@"backupMissing"] boolValue] && [_yearHistory.linkedChats containsObject:source]) {
        for (MWRow *other in _yearHistory.rows) {
            if ([other[@"linkedChat"] isEqual:source] && [other[@"originalID"] isEqual:mid]) {
                row=other;
                break;
            }
        }
    }
    if ([row[@"backupMissing"] boolValue]) [self checkBackupMessage:row afterDownload:YES];
}

- (void)checkBackupMessage:(MWRow *)message afterDownload:(BOOL)downloaded {
    MWYearHistory *history=_yearHistory;
    NSString *source=message[@"chat"];
    NSString *mid=message[@"linkedChat"] ? message[@"originalID"] : message[@"id"];
    if (!history || ![self currentYearHistory:history] || ![message[@"backupMissing"] boolValue] ||
        [message[@"apple"] boolValue] || !mid.length || !source.length) return;
    MWAccount *account=_active;
    BOOL (^current)(void)=^BOOL{
        if (account!=self->_active || ![self currentYearHistory:history] || ![self->_store visible:source] ||
            [self->_store.chats[source][@"locked"] boolValue]) return NO;
        MWRow *row=nil;
        if ([source isEqual:self->_store.selection]) row=[self->_store message:mid];
        else if ([history.linkedChats containsObject:source]) {
            for (MWRow *other in history.rows)
                if ([other[@"linkedChat"] isEqual:source] && [other[@"originalID"] isEqual:mid]) { row=other; break; }
        }
        return [row[@"backupMissing"] boolValue] && [row[@"timestamp"] isEqual:message[@"timestamp"]] &&
               [row[@"id"] isEqual:message[@"id"]];
    };
    if (!current()) return;
    [history checkBackupSource:source message:mid completion:^(NSDictionary *result) {
        if (!current()) return;
        MWRow *item=result[@"item"];
        if ([result[@"available"] boolValue] && [item[@"chat"] isEqual:source] && [item[@"id"] isEqual:mid] &&
            [item[@"timestamp"] isEqual:message[@"timestamp"]] && [item[@"content"][@"media"][@"path"] isAbsolutePath]) {
            if ([source isEqual:self->_store.selection]) [self->_store apply:@{@"type":@"MessageUpdated",@"item":item}];
            [history replaceBackupPlaceholder:item];
            [self render];
            return;
        }
        if (downloaded) return;
        if (!result[@"retry"] || result[@"error"]) {
            [self toast:MWL(@"Couldn’t check this attachment. Reopen the chat and try again.")];
        } else if (![result[@"retry"] boolValue]) {
            [self toast:MWL(@"No WhatsApp download details. Import a backup that includes this file.")];
        } else if (!self->_window.attachedSheet) {
            NSAlert *alert=[NSAlert new];
            alert.messageText=MWL(@"Try to download this attachment?");
            alert.informativeText=MWL(@"This Mac has the WhatsApp download details for this file. WhatsApp may ask your linked phone for a copy. The file may no longer be available.");
            [alert addButtonWithTitle:MWL(@"Try Download")];
            [alert addButtonWithTitle:MWL(@"Cancel")];
            [alert beginSheetModalForWindow:self->_window completionHandler:^(NSModalResponse answer) {
                if (answer!=NSAlertFirstButtonReturn || !current()) return;
                [account send:@{@"type":@"Download",@"manual":@YES,@"chat":source,@"message":mid}];
                [self toast:MWL(@"Requesting this attachment from WhatsApp…")];
            }];
        }
    }];
}
- (void)selectHistoryTime:(long long)timestamp {
    if (![self currentYearHistory:_yearHistory]) return;
    if (timestamp==0) {
        [_yearHistory returnToLive];
        [_store installHistoryRows:nil];
        _transcript.browsingHistory=NO;
        [self render];
        [_transcript scrollToBottom];
        [self read];
    } else {
        [_yearHistory jump:timestamp];
    }
}
- (void)pageYearHistory:(BOOL)older {
    if (![self currentYearHistory:_yearHistory]) return;
    if (!older && _yearHistory.browsing && !_yearHistory.hasNewer &&
        !_yearHistory.busy && _transcript.atBottom) {
        [self selectHistoryTime:0];
    } else [_yearHistory pageOlder:older];
}
@end
