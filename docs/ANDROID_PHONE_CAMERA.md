# Android phone-camera event evidence

RideSense uses the phone's front or rear camera. The USB-camera plugin has been
removed; existing camera-photo records and exports remain readable.

## Using it

1. Start a ride on the Dashboard.
2. Open **Camera**, choose **Rear camera** or **Front camera**, and tap
   **Enable ride photos**. Grant camera and precise location access. Notification
   access is requested so the active camera is easy to find.
3. Check the preview and mount the phone with that camera facing the road.
4. Keep the ride active. Android's camera/location foreground service runs while
   the app is minimized or the screen is locked. Its notification has a
   **Stop photos** action. Ending the ride also stops the service.
5. After a mapped hazard encounter, open its event in **Events** or the
   **Camera** tab. Review **Before** and **After**, with timestamps; tap a photo
   for a zoomable view. Incomplete encounters show their saved/expected counts.

Lens changes require stopping photos, selecting the other lens, and enabling
again while the app is visible. Camera access is explicitly enabled per ride;
there is no boot-time or silent background restart.

## Timing and evidence

The native service receives the same local `road_events` knowledge base used by
GPS pre-alerts, including verified community hazards cached by the app-wide sync
service. Community cache entries expire after one hour without refresh, including
in the native planner. It independently receives GPS updates, so capture does not depend
on spoken warnings completing or on Flutter timers remaining active.

The planner arms an encounter when a mapped hazard is approximately six seconds
ahead on the current projected route. It targets four JPEGs approximately 500 ms
apart in the last three seconds before reaching the location, then four more
approximately 500 ms apart after a fresh GPS fix places the rider beyond it.
The camera stays warm throughout the enabled session so permission prompts and
cold startup do not consume the short capture window. This uses battery.

These times are estimates, not exact impact timestamps. GPS fixes older than two
seconds, accuracy worse than 20 m, missing speed/heading, speeds below 1.5 m/s or
above 60 m/s, off-route hazards and major direction changes prevent capture.
The same hazard has a two-minute encounter cooldown. A stalled or missed crossing
expires as incomplete after 20 seconds. Slow cameras may save fewer than eight
frames. Overlapping hazards receive distinct encounter identifiers, even when a
single exposure supplies context for both.

A camera pointed backward, at the rider, or away from the road may not show the
hazard. Photos are context to review, not automatic confirmation that a bump
exists. Encounters are explicitly stored as `pending_confirmation` with the
classification `GPS photo context • unconfirmed`; they do not increase confirmed
hazard counts or contribute fabricated sensor measurements. Previously unknown
hazards do not get advance pictures in this GPS-based mode.

## Persistence and interruptions

A native app-private spool commits JPEG files and encounter manifests by atomic
rename. Flutter imports finished manifests into the existing `camera_captures`
table using explicit trip/event links and stable per-frame keys, then acknowledges
the spool. Retrying an interrupted import does not duplicate the event or frames.
Deleted trips are not recreated. No new SQLite or Supabase migration is required.
Photos are saved locally. Community sharing can upload up to eight linked photos
only after separate photo-sharing consent. Single-contributor photos stay private;
other riders can access them only after the hazard is verified.

The native service survives removal of the Activity where Android allows it.
Force-stop, shutdown, process termination, revoked permissions, another app taking
the camera, or manufacturer battery restrictions can interrupt capture; the app
cannot bypass these restrictions. On return after an Activity/engine restart,
RideSense finishes the old photo session and recovers the interrupted ride.
Ordinary minimization/resume does not end the session. Start a new ride and enable
photos again after interrupted-ride recovery. Partial manifests are retained and
reported as incomplete on the next launch.

## Validation

- Native Kotlin source compiles against Android API 35 and Flutter embedding APIs.
  This is a source compile check, not an APK build or hardware validation.
- Planner simulation checks four before/four after, stable encounter identifiers,
  stale/poor GPS, off-route and behind-rider hazards, GPS loss, crossing confirmation,
  turn-away cancellation, overlapping hazards, stopping, and cooldown.
- Flutter tests check eight-frame import, replay idempotency, mid-import recovery,
  cross-trip isolation, deleted rides, and interrupted encounters with no frames.
- Physical-device validation is still required for Camera2 stream compatibility,
  autofocus/exposure, preview/photo orientation on both lenses, achievable burst
  rate, Android permission denial, notification stop, lock/minimize/task removal,
  GPS dropout, storage exhaustion, and interrupted recovery.

Planner tests can be run using `tool/test_camera_planner.sh` with a Kotlin compiler
library directory and Java 17 available. Run `flutter test` for Flutter regression
coverage. Test on a controlled route with known mapped hazards; inspect timestamps,
phase counts and event identities before relying on captured evidence.
