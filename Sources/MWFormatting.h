#import <AppKit/AppKit.h>

/// Formatted, selectable WhatsApp text. Attachment URLs are never fetched.
NSAttributedString *MWFormatMessage(NSString *text, NSColor *accent);
/// For transcript rows, retain the markup and fonts for sizing, then call
/// MWApplyDetectedLinks once on the display copy when a cell needs the text.
NSMutableAttributedString *MWFormatForMeasurement(NSString *text, NSColor *accent);
/// Customize the body color. Use the same accent for deferred link detection.
NSMutableAttributedString *MWFormatWithInk(NSString *text, NSColor *accent, NSColor *ink);
/// Shared font and emoji sizing without interpreting WhatsApp markup.
NSMutableAttributedString *MWLiteralWithInk(NSString *text, NSColor *ink);
BOOL MWMightContainLinks(NSString *text);
void MWApplyDetectedLinks(NSMutableAttributedString *body, NSColor *accent);
NSString *MWMessageBody(NSDictionary *message);
NSString *MWMessageAuthor(NSDictionary *message);

/// Delivery glyph in a flipped AppKit drawing context, nominally 16 x 12 pt.
void MWDrawDeliveryTicks(NSRect rect, NSString *status, NSColor *base);
/// Colored outgoing bubbles use a muted base and white read receipts.
void MWDrawBubbleDeliveryTicks(NSRect rect, NSString *status, NSColor *base);
BOOL MWHasDeliveryGlyph(NSString *status);

/// Presentation only. Apply to the edited paragraphs of a composer, or to
/// the displayed copy of a bubble. Never inserts bidi controls into text.
void MWApplyParagraphLayout(NSMutableAttributedString *value, NSRange editedRange);
