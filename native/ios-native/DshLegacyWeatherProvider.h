#ifndef DSH_LEGACY_WEATHER_PROVIDER_H
#define DSH_LEGACY_WEATHER_PROVIDER_H

#import "DshWeatherBridge.h"

/// The iOS 15 forecast provider. Creating it does not start a network request.
id<DshWeatherProviding> _Nonnull DshLegacyWeatherProvider(void);

#endif
