import 'package:flutter_test/flutter_test.dart';
import 'package:ride_sensor_capture/features/trips/experimental_ride_score.dart';

void main() {
  double? score({double km = 2, int samples = 6000, int brakes = 0, int turns = 0, int accelerations = 0}) =>
      ExperimentalRideScore.calculate(distanceKm: km, durationSeconds: 120,
        imuSamples: samples, harshBrakes: brakes, harshTurns: turns,
        harshAccelerations: accelerations);
  test('scores use a bounded 0 to 10 behaviour rate', () {
    expect(score(), 10);
    expect(score(brakes: 2), closeTo(9.6, .0001));
    expect(score(brakes: 200), 0);
    expect(score(brakes: 2), score(brakes: 4, km: 4));
    expect(score(turns: 2, accelerations: 2), lessThan(10));
  });
  test('missing sensor coverage and short distance do not look like safe rides', () {
    expect(score(samples: 0), isNull);
    expect(score(samples: 4000), isNull);
    expect(score(km: 0.1), isNull);
    expect(score(km: double.nan), isNull);
  });
}
