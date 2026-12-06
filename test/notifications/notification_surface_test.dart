//
//  notification_surface_test.dart
//
//  An engine restarted by a push has no window, yet reports `resumed`. That
//  combination must not pick the in-app banner: nothing would ever paint it,
//  and the message produced no notification anywhere.
//

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mithka/notifications/notification_controller.dart';

void main() {
  test('a resumed engine without a view uses the system shade', () {
    expect(
      notificationSurfaceFor(
        lifecycleState: AppLifecycleState.resumed,
        inAppBannersEnabled: true,
        systemNotificationsAvailable: true,
        hasAttachedView: false,
      ),
      NotificationSurface.system,
    );
  });

  test('a resumed window still uses the system shade', () {
    expect(
      notificationSurfaceFor(
        lifecycleState: AppLifecycleState.resumed,
        inAppBannersEnabled: true,
        systemNotificationsAvailable: true,
      ),
      NotificationSurface.system,
    );
  });

  test('the banner is the fallback when the permission is off', () {
    expect(
      notificationSurfaceFor(
        lifecycleState: AppLifecycleState.resumed,
        inAppBannersEnabled: true,
        systemNotificationsAvailable: false,
      ),
      NotificationSurface.inApp,
    );
  });

  test('a background window uses the system shade', () {
    expect(
      notificationSurfaceFor(
        lifecycleState: AppLifecycleState.paused,
        inAppBannersEnabled: true,
        systemNotificationsAvailable: true,
      ),
      NotificationSurface.system,
    );
  });
}
