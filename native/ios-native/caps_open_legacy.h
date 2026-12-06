#import <Foundation/Foundation.h>

// https://support.apple.com/guide/shortcuts/run-a-shortcut-from-a-url-apd624386f42/ios
static NSURL *dsh_legacy_shortcuts_url(NSURLComponents *parts, NSURL *url,
                                       NSString **summary, NSString **error) {
  if ([url.absoluteString.lowercaseString isEqualToString:@"shortcuts://"]) {
    if (summary != NULL) *summary = @"打开「快捷指令」App";
    return url;
  }

  NSString *query = parts.percentEncodedQuery;
  NSArray<NSURLQueryItem *> *items = parts.queryItems;
  if (![parts.percentEncodedHost isEqualToString:@"run-shortcut"] ||
      parts.percentEncodedPath.length != 0 || parts.port != nil || parts.fragment != nil ||
      ![query hasPrefix:@"name="] || [query containsString:@"+"] || items.count != 1 ||
      ![items.firstObject.name isEqualToString:@"name"]) {
    *error = @"open accepts shortcuts:// or shortcuts://run-shortcut?name=… with the shortcut name only";
    return nil;
  }

  NSString *name = items.firstObject.value;
  NSMutableCharacterSet *forbidden = [NSCharacterSet.controlCharacterSet mutableCopy];
  [forbidden formUnionWithCharacterSet:NSCharacterSet.newlineCharacterSet];
  // Refuse characters that could become new URL parameters or an embedded link
  // if another app decodes the name again.
  [forbidden addCharactersInString:@"%&=?#/\\"];
  if (name.length == 0 || name.length > 128 ||
      ![name isEqualToString:[name stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet]] ||
      [name rangeOfCharacterFromSet:forbidden].location != NSNotFound) {
    *error = @"open needs a shortcut name of 1 to 128 characters without URL separators or control characters";
    return nil;
  }
  if (summary != NULL) *summary = [NSString stringWithFormat:@"运行快捷指令「%@」", name];
  return url;
}

// Most destinations show the URL verbatim. Shortcuts shows the decoded action
// and name so the approval describes precisely what is about to run.
static NSURL *dsh_legacy_open_url(NSString *string, NSString **summary, NSString **error) {
  if (![string isKindOfClass:NSString.class] || string.length == 0 || string.length > 2048 ||
      [string rangeOfCharacterFromSet:NSCharacterSet.whitespaceAndNewlineCharacterSet].location != NSNotFound ||
      [string rangeOfCharacterFromSet:NSCharacterSet.controlCharacterSet].location != NSNotFound ||
      [string containsString:@"\\"]) {
    *error = @"open needs a URL of up to 2048 characters without spaces or control characters";
    return nil;
  }

  NSURLComponents *parts = [NSURLComponents componentsWithString:string];
  NSURL *url = parts.URL;
  NSString *scheme = url.scheme.lowercaseString;
  if (url == nil || scheme.length == 0) {
    *error = @"open needs a valid URL with a scheme";
    return nil;
  }

  BOOL web = [scheme isEqualToString:@"http"] || [scheme isEqualToString:@"https"];
  BOOL mail = [scheme isEqualToString:@"mailto"];
  BOOL maps = [scheme isEqualToString:@"maps"];
  BOOL store = [scheme isEqualToString:@"itms-apps"];
  BOOL shortcuts = [scheme isEqualToString:@"shortcuts"];
  if (!web && !mail && !maps && !store && !shortcuts) {
    *error = @"this version opens only HTTP(S) pages, Mail drafts, Apple Maps links, App Store product pages, and Shortcuts links";
    return nil;
  }

  if (parts.user != nil || parts.password != nil) {
    *error = @"open does not accept URLs containing a username or password";
    return nil;
  }
  if (shortcuts) return dsh_legacy_shortcuts_url(parts, url, summary, error);
  if (web && parts.host.length > 0 &&
      [parts.host rangeOfCharacterFromSet:NSCharacterSet.controlCharacterSet].location == NSNotFound) return url;

  NSString *path = parts.path ?: @"";
  if (mail && parts.host == nil && parts.port == nil && parts.fragment == nil &&
      ![path hasPrefix:@"/"] &&
      [path rangeOfCharacterFromSet:NSCharacterSet.controlCharacterSet].location == NSNotFound) {
    NSMutableSet<NSString *> *headers = [NSMutableSet setWithArray:@[@"subject", @"body", @"cc", @"bcc"]];
    for (NSURLQueryItem *item in parts.queryItems) {
      NSString *name = item.name.lowercaseString;
      if (![headers containsObject:name] || item.value == nil ||
          (![name isEqualToString:@"body"] &&
           [item.value rangeOfCharacterFromSet:NSCharacterSet.controlCharacterSet].location != NSNotFound)) {
        *error = @"open accepts only subject, body, cc, and bcc fields in a Mail draft link";
        return nil;
      }
      [headers removeObject:name];
    }
    return url;
  }

  if (maps && (parts.host.length == 0 || [parts.host.lowercaseString isEqualToString:@"maps.apple.com"]) &&
      parts.port == nil && parts.fragment == nil &&
      (path.length == 0 || [path isEqualToString:@"/"])) {
    NSMutableSet<NSString *> *keys = [NSMutableSet setWithArray:
        @[@"t", @"q", @"address", @"near", @"ll", @"sll", @"z", @"spn", @"sspn", @"saddr", @"daddr", @"dirflg"]];
    for (NSURLQueryItem *item in parts.queryItems) {
      if (![keys containsObject:item.name] || item.value.length == 0 ||
          [item.value rangeOfCharacterFromSet:NSCharacterSet.controlCharacterSet].location != NSNotFound) {
        *error = @"open needs an Apple Maps search, location, or directions link";
        return nil;
      }
      [keys removeObject:item.name];
    }
    return url;
  }

  if (store && [parts.host.lowercaseString isEqualToString:@"apps.apple.com"] && parts.port == nil &&
      parts.fragment == nil && parts.query == nil) {
    // Leave all other App Store destinations to their ordinary HTTP(S) links.
    if ([parts.percentEncodedPath rangeOfString:@"^/(?:[a-z]{2}/)?app/(?:[^/]+/)?id[0-9]+/?$"
                                        options:NSRegularExpressionSearch | NSCaseInsensitiveSearch].location != NSNotFound) return url;
  }

  *error = @"open needs a complete web URL, Mail draft, Apple Maps link, or App Store product URL";
  return nil;
}
