// Standalone macOS test: xcrun clang -fobjc-arc -framework Foundation scripts/test-ios15-open.m -o test-ios15-open
// This validates destinations without launching any apps.
#import "../native/ios-native/caps_open_legacy.h"
#import "../native/ios-native/maps_link.h"
#import <assert.h>

static void expect_allowed(NSString *input, NSString *scheme) {
  NSString *error = nil;
  NSURL *url = dsh_legacy_open_url(input, NULL, &error);
  if (url == nil) NSLog(@"Rejected supported destination: %@ (%@)", input, error);
  assert(error == nil && [url.scheme.lowercaseString isEqualToString:scheme]);
}

static void expect_blocked(NSString *input) {
  NSString *error = nil;
  NSURL *url = dsh_legacy_open_url(input, NULL, &error);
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

static void expect_shortcut(NSString *input, NSString *expectedSummary) {
  NSString *summary = nil;
  NSString *error = nil;
  NSURL *url = dsh_legacy_open_url(input, &summary, &error);
  assert(error == nil && [url.absoluteString isEqualToString:input]);
  assert([summary isEqualToString:expectedSummary]);
}

static void check_shortcuts_links(void) {
  expect_shortcut(@"shortcuts://", @"打开「快捷指令」App");
  expect_shortcut(@"shortcuts://run-shortcut?name=Focus%20Mode", @"运行快捷指令「Focus Mode」");
  expect_shortcut(@"shortcuts://run-shortcut?name=%E4%B8%8A%E7%8F%AD%2B1", @"运行快捷指令「上班+1」");

  for (NSString *url in @[
    @"shortcuts:", @"shortcuts://automation", @"shortcuts://gallery", @"shortcuts://?name=Cook",
    @"shortcuts://run-shortcut", @"shortcuts://run-shortcut?name", @"shortcuts://run-shortcut?name=",
    @"shortcuts://run-shortcut?name=%20", @"shortcuts://run-shortcut?name=Focus+Mode",
    @"shortcuts://run-shortcut?name=Focus%00", @"shortcuts://run-shortcut?name=Focus%0A",
    @"shortcuts://run-shortcut?name=Focus%E2%80%AE",
    @"shortcuts://run-shortcut?name=Focus%2526x-success%253Danything",
    @"shortcuts://run-shortcut?name=Focus%26x-success%3Danything",
    @"shortcuts://run-shortcut?name=Focus%2F%2Fcallback",
    @"shortcuts://run-shortcut?%6Eame=Cook", @"shortcuts://run-shortcut?name=Cook&name=Focus",
    @"shortcuts://run-shortcut?name=Cook&input=clipboard",
    @"shortcuts://run-shortcut?name=Cook&input=text&text=hello",
    @"shortcuts://run-shortcut?name=Cook&x-success=https%3A%2F%2Fexample.org",
    @"shortcuts://x-callback-url/run-shortcut?name=Cook&x-success=https%3A%2F%2Fexample.org",
    @"shortcuts://run-shortcut/extra?name=Cook", @"shortcuts://run%2Dshortcut?name=Cook",
    @"shortcuts://run-shortcut:123?name=Cook", @"shortcuts://user@run-shortcut?name=Cook",
    @"shortcuts://run-shortcut?name=Cook#result",
    [@"shortcuts://run-shortcut?name=" stringByAppendingString:
      [@"" stringByPaddingToLength:129 withString:@"a" startingAtIndex:0]],
  ]) {
    expect_blocked(url);
  }
}

int main(void) {
  @autoreleasepool {
    check_maps_links();
    check_shortcuts_links();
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
                            @"facetime-audio:person@example.org",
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
