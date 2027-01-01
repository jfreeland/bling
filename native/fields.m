#define __STDC_WANT_LIB_EXT1__ 1
#import <AppKit/AppKit.h>
#include <stdint.h>
#include <string.h>

enum { Password = 1, VerificationCode = 2, Email = 3 };
enum { NoEvent = 0, Submit = 1, Dismiss = 2, FocusPrimary = 4, FocusCancel = 5 };

static uint8_t pending_event;
static id canvas_clicks;

static NSView *panel_content(void) {
    for (NSWindow *window in NSApp.windows) {
        if ([window isKindOfClass:NSPanel.class] && [window.title isEqualToString:@"Bling — Ring Sign-In"]) {
            return window.contentView;
        }
    }
    return nil;
}

static NSRect field_frame(NSView *content, float x, float top, float width, float height) {
    CGFloat y = content.isFlipped ? top : NSHeight(content.bounds) - top - height;
    return NSMakeRect(x, y, width, height);
}

@interface BlingSecureField : NSSecureTextField <NSTextFieldDelegate>
@property(nonatomic) uint8_t mode;
@end

@interface BlingEmailField : NSTextField <NSTextFieldDelegate>
@property(nonatomic) BOOL acceptsKeys;
@end

static BlingSecureField *secure_field;
static BlingEmailField *email_field;

static BOOL focus_control(NSTextField *control) {
    if (!control.superview || !control.window || ![control.window makeFirstResponder:control]) return NO;
    [control selectText:nil];
    NSResponder *responder = control.window.firstResponder;
    return responder == control || responder == control.currentEditor;
}

static void abandon_control(NSTextField *control) {
    if (!control) return;
    control.editable = NO;
    if ([control isKindOfClass:BlingEmailField.class]) ((BlingEmailField *)control).acceptsKeys = NO;
    NSWindow *window = control.window;
    [window makeFirstResponder:nil];
    if (window.firstResponder == control || window.firstResponder == control.currentEditor) {
        [window makeFirstResponder:window.contentView];
    }
}

static BOOL transfer_to_secure(void) {
    secure_field.editable = YES;
    if (!focus_control(secure_field)) return NO;
    NSText *editor = secure_field.currentEditor;
    if ([editor isKindOfClass:NSTextView.class]) [(NSTextView *)editor setAllowsUndo:NO];
    return YES;
}

static void note_event(uint8_t event) {
    if (pending_event == Dismiss) return;
    if (event == Dismiss || event == Submit) {
        pending_event = event;
        return;
    }
    if (pending_event == NoEvent) pending_event = event;
}

static BOOL transfer_to_email(void) {
    email_field.acceptsKeys = YES;
    email_field.editable = YES;
    return focus_control(email_field);
}

@implementation BlingSecureField
- (void)disableEditorUndo {
    NSText *editor = self.currentEditor;
    if ([editor isKindOfClass:NSTextView.class]) [(NSTextView *)editor setAllowsUndo:NO];
}

- (void)selectText:(id)sender {
    [super selectText:sender];
    [self disableEditorUndo];
}

- (void)mouseDown:(NSEvent *)event {
    [super mouseDown:event];
    [self disableEditorUndo];
}

- (BOOL)acceptsFirstMouse:(NSEvent *)event {
    (void)event;
    return YES;
}

- (BOOL)control:(NSControl *)control textShouldEndEditing:(NSText *)editor {
    (void)control;
    (void)editor;
    return YES;
}

- (BOOL)control:(NSControl *)control textView:(NSTextView *)editor doCommandBySelector:(SEL)command {
    (void)control;
    (void)editor;
    if (command == @selector(cancelOperation:)) {
        note_event(Dismiss);
        return YES;
    }
    if (command == @selector(insertNewline:)) {
        NSEvent *event = NSApp.currentEvent;
        if (!(event.type == NSEventTypeKeyDown && event.isARepeat)) note_event(Submit);
        return YES;
    }
    if (command == @selector(insertBacktab:)) {
        if (self.mode == Password && transfer_to_email()) return YES;
        note_event(FocusCancel);
        [self.window makeFirstResponder:nil];
        return YES;
    }
    if (command == @selector(insertTab:)) {
        NSEvent *event = NSApp.currentEvent;
        if (self.mode == Password && (event.modifierFlags & NSEventModifierFlagShift) != 0 && transfer_to_email()) {
            return YES;
        }
        note_event(FocusPrimary);
        [self.window makeFirstResponder:nil];
        return YES;
    }
    return NO;
}
@end

@implementation BlingEmailField
- (BOOL)acceptsFirstResponder {
    return self.acceptsKeys && [super acceptsFirstResponder];
}

- (BOOL)acceptsFirstMouse:(NSEvent *)event {
    (void)event;
    return self.acceptsKeys;
}

- (BOOL)control:(NSControl *)control textShouldEndEditing:(NSText *)editor {
    (void)control;
    (void)editor;
    return YES;
}

- (BOOL)control:(NSControl *)control textView:(NSTextView *)editor doCommandBySelector:(SEL)command {
    (void)control;
    (void)editor;
    if (command == @selector(cancelOperation:)) {
        note_event(Dismiss);
        return YES;
    }
    if (command == @selector(insertBacktab:)) {
        note_event(FocusCancel);
        [self.window makeFirstResponder:nil];
        return YES;
    }
    // Tab and Return move to the secure sibling before this call returns, so the
    // shell's next key event is routed there rather than into this editor.
    if (command == @selector(insertTab:) || command == @selector(insertNewline:)) {
        if (!transfer_to_secure()) abandon_control(self);
        return YES;
    }
    return NO;
}
@end

static void resign_if_current(NSTextField *control) {
    NSWindow *window = control.window;
    NSResponder *responder = window.firstResponder;
    if (control && (responder == control || responder == control.currentEditor)) {
        [window makeFirstResponder:nil];
    }
}

void bling_field_blur(void) {
    resign_if_current(email_field);
    resign_if_current(secure_field);
}

static void clear_control(NSTextField *control) {
    NSText *editor = control.currentEditor;
    [editor.undoManager removeAllActionsWithTarget:editor];
    editor.string = @"";
    resign_if_current(control);
    control.stringValue = @"";
}

static void hide_email(void) {
    clear_control(email_field);
    [email_field removeFromSuperview];
    email_field = nil;
}

static void hide_secure(void) {
    clear_control(secure_field);
    [secure_field removeFromSuperview];
    secure_field = nil;
}

void bling_field_hide(void) {
    @autoreleasepool {
        if (canvas_clicks) {
            [NSEvent removeMonitor:canvas_clicks];
            canvas_clicks = nil;
        }
        hide_email();
        hide_secure();
        pending_event = NoEvent;
    }
}

static void install_canvas_monitor(void) {
    if (canvas_clicks) return;
    canvas_clicks = [NSEvent addLocalMonitorForEventsMatchingMask:NSEventMaskLeftMouseDown
                                                          handler:^NSEvent *(NSEvent *event) {
        NSWindow *window = secure_field.window ?: email_field.window;
        if (window && event.window == window) {
            NSPoint point = [window.contentView convertPoint:event.locationInWindow fromView:nil];
            BOOL in_email = email_field && NSPointInRect(point, email_field.frame);
            BOOL in_secure = secure_field && NSPointInRect(point, secure_field.frame);
            if (!in_email && !in_secure) bling_field_blur();
        }
        return event;
    }];
}

static NSTextField *place_field(NSTextField *existing, Class kind, NSView *content, NSRect frame) {
    if (existing && existing.superview == content) {
        existing.frame = frame;
        return existing;
    }
    NSTextField *created = [[kind alloc] initWithFrame:frame];
    created.font = [NSFont systemFontOfSize:14];
    created.delegate = (id<NSTextFieldDelegate>)created;
    created.cell.usesSingleLineMode = YES;
    created.cell.scrollable = YES;
    [content addSubview:created positioned:NSWindowAbove relativeTo:nil];
    return created;
}

bool bling_field_show(uint8_t mode, float x, float top, float width, float height) {
    if (mode != Email && mode != Password && mode != VerificationCode) return false;
    @autoreleasepool {
        NSView *content = panel_content();
        if (!content.subviews.count) return false;
        NSRect frame = field_frame(content, x, top, width, height);
        if (mode == Email) {
            BlingEmailField *email = (BlingEmailField *)place_field(email_field, BlingEmailField.class, content, frame);
            email.acceptsKeys = YES;
            email.editable = YES;
            email.accessibilityLabel = @"Email address";
            email_field = email;
        } else {
            if (mode == VerificationCode) hide_email();
            BlingSecureField *secure = (BlingSecureField *)place_field(secure_field, BlingSecureField.class, content, frame);
            if (secure != secure_field || secure.mode != mode) clear_control(secure);
            secure.mode = mode;
            secure.editable = YES;
            secure.accessibilityLabel = mode == Password ? @"Password" : @"Verification code";
            secure_field = secure;
            install_canvas_monitor();
        }
        return true;
    }
}

bool bling_field_focus_email(void) {
    @autoreleasepool {
        return transfer_to_email();
    }
}

bool bling_field_focus(void) {
    @autoreleasepool {
        if (!transfer_to_secure()) return false;
        return secure_field.currentEditor != nil;
    }
}

uint8_t bling_field_event(void) {
    uint8_t event = pending_event;
    pending_event = NoEvent;
    return event;
}

static int64_t copy_text(NSString *value, uint8_t *out, uint64_t capacity, BOOL clear) {
    NSUInteger length = [value lengthOfBytesUsingEncoding:NSUTF8StringEncoding];
    NSUInteger used = 0;
    BOOL complete = value.length == 0 ||
        (out && length > 0 && length <= capacity &&
         [value getBytes:out maxLength:capacity usedLength:&used encoding:NSUTF8StringEncoding
                options:0 range:NSMakeRange(0, value.length) remainingRange:NULL] && used == length);
    if (clear) clear_control(secure_field);
    if (!complete) {
        if (used) memset_s(out, capacity, 0, used);
        return -1;
    }
    return (int64_t)used;
}

int64_t bling_field_take(uint8_t *out, uint64_t capacity) {
    if (!secure_field.window) return -1;
    @autoreleasepool {
        NSString *value = secure_field.currentEditor.string ?: secure_field.stringValue;
        return copy_text(value, out, capacity, YES);
    }
}

int64_t bling_field_take_email(uint8_t *out, uint64_t capacity) {
    if (!email_field.window) return -1;
    @autoreleasepool {
        NSString *value = email_field.currentEditor.string ?: email_field.stringValue;
        return copy_text(value, out, capacity, NO);
    }
}
