/// `m:ss` (or `mm:ss.d` with [decimals]) for a time in seconds.
///
/// Rounds to the shown precision *before* splitting into minutes and
/// seconds, so 59.97 s reads `1:00` rather than `0:60`. Negative, NaN and
/// infinite values read as zero.
String formatClock(double seconds, {int decimals = 0, bool padMinutes = false}) {
  var scale = 1;
  for (var i = 0; i < decimals; i++) {
    scale *= 10;
  }
  final safe = seconds.isFinite && seconds > 0 ? seconds : 0.0;
  final ticks = (safe * scale).round();
  final minutes = ticks ~/ (60 * scale);
  final secs = (ticks - minutes * 60 * scale) / scale;
  final m = padMinutes ? minutes.toString().padLeft(2, '0') : '$minutes';
  final s = secs.toStringAsFixed(decimals).padLeft(decimals == 0 ? 2 : 3 + decimals, '0');
  return '$m:$s';
}
