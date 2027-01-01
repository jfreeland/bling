#import <AppKit/AppKit.h>
#include <assert.h>
#include <stdint.h>
#include <string.h>

bool bling_field_show(uint8_t mode, float x, float top, float width, float height);
void bling_field_hide(void);
bool bling_field_focus(void);
bool bling_field_focus_email(void);
void bling_field_blur(void);
uint8_t bling_field_event(void);
int64_t bling_field_take(uint8_t *out, uint64_t capacity);

@interface FixtureSurface : NSView
@end

@implementation FixtureSurface
- (BOOL)acceptsFirstResponder { return YES; }
- (BOOL)acceptsFirstMouse:(NSEvent *)event { (void)event; return YES; }
- (void)mouseDown:(NSEvent *)event { (void)event; }
@end

static NSPanel *make_panel(NSString *title) {
    NSPanel *panel = [[NSPanel alloc] initWithContentRect:NSMakeRect(0, 0, 356, 312)
                                               styleMask:NSWindowStyleMaskTitled
                                                 backing:NSBackingStoreBuffered defer:NO];
    panel.title = title;
    panel.releasedWhenClosed = NO;
    return panel;
}

static NSSecureTextField *secure_field(NSPanel *panel) {
    NSView *view = panel.contentView.subviews.lastObject;
    assert([view isKindOfClass:NSSecureTextField.class]);
    return (NSSecureTextField *)view;
}

static void type_key(NSText *editor, NSString *characters, unsigned short key) {
    NSWindow *window = [(NSView *)editor window];
    NSEvent *event = [NSEvent keyEventWithType:NSEventTypeKeyDown
                                    location:NSZeroPoint modifierFlags:0 timestamp:0
                                windowNumber:window.windowNumber context:nil
                                  characters:characters charactersIgnoringModifiers:characters
                                   isARepeat:NO keyCode:key];
    // Dispatch directly to our own field editor; never post OS input events.
    [(NSTextView *)editor interpretKeyEvents:@[event]];
}

static BOOL contains_secret(id value, NSString *secret) {
    return [value isKindOfClass:NSString.class] && [(NSString *)value containsString:secret];
}

static void assert_email_has_no_secret(NSTextField *email, NSString *secret) {
    assert(!contains_secret(email.stringValue, secret));
    assert(!contains_secret(email.currentEditor.string, secret));
    assert(!contains_secret(email.accessibilityValue, secret));
    NSText *editor = email.currentEditor;
    assert(editor == nil || ![(NSView *)editor isAccessibilityElement] ||
           !contains_secret([(NSView *)editor accessibilityValue], secret));
}

// Models the pinned shell: it routes one key event, returns, then routes the next
// to whatever is first responder. No Blood turn runs between them.
static void route_key(NSWindow *window, NSString *characters, unsigned short key) {
    assert([window.firstResponder isKindOfClass:NSTextView.class]);
    type_key((NSText *)window.firstResponder, characters, key);
}

static void route_text(NSWindow *window, NSString *text) {
    assert([window.firstResponder isKindOfClass:NSTextView.class]);
    NSTextView *editor = (NSTextView *)window.firstResponder;
    [editor insertText:text replacementRange:editor.selectedRange];
}

static void test_email_handoff(NSPanel *panel) {
    const NSString *secret = @"synthetic-password";
    assert(bling_field_show(3, 24, 110, 308, 34));
    assert(bling_field_show(1, 24, 168, 308, 34));
    NSTextField *email = nil;
    NSSecureTextField *password = nil;
    for (NSView *view in panel.contentView.subviews) {
        if ([view isKindOfClass:NSSecureTextField.class]) password = (NSSecureTextField *)view;
        else if ([view isKindOfClass:NSTextField.class]) email = (NSTextField *)view;
    }
    assert(email != nil && password != nil && ![email isKindOfClass:NSSecureTextField.class]);
    assert([email.accessibilityLabel isEqualToString:@"Email address"]);
    assert(NSEqualRects(email.frame, NSMakeRect(24, 168, 308, 34)));
    assert(NSEqualRects(password.frame, NSMakeRect(24, 110, 308, 34)));
    assert([panel.contentView hitTest:NSMakePoint(40, 180)] == email);
    assert([panel.contentView hitTest:NSMakePoint(40, 120)] == password);

    for (NSString *chord in @[@"\t", @"\r"]) {
        bling_field_hide();
        assert(bling_field_show(3, 24, 110, 308, 34));
        assert(bling_field_show(1, 24, 168, 308, 34));
        email = nil;
        password = nil;
        for (NSView *view in panel.contentView.subviews) {
            if ([view isKindOfClass:NSSecureTextField.class]) password = (NSSecureTextField *)view;
            else if ([view isKindOfClass:NSTextField.class]) email = (NSTextField *)view;
        }
        assert(bling_field_focus_email());
        NSText *editor = email.currentEditor;
        assert(editor != nil && [(NSView *)editor isDescendantOf:email]);
        editor.string = @"person@example.invalid";
        route_key(panel, chord, [chord isEqualToString:@"\t"] ? 48 : 36);
        assert(panel.firstResponder == password.currentEditor);
        assert([(NSView *)panel.firstResponder isDescendantOf:password]);
        route_text(panel, (NSString *)secret);
        assert_email_has_no_secret(email, (NSString *)secret);
        assert([password.stringValue isEqualToString:(NSString *)secret] ||
               [password.currentEditor.string isEqualToString:(NSString *)secret]);
        assert(bling_field_event() == 0);
        if ([chord isEqualToString:@"\t"]) {
            NSTextView *secure_editor = (NSTextView *)panel.firstResponder;
            [secure_editor doCommandBySelector:@selector(insertBacktab:)];
            assert([panel.firstResponder isKindOfClass:NSView.class]);
            assert([(NSView *)panel.firstResponder isDescendantOf:email]);
            route_text(panel, @"not-secret");
            assert_email_has_no_secret(email, (NSString *)secret);
            assert([email.stringValue containsString:@"not-secret"] ||
                   [email.currentEditor.string containsString:@"not-secret"]);
        }
    }

    bling_field_hide();
    assert(bling_field_show(3, 24, 110, 308, 34));
    email = nil;
    for (NSView *view in panel.contentView.subviews) {
        if ([view isKindOfClass:NSTextField.class] && ![view isKindOfClass:NSSecureTextField.class]) email = (NSTextField *)view;
    }
    assert(bling_field_focus_email());
    route_key(panel, @"\t", 48);
    assert(panel.firstResponder != email && panel.firstResponder != email.currentEditor);
    if ([panel.firstResponder isKindOfClass:NSTextView.class]) route_text(panel, (NSString *)secret);
    assert_email_has_no_secret(email, (NSString *)secret);
    bling_field_hide();
}

static void test_command_priority(NSPanel *panel) {
    bling_field_hide();
    assert(bling_field_show(1, 24, 168, 308, 34));
    assert(bling_field_focus());
    NSTextView *editor = (NSTextView *)secure_field(panel).currentEditor;
    [editor doCommandBySelector:@selector(insertNewline:)];
    [editor doCommandBySelector:@selector(insertTab:)];
    assert(bling_field_event() == 1);
    assert(bling_field_event() == 0);

    assert(bling_field_focus());
    editor = (NSTextView *)secure_field(panel).currentEditor;
    [editor doCommandBySelector:@selector(cancelOperation:)];
    [editor doCommandBySelector:@selector(insertTab:)];
    assert(bling_field_event() == 2);
    assert(bling_field_event() == 0);

    assert(bling_field_focus());
    editor = (NSTextView *)secure_field(panel).currentEditor;
    [editor doCommandBySelector:@selector(insertTab:)];
    if (secure_field(panel).currentEditor == editor) {
        [editor doCommandBySelector:@selector(insertNewline:)];
        [editor doCommandBySelector:@selector(insertNewline:)];
        assert(bling_field_event() == 1);
    } else {
        assert(bling_field_event() == 4);
    }
    assert(bling_field_event() == 0);

    bling_field_hide();
    assert(bling_field_show(3, 24, 110, 308, 34));
    assert(bling_field_focus_email());
    for (NSView *view in panel.contentView.subviews) {
        if ([view isKindOfClass:NSTextField.class] && ![view isKindOfClass:NSSecureTextField.class]) {
            editor = (NSTextView *)((NSTextField *)view).currentEditor;
        }
    }
    [editor doCommandBySelector:@selector(cancelOperation:)];
    [editor doCommandBySelector:@selector(insertBacktab:)];
    assert(bling_field_event() == 2);
    assert(bling_field_event() == 0);
    bling_field_hide();
}

static void click_window(NSWindow *window, NSPoint point) {
    NSPoint location = [window.contentView convertPoint:point toView:nil];
    NSEvent *click = [NSEvent mouseEventWithType:NSEventTypeLeftMouseDown
                                       location:location modifierFlags:0 timestamp:0
                                   windowNumber:window.windowNumber context:nil
                                    eventNumber:1 clickCount:1 pressure:0];
    assert(click.window == window);
    [NSApp sendEvent:click];
}

int main(void) {
    @autoreleasepool {
        [NSApplication sharedApplication];
        NSPanel *other = make_panel(@"Other fixture window");
        assert(!bling_field_show(1, 24, 166, 308, 34));
        assert(other.contentView.subviews.count == 0);

        NSPanel *panel = make_panel(@"Bling — Ring Sign-In");
        FixtureSurface *surface = [[FixtureSurface alloc] initWithFrame:panel.contentView.bounds];
        [panel.contentView addSubview:surface];

        assert(!bling_field_show(0, 24, 166, 308, 34));
        assert(bling_field_show(1, 24, 166, 308, 34));
        NSSecureTextField *password = secure_field(panel);
        assert([password.accessibilityLabel isEqualToString:@"Password"]);
        assert(NSEqualRects(password.frame, NSMakeRect(24, 112, 308, 34)));
        assert([panel.contentView hitTest:NSMakePoint(35, 128)] == password);
        assert([panel.contentView hitTest:NSMakePoint(35, 100)] == surface);
        assert(bling_field_show(1, 24, 166, 308, 34));
        assert(secure_field(panel) == password);

        assert(bling_field_focus());
        NSText *editor = password.currentEditor;
        assert(editor != nil && panel.firstResponder == editor);
        // The pinned Blood shell sends key events to AppKit only if the editor
        // descends from a sibling view above the Metal view.
        assert([(NSView *)editor isDescendantOf:password]);
        assert(![(NSTextView *)editor allowsUndo]);
        editor.string = @"pássword";
        assert(![[password accessibilityValue] isEqual:@"pássword"]);
        assert(![(NSView *)editor isAccessibilityElement] ||
               ![[(NSView *)editor accessibilityValue] isEqual:@"pássword"]);
        type_key(editor, @"\r", 36);
        assert(bling_field_event() == 1);
        assert(bling_field_event() == 0);
        uint8_t out[32] = {0};
        const char *fixture_password = "pássword";
        assert(bling_field_take(out, sizeof out) == (int64_t)strlen(fixture_password));
        assert(!memcmp(out, fixture_password, strlen(fixture_password)));
        assert(password.stringValue.length == 0 && editor.string.length == 0);
        assert(password.currentEditor == nil && panel.firstResponder != editor);

        assert(bling_field_focus());
        type_key(password.currentEditor, @"\t", 48);
        assert(bling_field_event() == 4);
        assert(password.currentEditor == nil);
        assert(bling_field_focus());
        password.currentEditor.string = @"unsent";
        click_window(other, NSMakePoint(35, 100));
        assert(password.currentEditor != nil);
        click_window(panel, NSMakePoint(35, 100));
        assert(password.currentEditor == nil);
        assert([password.stringValue isEqualToString:@"unsent"]);
        assert(bling_field_take(out, sizeof out) == 6);
        assert(!memcmp(out, "unsent", 6));
        password.stringValue = @"abandoned";
        assert(bling_field_show(2, 24, 108, 308, 34));
        assert(password.stringValue.length == 0);
        NSSecureTextField *code = secure_field(panel);
        assert([code.accessibilityLabel isEqualToString:@"Verification code"]);
        assert(code.stringValue.length == 0);
        assert(bling_field_focus());
        code.currentEditor.string = @"012345";
        assert(bling_field_take(out, sizeof out) == 6);
        assert(!memcmp(out, "012345", 6));

        assert(bling_field_focus());
        code.currentEditor.string = @"987654";
        assert(bling_field_take(out, 2) < 0);
        assert(code.stringValue.length == 0);
        assert(bling_field_focus());
        editor = code.currentEditor;
        editor.string = @"cancelled";
        type_key(editor, @"\033", 53);
        assert(bling_field_event() == 2);
        bling_field_hide();
        assert(code.superview == nil && code.currentEditor == nil);
        assert(code.stringValue.length == 0 && editor.string.length == 0);
        assert(bling_field_event() == 0);
        assert(bling_field_take(out, sizeof out) < 0);
        assert(other.contentView.subviews.count == 0);
        test_email_handoff(panel);
        test_command_priority(panel);
        [panel close];
        [other close];
    }
    puts("Native secure field fixtures passed");
    return 0;
}
