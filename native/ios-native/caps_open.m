// open: hand a URL to whichever app the system says owns it — Maps for a
// `maps:` link, the dialler for `tel:`, Mail for `mailto:`, Safari for a web
// address. No permission, nothing stored.
//
// This is not the "open a page for the user to read" path: that is the app's
// own in-conversation preview, and a plain Markdown link already does it. This
// one is for leaving the app on purpose, which is why it is worth being careful
// about what may be opened.
//
// **Why there is an allowlist of schemes.** `UIApplication.open` is the one
// capability here that hands control to another app with the caller's words as
// the payload, and some schemes do something irreversible on arrival rather
// than after another tap: a `facetime-audio:` URL can start a call, and the
// various pay/transfer schemes some apps register are worse. A plugin cannot be
// told apart from the engine (§2.2), so "it only opens what the agent asked
// for" is not a guard at all. The schemes below either land on a screen the
// user must still act on, or are the web.
#import "dsh_ios_native.h"
#import <UIKit/UIKit.h>

#if defined(DSH_IOS15_LEGACY)
#import "DshNativeBridge.h"
#import "caps_open_legacy.h"
#else
/// Schemes that may be opened without the user confirming. Each one lands the
/// user somewhere they can still back out of: a map, a draft, a dialler with the
/// number filled in but not dialled, a web page.
static NSSet<NSString *> *allowed_schemes(void) {
  static NSSet<NSString *> *shared;
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    shared = [NSSet setWithArray:@[
      @"http", @"https",
      @"mailto",            // a draft, not a sent message
      @"tel",               // the dialler, filled in; iOS still asks before calling
      @"sms",               // a draft
      @"maps",              // Apple Maps
      @"shortcuts",         // the user's own automations
      @"itms-apps",         // App Store page
      @"calshow",           // Calendar, at a date
      @"x-apple-reminderkit",
    ]];
  });
  return shared;
}
#endif

static void hand_off(NSURL *url, DshNativeReply reply) {
  // `canOpenURL` also requires LSApplicationQueriesSchemes for non-system schemes.
  // `open` reports whether the installed system actually accepted the URL.
  [UIApplication.sharedApplication openURL:url options:@{} completionHandler:^(BOOL opened) {
    if (opened) {
      reply(@{@"opened": @YES, @"url": url.absoluteString}, nil);
    } else {
      reply(nil, [NSString stringWithFormat:@"nothing on this device opens '%@' links", url.scheme.lowercaseString]);
    }
  }];
}

static void open_url(NSDictionary *args, DshNativeReply reply) {
  NSString *string = args[@"url"];
#if defined(DSH_IOS15_LEGACY)
  NSString *error = nil;
  NSString *summary = nil;
  NSURL *url = dsh_legacy_open_url(string, &summary, &error);
  if (url == nil) { reply(nil, error); return; }

  dsh_native_on_main(^{
    static BOOL confirming;
    UIApplication *application = UIApplication.sharedApplication;
    id<DshNativeBridging> bridge = DshNativeCurrentBridge();
    if (application.applicationState != UIApplicationStateActive || bridge == nil) {
      reply(nil, @"bring Fish Pocket to the foreground to confirm opening this link");
      return;
    }
    if (confirming) {
      reply(nil, @"answer the current link confirmation first");
      return;
    }

    confirming = YES;
    // Opening another app always needs this approval, independently of write policies.
    [bridge confirmChange:(summary ?: url.absoluteString) capability:@"open" op:@"url" destructive:NO completion:^(BOOL confirmed) {
      confirming = NO;
      if (!confirmed) {
        reply(@{@"opened": @NO}, nil);
        return;
      }
      if (application.applicationState != UIApplicationStateActive) {
        reply(nil, @"Fish Pocket left the foreground before opening the link");
        return;
      }
      hand_off(url, reply);
    }];
  });
#else
  if (![string isKindOfClass:NSString.class] || string.length == 0) {
    reply(nil, @"open needs a non-empty 'url'");
    return;
  }
  NSURL *url = [NSURL URLWithString:string];
  if (url == nil || url.scheme.length == 0) {
    reply(nil, [NSString stringWithFormat:@"'%@' is not a URL with a scheme", string]);
    return;
  }
  NSString *scheme = url.scheme.lowercaseString;
  if (![allowed_schemes() containsObject:scheme]) {
    // Names the scheme and the reason, because the agent reads this out and the
    // user may reasonably want to know what was refused on their behalf.
    reply(nil, [NSString stringWithFormat:
                @"'%@' links are not opened from here. Allowed: %@. Give the user the link to tap "
                 "instead — a plain Markdown link in the reply works for any scheme.",
                scheme, [[allowed_schemes().allObjects sortedArrayUsingSelector:@selector(compare:)]
                         componentsJoinedByString:@", "]]);
    return;
  }

  dsh_native_on_main(^{ hand_off(url, reply); });
#endif
}

void dsh_native_open(NSString *op, NSDictionary *args, DshNativeReply reply) {
  if ([op isEqualToString:@"url"]) {
    open_url(args, reply);
    return;
  }
  // Unreachable: the dispatcher checked `op` against the table first.
  reply(nil, [NSString stringWithFormat:@"open has no operation '%@'", op]);
}
