/// A versioned heuristic for research pilots, not a validated safety prediction.
/// Road bumps/potholes and ordinary turns never incur a penalty.
class ExperimentalRideScore {
  static const version = 'experimental_behavior_rate_v1';
  static double? calculate({required double distanceKm,
    required int durationSeconds, required int imuSamples,
    required int harshBrakes, required int harshTurns, required int harshAccelerations}) {
    if (!distanceKm.isFinite || distanceKm < 0.5 || durationSeconds < 60 ||
        imuSamples < durationSeconds * 50 * 0.8 ||
        harshBrakes < 0 || harshTurns < 0 || harshAccelerations < 0) return null;
    // Explicit pilot weights per kilometre; replace only with a versioned,
    // independently validated calibration after collecting reference ratings.
    final penalty = (harshBrakes * 0.4 + harshTurns * 0.25 + harshAccelerations * 0.25) / distanceKm;
    return (10.0 - penalty).clamp(0.0, 10.0);
  }
}
