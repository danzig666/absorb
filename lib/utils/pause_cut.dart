/// Where to end a window of recognized speech so the next one doesn't start
/// inside a word: how many of [words] to keep, and where (in seconds into the
/// window) the next window should begin.
///
/// A window of fixed length ends wherever it ends, and both halves of the
/// word there come out wrong, as does the sentence around it. So give up the
/// tail and cut at the best pause in the second half instead: the longest
/// one, with the end of a sentence counting for more. What follows is heard
/// again, whole, in the next window.
({int keep, double next}) cutAtPause(
  List<({double start, double end, String text})> words,
  double window,
) {
  if (words.isEmpty) return (keep: 0, next: window);
  final silence = window - words.last.end;
  if (silence >= 1) {
    return (keep: words.length, next: words.last.end + (silence / 2).clamp(0.0, 0.3));
  }
  var keep = words.length;
  var next = window;
  var best = double.negativeInfinity;
  for (var i = 1; i < words.length; i++) {
    final start = words[i].start;
    if (start < window / 2) continue;
    final before = words[i - 1];
    final gap = (start - before.end).clamp(0.0, 5.0);
    final score = gap +
        (RegExp(r'[.!?…]["”»)]*$').hasMatch(before.text)
            ? 0.6
            : RegExp(r'[,;:]["”»)]*$').hasMatch(before.text)
                ? 0.2
                : 0.0) -
        // The very end may still be half a word.
        (window - start < 1 ? 0.5 : 0.0);
    if (score >= best) {
      best = score;
      keep = i;
      next = (start + before.end.clamp(0.0, start)) / 2;
    }
  }
  return (keep: keep, next: next);
}
