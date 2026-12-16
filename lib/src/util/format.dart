/// "2m 41s", or just "41s" under a minute.
String formatDuration(int seconds) {
  if (seconds < 60) return '${seconds}s';
  final int minutes = seconds ~/ 60;
  final int remainingSeconds = seconds % 60;
  return '${minutes}m ${remainingSeconds}s';
}
