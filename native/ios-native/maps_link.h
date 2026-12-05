#import <Foundation/Foundation.h>

static NSString *dsh_maps_link(double latitude, double longitude, NSString *name) {
  NSURLComponents *parts = [NSURLComponents new];
  parts.scheme = @"maps";
  parts.host = @"";
  NSString *coordinates = [NSString stringWithFormat:@"%f,%f", latitude, longitude];
  NSURLQueryItem *location = [NSURLQueryItem queryItemWithName:@"ll" value:coordinates];
  parts.queryItems = name.length > 0 ? @[location, [NSURLQueryItem queryItemWithName:@"q" value:name]] : @[location];
  // NSURLComponents leaves literal '+' in query values. Map Links also use '+' for spaces.
  parts.percentEncodedQuery = [parts.percentEncodedQuery stringByReplacingOccurrencesOfString:@"+" withString:@"%2B"];
  return parts.URL.absoluteString;
}
