#if defined(DSH_IOS15_LEGACY)

#import "DshLegacyWeatherProvider.h"
#import <CoreFoundation/CoreFoundation.h>
#import <math.h>

// https://open-meteo.com/en/docs
static NSString *const kForecastURL = @"https://api.open-meteo.com/v1/forecast";
static const NSUInteger kMaxResponseBytes = 256 * 1024;
static const NSInteger kDailyForecastCount = 10;
static const NSInteger kMaxHourlyForecastCount = 240;
static NSString *const kCurrentFields =
    @"temperature_2m,apparent_temperature,relative_humidity_2m,weather_code,"
     "wind_speed_10m,wind_direction_10m,wind_gusts_10m,pressure_msl,visibility,"
     "uv_index,cloud_cover,dew_point_2m,is_day";
static NSString *const kHourlyFields =
    @"temperature_2m,apparent_temperature,weather_code,precipitation_probability,"
     "precipitation,wind_speed_10m,relative_humidity_2m,uv_index";
static NSString *const kDailyFields =
    @"temperature_2m_max,temperature_2m_min,weather_code,precipitation_probability_max,"
     "precipitation_sum,uv_index_max,wind_speed_10m_max,sunrise,sunset,daylight_duration";

typedef void (^LegacyWeatherCompletion)(NSDictionary<NSString *, id> *_Nullable answer,
                                        NSError *_Nullable error);

static NSURL *forecast_url(double latitude, double longitude, NSString *section,
                           NSString *fields, NSURLQueryItem *window) {
  NSURLComponents *parts = [NSURLComponents componentsWithString:kForecastURL];
  // About one kilometre at the equator. The forecast API only needs this precision,
  // regardless of how the caller obtained the coordinates.
  NSMutableArray<NSURLQueryItem *> *query = [@[
    [NSURLQueryItem queryItemWithName:@"latitude" value:[NSString stringWithFormat:@"%.2f", latitude]],
    [NSURLQueryItem queryItemWithName:@"longitude" value:[NSString stringWithFormat:@"%.2f", longitude]],
    [NSURLQueryItem queryItemWithName:@"temperature_unit" value:@"celsius"],
    [NSURLQueryItem queryItemWithName:@"wind_speed_unit" value:@"kmh"],
    [NSURLQueryItem queryItemWithName:@"precipitation_unit" value:@"mm"],
    [NSURLQueryItem queryItemWithName:@"timezone" value:@"auto"],
    [NSURLQueryItem queryItemWithName:@"timeformat" value:@"unixtime"],
    [NSURLQueryItem queryItemWithName:section value:fields],
  ] mutableCopy];
  if (window != nil) {
    [query addObject:window];
  }
  parts.queryItems = query;
  return parts.URL;
}

static NSNumber *weather_number(id value) {
  if (![value isKindOfClass:NSNumber.class] ||
      CFGetTypeID((__bridge CFTypeRef)value) == CFBooleanGetTypeID() ||
      !isfinite([value doubleValue])) {
    return nil;
  }
  return value;
}

static NSNumber *weather_fraction(id value) {
  NSNumber *number = weather_number(value);
  if (number == nil || number.doubleValue < 0 || number.doubleValue > 100) {
    return nil;
  }
  return @(number.doubleValue / 100.0);
}

static NSDate *weather_date(id value) {
  NSNumber *number = weather_number(value);
  if (number == nil || number.doubleValue <= 0 || number.doubleValue >= 4102444800.0) {
    return nil;
  }
  return [NSDate dateWithTimeIntervalSince1970:number.doubleValue];
}

static NSString *weather_stamp(id value, NSISO8601DateFormatter *formatter) {
  NSDate *date = weather_date(value);
  return date == nil ? nil : [formatter stringFromDate:date];
}

static void add_condition(NSMutableDictionary *entry, id value) {
  NSNumber *code = weather_number(value);
  if (code == nil || code.doubleValue < 0 || code.doubleValue > 99 ||
      code.doubleValue != floor(code.doubleValue)) {
    return;
  }
  // The provider publishes a subset of the WMO weather interpretation codes.
  NSDictionary<NSNumber *, NSString *> *descriptions = @{
    @0: @"Clear sky", @1: @"Mainly clear", @2: @"Partly cloudy", @3: @"Overcast",
    @45: @"Fog", @48: @"Depositing rime fog",
    @51: @"Light drizzle", @53: @"Moderate drizzle", @55: @"Dense drizzle",
    @56: @"Light freezing drizzle", @57: @"Dense freezing drizzle",
    @61: @"Light rain", @63: @"Moderate rain", @65: @"Heavy rain",
    @66: @"Light freezing rain", @67: @"Heavy freezing rain",
    @71: @"Light snowfall", @73: @"Moderate snowfall", @75: @"Heavy snowfall",
    @77: @"Snow grains",
    @80: @"Light rain showers", @81: @"Moderate rain showers", @82: @"Violent rain showers",
    @85: @"Light snow showers", @86: @"Heavy snow showers",
    @95: @"Thunderstorm", @96: @"Thunderstorm with light hail",
    @99: @"Thunderstorm with heavy hail",
  };
  entry[@"condition"] = [NSString stringWithFormat:@"WMO %@", code];
  entry[@"conditionDescription"] = descriptions[code];
}

static NSDictionary *weather_current(NSDictionary *values, NSISO8601DateFormatter *formatter) {
  NSString *stamp = weather_stamp(values[@"time"], formatter);
  NSNumber *temperature = weather_number(values[@"temperature_2m"]);
  if (stamp == nil || temperature == nil) {
    return nil;
  }
  NSMutableDictionary *result = [@{@"date": stamp, @"temperature": temperature} mutableCopy];
  add_condition(result, values[@"weather_code"]);
  result[@"apparentTemperature"] = weather_number(values[@"apparent_temperature"]);
  result[@"humidity"] = weather_fraction(values[@"relative_humidity_2m"]);
  result[@"cloudCover"] = weather_fraction(values[@"cloud_cover"]);
  result[@"dewPoint"] = weather_number(values[@"dew_point_2m"]);
  result[@"pressure"] = weather_number(values[@"pressure_msl"]);
  result[@"uvIndex"] = weather_number(values[@"uv_index"]);
  NSNumber *visibility = weather_number(values[@"visibility"]);
  if (visibility != nil && visibility.doubleValue >= 0) {
    result[@"visibility"] = @(visibility.doubleValue / 1000.0);
  }
  NSNumber *day = weather_number(values[@"is_day"]);
  if ([day isEqualToNumber:@0] || [day isEqualToNumber:@1]) {
    result[@"isDaylight"] = @(day.boolValue);
  }
  NSMutableDictionary *wind = [NSMutableDictionary dictionary];
  wind[@"speed"] = weather_number(values[@"wind_speed_10m"]);
  wind[@"direction"] = weather_number(values[@"wind_direction_10m"]);
  wind[@"gust"] = weather_number(values[@"wind_gusts_10m"]);
  result[@"wind"] = wind;
  return result;
}

static id column_value(NSDictionary *columns, NSString *key, NSUInteger index) {
  NSArray *values = columns[key];
  return [values isKindOfClass:NSArray.class] && index < values.count ? values[index] : nil;
}

static void add_hourly_fields(NSMutableDictionary *entry, NSDictionary *columns, NSUInteger index) {
  entry[@"temperature"] = weather_number(column_value(columns, @"temperature_2m", index));
  entry[@"apparentTemperature"] = weather_number(column_value(columns, @"apparent_temperature", index));
  entry[@"precipitationChance"] = weather_fraction(column_value(columns, @"precipitation_probability", index));
  entry[@"precipitationAmount"] = weather_number(column_value(columns, @"precipitation", index));
  entry[@"windSpeed"] = weather_number(column_value(columns, @"wind_speed_10m", index));
  entry[@"humidity"] = weather_fraction(column_value(columns, @"relative_humidity_2m", index));
  entry[@"uvIndex"] = weather_number(column_value(columns, @"uv_index", index));
}

static void add_daily_fields(NSMutableDictionary *entry, NSDictionary *columns, NSUInteger index,
                             NSISO8601DateFormatter *formatter) {
  entry[@"high"] = weather_number(column_value(columns, @"temperature_2m_max", index));
  entry[@"low"] = weather_number(column_value(columns, @"temperature_2m_min", index));
  entry[@"precipitationChance"] = weather_fraction(column_value(columns, @"precipitation_probability_max", index));
  entry[@"precipitationAmount"] = weather_number(column_value(columns, @"precipitation_sum", index));
  entry[@"windSpeed"] = weather_number(column_value(columns, @"wind_speed_10m_max", index));
  entry[@"uvIndex"] = weather_number(column_value(columns, @"uv_index_max", index));
  NSNumber *daylight = weather_number(column_value(columns, @"daylight_duration", index));
  // Open-Meteo fills the boundaries of a 24-hour polar day with times, even
  // when the sun does not rise or set. A polar night has the same placeholder.
  if (daylight == nil || (daylight.doubleValue > 0 && daylight.doubleValue < 86400)) {
    entry[@"sunrise"] = weather_stamp(column_value(columns, @"sunrise", index), formatter);
    entry[@"sunset"] = weather_stamp(column_value(columns, @"sunset", index), formatter);
  }
}

static NSArray *weather_forecast(NSDictionary *columns, BOOL hourly,
                                 NSISO8601DateFormatter *formatter, NSTimeZone *localZone,
                                 NSTimeInterval serviceOffset) {
  NSArray *times = columns[@"time"];
  NSUInteger maxEntries = hourly ? kMaxHourlyForecastCount : kDailyForecastCount;
  if (![times isKindOfClass:NSArray.class] || times.count == 0 || times.count > maxEntries) {
    return nil;
  }
  NSMutableArray *result = [NSMutableArray arrayWithCapacity:times.count];
  NSString *previousStamp = nil;
  BOOL hasTemperature = NO;
  NSCalendar *utcCalendar = [NSCalendar calendarWithIdentifier:NSCalendarIdentifierGregorian];
  utcCalendar.timeZone = formatter.timeZone;
  NSCalendar *localCalendar = [NSCalendar calendarWithIdentifier:NSCalendarIdentifierGregorian];
  localCalendar.timeZone = localZone ?: formatter.timeZone;
  for (NSUInteger index = 0; index < times.count; index++) {
    NSDate *instant = weather_date(times[index]);
    if (instant == nil) {
      return nil;
    }
    if (!hourly && localZone != nil) {
      // The service stamps every daily date with one offset, even across a
      // clock change. Recover its civil date, then use that day's actual start.
      NSDate *nominal = [instant dateByAddingTimeInterval:serviceOffset];
      NSDateComponents *civilDate = [utcCalendar components:NSCalendarUnitYear | NSCalendarUnitMonth |
                                                            NSCalendarUnitDay fromDate:nominal];
      civilDate.hour = 12;
      instant = [localCalendar startOfDayForDate:[localCalendar dateFromComponents:civilDate]];
    }
    NSString *stamp = [formatter stringFromDate:instant];
    if (previousStamp != nil && [stamp compare:previousStamp] != NSOrderedDescending) {
      return nil;
    }
    previousStamp = stamp;
    NSMutableDictionary *entry = [@{@"date": stamp} mutableCopy];
    add_condition(entry, column_value(columns, @"weather_code", index));
    if (hourly) {
      add_hourly_fields(entry, columns, index);
      hasTemperature |= entry[@"temperature"] != nil;
    } else {
      add_daily_fields(entry, columns, index, formatter);
      hasTemperature |= entry[@"high"] != nil || entry[@"low"] != nil;
    }
    [result addObject:entry];
  }
  return hasTemperature ? result : nil;
}

static NSDictionary *forecast_answer(NSData *data, NSString *section) {
  if (data.length == 0 || data.length > kMaxResponseBytes) {
    return nil;
  }
  NSDictionary *response = [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
  if (![response isKindOfClass:NSDictionary.class]) {
    return nil;
  }
  NSDictionary *values = response[section];
  if (![values isKindOfClass:NSDictionary.class]) {
    return nil;
  }

  // Current, hourly and solar event timestamps are already UTC instants.
  NSISO8601DateFormatter *formatter = [NSISO8601DateFormatter new];
  formatter.timeZone = [NSTimeZone timeZoneForSecondsFromGMT:0];
  NSMutableDictionary *answer = [@{
    @"timeZone": @"UTC",
    @"units": @{@"temperature": @"celsius", @"speed": @"km/h", @"pressure": @"hPa",
                @"distance": @"km", @"precipitation": @"mm"},
    @"attribution": @{@"service": @"Open-Meteo", @"legalURL": @"https://open-meteo.com/en/terms"},
  } mutableCopy];
  if ([section isEqualToString:@"current"]) {
    answer[@"current"] = weather_current(values, formatter);
    return answer[@"current"] == nil ? nil : answer;
  }
  BOOL hourly = [section isEqualToString:@"hourly"];
  NSNumber *offset = weather_number(response[@"utc_offset_seconds"]);
  NSString *zone = response[@"timezone"];
  NSTimeZone *localZone = !hourly && [zone isKindOfClass:NSString.class] && offset != nil &&
      fabs(offset.doubleValue) <= 18 * 3600 ? [NSTimeZone timeZoneWithName:zone] : nil;
  NSArray *entries = weather_forecast(values, hourly, formatter, localZone, offset.doubleValue);
  if (entries == nil) {
    return nil;
  }
  answer[hourly ? @"hours" : @"days"] = entries;
  return answer;
}

static NSError *weather_failure(NSInteger code, NSString *detail) {
  return [NSError errorWithDomain:@"com.wsw.dsh-ios.open-meteo" code:code
                         userInfo:@{NSLocalizedDescriptionKey: detail}];
}

@interface DshOpenMeteoRedirectPolicy : NSObject <NSURLSessionTaskDelegate>
@end

@implementation DshOpenMeteoRedirectPolicy
- (void)URLSession:(NSURLSession *)session
              task:(NSURLSessionTask *)task
willPerformHTTPRedirection:(NSHTTPURLResponse *)response
        newRequest:(NSURLRequest *)request
 completionHandler:(void (^)(NSURLRequest *_Nullable))completionHandler {
  // A redirect must not send these coordinates to another endpoint.
  completionHandler(nil);
}
@end

@interface DshOpenMeteoProvider : NSObject <DshWeatherProviding>
@property(nonatomic, strong, readonly) NSURLSession *session;
@end

@implementation DshOpenMeteoProvider

- (instancetype)init {
  self = [super init];
  if (self != nil) {
    NSURLSessionConfiguration *config = [NSURLSessionConfiguration ephemeralSessionConfiguration];
    config.URLCache = nil;
    config.HTTPCookieStorage = nil;
    config.HTTPShouldSetCookies = NO;
    config.URLCredentialStorage = nil;
    config.requestCachePolicy = NSURLRequestReloadIgnoringLocalCacheData;
    config.timeoutIntervalForRequest = 8;
    config.timeoutIntervalForResource = 15;
    _session = [NSURLSession sessionWithConfiguration:config
                                            delegate:[DshOpenMeteoRedirectPolicy new]
                                       delegateQueue:nil];
  }
  return self;
}

- (void)fetch:(NSString *)section url:(NSURL *)url completion:(LegacyWeatherCompletion)done {
  NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:url];
  [request setValue:@"application/json" forHTTPHeaderField:@"Accept"];
  [[self.session dataTaskWithRequest:request
                 completionHandler:^(NSData *data, NSURLResponse *response, NSError *failure) {
    if (failure != nil) {
      NSString *detail = failure.code == NSURLErrorTimedOut
          ? @"The Open-Meteo request timed out. Try again when the connection is stable."
          : @"Could not reach Open-Meteo. Check the connection and try again.";
      done(nil, weather_failure(failure.code, detail));
      return;
    }
    NSInteger status = [response isKindOfClass:NSHTTPURLResponse.class]
        ? [(NSHTTPURLResponse *)response statusCode] : 0;
    if (status != 200) {
      NSString *detail = status == 429
          ? @"Open-Meteo is limiting requests. Try again later."
          : [NSString stringWithFormat:@"Open-Meteo did not return a forecast (HTTP %ld).", (long)status];
      done(nil, weather_failure(status, detail));
      return;
    }
    NSDictionary *answer = forecast_answer(data, section);
    if (answer == nil) {
      done(nil, weather_failure(1, @"Open-Meteo returned no usable data for that point."));
      return;
    }
    done(answer, nil);
  }] resume];
}

- (void)currentWeatherAtLatitude:(double)latitude
                       longitude:(double)longitude
                      completion:(LegacyWeatherCompletion)done {
  [self fetch:@"current" url:forecast_url(latitude, longitude, @"current", kCurrentFields, nil)
    completion:done];
}

- (void)hourlyWeatherAtLatitude:(double)latitude
                      longitude:(double)longitude
                          hours:(NSInteger)hours
                     completion:(LegacyWeatherCompletion)done {
  NSURLQueryItem *window = [NSURLQueryItem queryItemWithName:@"forecast_hours" value:[@(hours) stringValue]];
  [self fetch:@"hourly" url:forecast_url(latitude, longitude, @"hourly", kHourlyFields, window)
    completion:done];
}

- (void)dailyWeatherAtLatitude:(double)latitude
                      longitude:(double)longitude
                     completion:(LegacyWeatherCompletion)done {
  NSURLQueryItem *window =
      [NSURLQueryItem queryItemWithName:@"forecast_days" value:[@(kDailyForecastCount) stringValue]];
  [self fetch:@"daily" url:forecast_url(latitude, longitude, @"daily", kDailyFields, window)
    completion:done];
}

@end

id<DshWeatherProviding> DshLegacyWeatherProvider(void) {
  static DshOpenMeteoProvider *provider;
  static dispatch_once_t once;
  dispatch_once(&once, ^{ provider = [DshOpenMeteoProvider new]; });
  return provider;
}

#endif
