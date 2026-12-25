## 0.5.1-ratehelper.1
RateHelper fork, vendored as a path dependency. Not published to pub.dev.

Fork changes (cumulative):
- `resizeOverlay` resizes the native window, keeping the pill on screen
- `setWindowHidden` parks the window at 1x1px without detaching the engine
- `updateNotification` plus a host `NotificationDecorator` hook for the foreground notification
- `closeOverlay` flushes pending overlay counters before the engine is destroyed, and completes only after teardown
- The overlay engine is destroyed on close (true isolate restart) and registers only the plugins it needs
- The overlay engine no longer steals the main engine messenger
- Drag slop raised to 20dp and Flutter receives ACTION_CANCEL before a native drag
- Null START_STICKY restart intents stop the service instead of crashing

This release:
- `showOverlay` while a window is attached no longer calls `stopSelf()` (which destroyed the new view)
- Null-safe channel arguments; bad input replies `bad_args` instead of crashing
- Plain notification opens the host launcher activity with an immutable PendingIntent and uses the monochrome `notification_icon`
- Removed dead code: duplicate `isOverlayActive` branch, `WindowSetup.showWhenLocked`, the unused `IsCloseWindow` intent path
- Build: compileSdk 36, Java 17, minSdk 26, AGP supplied by the host app, namespace instead of manifest `package`

## 0.5.0
- Update gradle version
- Fix `NullPointerException` in OverlayService


## 0.4.5
- Added instructions for android 14 compatibility

## 0.4.4
- Fix overlay close crash  
- Add `startPosition`: start overlay in default position  
- Add `moveOverlay`: Update the overlay position in the screen  
- Add `getOverlayPosition`: Get the current overlay position

## 0.4.3
- Fix overlay height bug

## 0.4.2
- Fix touch freeze

## 0.4.1
- Remove secure flag  
- Detach view from engine after closing  
- Fix Example to show (Sending data between Main & overlay)

## 0.3.3
- Fix bugs related to android 12+  
- Some code optimizations  
- Fix overlay popup on top of status bar  
- Fix overlay closing

## 0.3.2
- Add the position gravity feature

## 0.3.1
- Fix the overlay permission on Android versions <= 6  
- Add the possibility to resize overlay while it's in action

## 0.2.9
- Fix closing overlay  
- Possibility to check if the overlay is active or not

## 0.2.8
- Change overlay flags names

## 0.2.7
- Fix overlay issue to target all SDK versions  
- Add `overlayTitle` and `overlayContent` arguments  
- Fix typo

## 0.2.2
- Add custom notification content text  
- Improve the `flagNotFocusable`  
- Update example

## 0.2.1
- Add flag update on runtime

## 0.0.2
- Fix keyboard not showing on TextFields

## 0.0.1
- Initial release
