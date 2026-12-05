// Standalone macOS test. Compile with xcrun clang -fobjc-arc -framework Foundation
// -framework CoreFoundation scripts/test-ios15-weather.m, then run the executable.
#define DSH_IOS15_LEGACY 1
#import "../native/ios-native/caps_weather_legacy.m"
#import "../native/ios-native/caps_weather.m"
#import <assert.h>

static NSData *fixture(NSDictionary *object) {
  return [NSJSONSerialization dataWithJSONObject:object options:0 error:NULL];
}

static void check_request(void) {
  NSURL *url = forecast_url(31.2345, -121.47678, @"hourly", kHourlyFields,
                            [NSURLQueryItem queryItemWithName:@"forecast_hours" value:@"48"]);
  NSURLComponents *parts = [NSURLComponents componentsWithURL:url resolvingAgainstBaseURL:NO];
  assert([parts.scheme isEqualToString:@"https"]);
  assert([parts.host isEqualToString:@"api.open-meteo.com"]);
  assert([parts.path isEqualToString:@"/v1/forecast"]);
  NSMutableDictionary *query = [NSMutableDictionary dictionary];
  for (NSURLQueryItem *item in parts.queryItems) {
    query[item.name] = item.value;
  }
  assert(([query isEqualToDictionary:@{
    @"latitude": @"31.23", @"longitude": @"-121.48", @"temperature_unit": @"celsius",
    @"wind_speed_unit": @"kmh", @"precipitation_unit": @"mm", @"timezone": @"auto",
    @"timeformat": @"unixtime", @"hourly": kHourlyFields, @"forecast_hours": @"48",
  }]));
}

static void check_current(void) {
  NSDictionary *answer = forecast_answer(fixture(@{@"current": @{
    @"time": @1796485500, @"temperature_2m": @0, @"weather_code": @51,
    @"relative_humidity_2m": @89, @"cloud_cover": @0, @"visibility": @4800,
    @"wind_speed_10m": @8.4, @"wind_direction_10m": @215, @"wind_gusts_10m": NSNull.null,
    @"is_day": @0,
  }}), @"current");
  assert([answer[@"timeZone"] isEqual:@"UTC"]);
  assert([answer[@"attribution"][@"service"] isEqual:@"Open-Meteo"]);
  NSDictionary *conditions = answer[@"current"];
  assert([conditions[@"date"] isEqual:@"2026-12-05T15:45:00Z"]);
  assert([conditions[@"temperature"] isEqual:@0]);
  assert([conditions[@"humidity"] isEqual:@0.89]);
  assert([conditions[@"cloudCover"] isEqual:@0]);
  assert([conditions[@"visibility"] isEqual:@4.8]);
  assert([conditions[@"conditionDescription"] isEqual:@"Light drizzle"]);
  assert([conditions[@"isDaylight"] isEqual:@NO]);
  assert(([conditions[@"wind"] isEqual:@{@"speed": @8.4, @"direction": @215}]));
}

static void check_forecasts(void) {
  NSDictionary *hourly = forecast_answer(fixture(@{
    @"hourly": @{@"time": @[@1796482800, @1796486400], @"temperature_2m": @[@20.9, @20.1],
                 @"precipitation_probability": @[@45, NSNull.null], @"weather_code": @[@51, @0]},
  }), @"hourly");
  assert([hourly[@"hours"][0][@"precipitationChance"] isEqual:@0.45]);
  assert(hourly[@"hours"][1][@"precipitationChance"] == nil);
  assert([hourly[@"hours"][1][@"date"] isEqual:@"2026-12-05T16:00:00Z"]);

  NSDictionary *daily = forecast_answer(fixture(@{
    @"utc_offset_seconds": @28800, @"timezone": @"Asia/Shanghai",
    @"daily": @{@"time": @[@1796400000, @1796486400], @"temperature_2m_max": @[@25.7, @27.7],
                @"temperature_2m_min": @[@17.5, @17.0], @"precipitation_probability_max": @[@82, @69],
                @"wind_speed_10m_max": @[@19.0, @9.3], @"sunrise": @[@1796423870, NSNull.null]},
  }), @"daily");
  assert([daily[@"days"][0][@"date"] isEqual:@"2026-12-04T16:00:00Z"]);
  assert([daily[@"days"][0][@"sunrise"] isEqual:@"2026-12-04T22:37:50Z"]);
  assert([daily[@"days"][0][@"precipitationChance"] isEqual:@0.82]);
  assert([daily[@"days"][0][@"windSpeed"] isEqual:@19]);
  assert(daily[@"days"][1][@"sunrise"] == nil);
  NSDictionary *trimmed = first_entries(daily, @"days", 1);
  assert([trimmed[@"total"] isEqual:@2]);
  assert([trimmed[@"truncated"] isEqual:@YES]);

  NSDictionary *dst = forecast_answer(fixture(@{
    @"utc_offset_seconds": @(-21600), @"timezone": @"America/Chicago",
    // The API uses the current standard offset for both days.
    @"daily": @{@"time": @[@1793512800, @1793599200],
                @"temperature_2m_max": @[@15, @14]},
  }), @"daily");
  assert([dst[@"days"][0][@"date"] isEqual:@"2026-11-01T05:00:00Z"]);
  assert([dst[@"days"][1][@"date"] isEqual:@"2026-11-02T06:00:00Z"]);

  NSDictionary *polar = forecast_answer(fixture(@{
    @"daily": @{@"time": @[@1796468400], @"temperature_2m_max": @[@-20.7],
                @"daylight_duration": @[@86400], @"sunrise": @[@1796468400], @"sunset": @[@1796554800]},
  }), @"daily");
  assert(polar[@"days"][0] != nil);
  assert(polar[@"days"][0][@"sunrise"] == nil && polar[@"days"][0][@"sunset"] == nil);
}

static void check_invalid_input(void) {
  __block NSUInteger replies = 0;
  DshNativeReply reject = ^(NSDictionary *result, NSString *error) {
    assert(result == nil && error.length > 0);
    replies++;
  };
  dsh_native_weather(@"current", @{@"latitude": @YES, @"longitude": @0}, reject);
  dsh_native_weather(@"current", @{@"latitude": @0, @"longitude": @(NAN)}, reject);
  dsh_native_weather(@"current", @{@"latitude": @91, @"longitude": @0}, reject);
  dsh_native_weather(@"hourly", @{@"latitude": @0, @"longitude": @0, @"hours": @1.5}, reject);
  dsh_native_weather(@"daily", @{@"latitude": @0, @"longitude": @0, @"days": @11}, reject);
  assert(replies == 5);

  assert(forecast_answer([@"not JSON" dataUsingEncoding:NSUTF8StringEncoding], @"current") == nil);
  assert(forecast_answer(fixture(@{@"current": @{@"time": @1796485500}}), @"current") == nil);
  assert(forecast_answer(fixture(@{
    @"hourly": @{@"time": @[@1796486400, @1796482800], @"temperature_2m": @[@20, @21]},
  }), @"hourly") == nil);
}

int main(void) {
  @autoreleasepool {
    check_request();
    check_current();
    check_forecasts();
    check_invalid_input();
  }
}
