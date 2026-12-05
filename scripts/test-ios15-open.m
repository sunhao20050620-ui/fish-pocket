// Standalone macOS test: xcrun clang -fobjc-arc -framework Foundation scripts/test-ios15-open.m -o test-ios15-open
// This validates destinations without launching any apps.
#import "../native/ios-native/caps_open_legacy.h"
#import "../native/ios-native/maps_link.h"
#import <assert.h>

static void expect_allowed(NSString *input, NSString *scheme) {
  NSString *error = nil;
  NSURL *url = dsh_legacy_open_url(input, &error);
  if (url == nil) NSLog(@"Rejected supported destination: %@ (%@)", input, error);
  assert(error == nil && [url.scheme.lowercaseString isEqualToString:scheme]);
}

static void expect_blocked(NSString *input) {
  NSString *error = nil;
  NSURL *url = dsh_legacy_open_url(input, &error);
  if (url != nil) NSLog(@"Accepted unsupported destination: %@", input);
  assert(url == nil && error.length > 0);
}

static void check_maps_links(void) {
  for (NSString *name in @[@"Shanghai", @"上海 A+B & C=100% #1", @""]) {
    NSString *string = dsh_maps_link(31.2, 121.4, name);
    assert([string hasPrefix:@"maps://?ll="]);
    assert(![string containsString:@"+"]);
    if ([name containsString:@"+"]) assert([string containsString:@"%2B"]);
    expect_allowed(string, @"maps");
    NSURLComponents *parts = [NSURLComponents componentsWithString:string];
    assert(parts.queryItems.count == (name.length == 0 ? 1 : 2));
    assert([parts.queryItems[0].name isEqualToString:@"ll"]);
    assert([parts.queryItems[0].value isEqualToString:@"31.200000,121.400000"]);
    if (name.length > 0) {
      assert([parts.queryItems[1].name isEqualToString:@"q"]);
      assert([parts.queryItems[1].value isEqualToString:name]);
    }
  }
}

int main(void) {
  @autoreleasepool {
    check_maps_links();
    expect_allowed(@"https://example.org/path?q=hello%20world", @"https");
    expect_allowed(@"http://example.org/", @"http");
    expect_allowed(@"https://maps.apple.com/?ll=31.2,121.4", @"https");
    expect_allowed(@"mailto:person@example.org?subject=Hello&body=Line%201%0ALine%202", @"mailto");
    expect_allowed(@"maps://?ll=31.2,121.4&q=Shanghai", @"maps");
    expect_allowed(@"maps://?saddr=Shanghai&daddr=Hangzhou&dirflg=d", @"maps");
    expect_allowed(@"itms-apps://apps.apple.com/cn/app/id123456", @"itms-apps");
    expect_allowed(@"itms-apps://apps.apple.com/us/app/short-name/id123456", @"itms-apps");

    for (NSString *url in @[@"", @"https:///missing-host", @"https://alice:secret@example.org/",
                            @"https://example.org/a b", @"https://example.org\\invalid",
                            @"https://example.org/\nlabel", @"javascript:alert(1)", @"file:///private",
                            @"shortcuts://run-shortcut?name=test", @"facetime-audio:person@example.org",
                            @"tel:1234", @"sms:1234", @"calshow:0", @"prefs:root=WIFI", @"fishpocket://home",
                            @"mailto:person@example.org?attach=file%3A%2F%2F%2Fprivate",
                            @"mailto:person@example.org?subject=Hi%0ABcc%3Astowaway%40example.org",
                            @"maps://example.org/?q=Shanghai", @"maps://?q=Shanghai&action=start",
                            @"maps://?q=first&q=last", @"itms-apps://example.org/app/id123",
                            @"itms-apps://apps.apple.com/account", @"itms-apps://apps.apple.com/app/id123?action=buy"]) {
      expect_blocked(url);
    }
    expect_blocked([@"https://example.org/" stringByPaddingToLength:2049 withString:@"a" startingAtIndex:0]);
  }
}
